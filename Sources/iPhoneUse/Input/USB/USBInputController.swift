import Foundation

/// The capture identity owns selection and retirement. Switching is off the
/// AppKit thread; neither backend may send while the previous one is retiring.
final class USBInputController {
    static let shared = USBInputController(preferences: .shared) { id, retry in
        DeviceRegistry.shared.bluetoothRouteDidChange(id, retry: retry)
    }
    private let lock = NSLock()
    private var transitions: [String: DispatchQueue] = [:]
    private var entries: [String: USBDeviceInput] = [:]
    private var retiring: [String: [USBDeviceInput]] = [:]
    private var selections: [String: InputBackendSelection] = [:]
    private var selectionRequests: [String: UUID] = [:]
    private var launchUSBUDID: String?
    private var refreshing: Set<String> = []
    private var wakeRecovery = USBWakeRecoveryGate()
    private struct Inspection: Equatable {
        let capture: UUID
        let udid: String
    }
    enum PointerSystem: Equatable {
        case checking
        case finished(IOSSystemVersion?)

        var pending: Bool { self == .checking }
        var version: IOSSystemVersion? {
            guard case .finished(let version) = self else { return nil }
            return version
        }
    }
    private var inspections: [String: (key: Inspection, system: PointerSystem)] = [:]

    /// Read-only: status, matching and calibration must never start a USB inspection.
    func pointerSystem(for screen: ScreenCaptureSession, udid: String?) -> PointerSystem {
        guard let udid else { return .finished(nil) }
        let key = Inspection(capture: screen.associationIdentity, udid: udid)
        return lock.withLock {
            // The screen can become visible just before captureDidChange starts
            // the read. A missing result for this binding is not a failed read.
            guard let current = inspections[screen.id], current.key == key else { return .checking }
            return current.system
        }
    }
    private let transitionWork = DispatchGroup()
    private var stopped = false
    private var shutdownWork: DispatchGroup?
    private var shutdownReleased = false
    private let requireUSB: (String) throws -> Void
    private let preferences: InputBackendPreferences?
    private let bluetoothRouteChanged: (String, Bool) -> Void

    init(requireUSB: @escaping (String) throws -> Void = USBBackendCompatibility.require,
         preferences: InputBackendPreferences? = nil,
         bluetoothRouteChanged: @escaping (String, Bool) -> Void = { _, _ in }) {
        self.requireUSB = requireUSB
        self.preferences = preferences
        self.bluetoothRouteChanged = bluetoothRouteChanged
        for (id, backend) in preferences?.load() ?? [:] {
            var state = InputBackendSelection()
            let generation = state.begin(backend)
            state.finish(generation, released: true)
            selections[id] = state
            // Saved choices beat discovery metadata, just like current choices.
            selectionRequests[id] = UUID()
        }
    }

    func selectAtLaunch(physicalID: String) throws {
        guard let udid = NativeDDIInspection.canonicalUDID(physicalID) else {
            throw USBInputFailure(.notReady, "IPHONE_USE_USB_DEVICE requires a full USB UDID")
        }
        try lock.withLock {
            guard !stopped else { throw USBInputFailure(.staleSession, "USB input is stopping") }
            launchUSBUDID = udid
        }
    }

    /// Resolve the launch request to a verified capture key before overriding
    /// its saved route. Normal refresh performs compatibility and release checks.
    private func applyLaunchSelection(to devices: [Device]) {
        guard let requested = lock.withLock({ launchUSBUDID }) else { return }
        let matches = devices.filter { device in
            USBPhysicalIdentity.shared.knownUDID(for: device.id) == requested
                && ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen)
        }
        guard matches.count == 1, let device = matches.first else { return }
        let changed = lock.withLock {
            guard !stopped, launchUSBUDID == requested else { return false }
            launchUSBUDID = nil
            guard selections[device.id]?.backend != .usb else { return false }
            selectionRequests[device.id] = UUID()
            var state = InputBackendSelection()
            let generation = state.begin(.usb)
            state.finish(generation, released: true)
            selections[device.id] = state
            return true
        }
        if changed { bluetoothRouteChanged(device.id, false) }
    }
    func selected(_ id: String) -> InputBackendKind { lock.withLock { selections[id]?.backend ?? .ble } }
    /// Metadata chooses a route, not readiness. No USB worker/input is usable
    /// until refresh performs the normal release, identity and service gates.
    /// Even an in-flight explicit choice wins over a late version inspection.
    @discardableResult
    func applyDefault(physicalID: String, version: String) -> Bool {
        applyDefault(physicalID: physicalID, version: version, inspection: nil)
    }
    private func applyDefault(physicalID: String, version: String, inspection: Inspection?) -> Bool {
        guard InputBackendKind.defaultForIOSVersion(version) == .usb else { return false }
        let changed = lock.withLock {
            guard !stopped, selectionRequests[physicalID] == nil,
                  inspection == nil || inspections[physicalID]?.key == inspection,
                  entries[physicalID] == nil, selections[physicalID]?.backend != .usb else { return false }
            var state = selections[physicalID] ?? InputBackendSelection()
            let generation = state.begin(.usb)
            state.finish(generation, released: true)
            selections[physicalID] = state
            return true
        }
        if changed { bluetoothRouteChanged(physicalID, false) }
        return changed
    }
    func generation(_ id: String) -> UUID { lock.withLock {
        if selections[id] == nil { selections[id] = InputBackendSelection() }
        return selections[id]!.generation
    } }
    func permitsBLE(_ id: String, generation: UUID?) -> Bool {
        lock.withLock { !stopped && (selections[id]?.permits(.ble, generation: generation) ?? (generation == nil)) }
    }
    /// Do not wake BLE during version detection, just before discovering that
    /// a new phone defaults to USB. A saved or explicit choice wins.
    func permitsBluetoothReconnect(_ id: String, requiresKnownBackend: Bool = false) -> Bool {
        lock.withLock {
            let explicit = selectionRequests[id] != nil
            guard !stopped, inspections[id]?.system.pending != true || explicit else { return false }
            if requiresKnownBackend, !explicit, inspections[id] == nil { return false }
            return selections[id]?.permits(.ble) ?? true
        }
    }
    func input(_ device: Device) -> USBDeviceInput? {
        lock.withLock {
            guard !stopped, selections[device.id]?.permits(.usb) == true, let input = entries[device.id],
                  !input.isRetired, input.captureID == device.screen.associationIdentity else { return nil }
            return input
        }
    }
    /// Reserves the request before the potentially slow eligibility read so a
    /// concurrent default inspection cannot override it.
    func checkSelection(_ backend: InputBackendKind, id: String,
                                request: USBBackendSelectionRequest? = nil, expectedGeneration: UUID? = nil) throws -> UUID {
        let ticket = UUID()
        let checking = lock.withLock { () -> Bool in
            guard !stopped, request?.isCancelled != true,
                  expectedGeneration == nil || selections[id]?.generation == expectedGeneration else { return false }
            selectionRequests[id] = ticket
            return true
        }
        guard checking else { throw USBInputFailure(.staleSession, "USB selection cancelled or superseded; no replay") }
        if backend == .usb {
            do { try requireUSB(id) }
            catch let error as USBBackendCompatibility.Failure {
                let code: USBInputFailure.Code
                if case .unsupported = error { code = .unsupported } else { code = .notReady }
                throw USBInputFailure(code, error.description)
            }
        }
        return ticket
    }
    func select(_ backend: InputBackendKind, device: Device,
                request: USBBackendSelectionRequest? = nil, expectedGeneration: UUID? = nil) throws {
        // Do not inspect a provisional/obsolete capture. Recheck after the
        // child returns: identity may have changed while reading the device.
        func requireCurrentCapture() throws {
            guard ScreenCaptureManager.shared.isCurrent(device.screen),
                  backend != .usb || ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen) else {
                throw USBInputFailure(.staleSession, StringsUSBControl.current.guidance(.identity))
            }
        }
        try requireCurrentCapture()
        let ticket = try checkSelection(backend, id: device.id, request: request, expectedGeneration: expectedGeneration)
        try requireCurrentCapture()
        let admitted = lock.withLock { () -> (UUID, USBDeviceInput?, DispatchQueue)? in
            guard !stopped, request?.isCancelled != true, selectionRequests[device.id] == ticket,
                  expectedGeneration == nil || selections[device.id]?.generation == expectedGeneration else { return nil }
            var state = selections[device.id] ?? InputBackendSelection()
            let generation = state.begin(backend); selections[device.id] = state
            if expectedGeneration == nil {
                preferences?.save(backend, physicalID: device.id)
                wakeRecovery.reset(captureID: device.screen.associationIdentity)
            }
            let previous = entries.removeValue(forKey: device.id)
            if let previous { retiring[device.id, default: []].append(previous) }
            let queue = transitions[device.id] ?? DispatchQueue(label: "iphone-use.input-transition.\(device.id)")
            transitions[device.id] = queue
            // Register before dropping the admission lock: shutdown must also
            // drain transitions that have not reached their queue yet.
            transitionWork.enter()
            return (generation, previous, queue)
        }
        guard let (generation, previous, transitionQueue) = admitted else {
            throw USBInputFailure(.staleSession, "USB selection cancelled or superseded; no replay")
        }
        if backend == .ble { inspectSystemIfNeeded(device.screen) }
        if expectedGeneration == nil { bluetoothRouteChanged(device.id, false) }
        previous?.retire() // EOF interrupts a synchronous worker gesture too.
        DeviceRegistry.shared.cancelBackgroundMotion(for: device)
        transitionQueue.async { [self] in
            defer { transitionWork.leave() }
            guard !lock.withLock({ stopped }) else { return }
            let old = lock.withLock { retiring[device.id] ?? [] }
            let unreleased = old.filter { !$0.retireAndWait() }
            let usbReleased = unreleased.isEmpty
            lock.withLock {
                retiring[device.id]?.removeAll { candidate in
                    old.contains(where: { $0 === candidate }) && !unreleased.contains(where: { $0 === candidate })
                }
            }
            let bleReleased = DeviceRegistry.shared.releaseForBackendSwitch(device)
            let input = backend == .usb ? USBDeviceInput(device: device) : nil
            let accepted = lock.withLock { () -> Bool in
                guard !stopped else { return false }
                selections[device.id]?.finish(generation, released: usbReleased && bleReleased)
                guard selections[device.id]?.permits(backend, generation: generation) == true else { return false }
                if let input { entries[device.id] = input }
                return true
            }
            if accepted {
                input?.prepare()
                if backend == .ble { bluetoothRouteChanged(device.id, true) }
            } else { input?.retire() }
        }
    }
    private func canPrepareCurrentCapture(for device: Device) -> Bool {
        guard ScreenCaptureManager.shared.isCurrent(device.screen),
              ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen),
              let bound = USBPhysicalIdentity.shared.knownUDID(for: device.id) else { return false }
        if let profile = ScreenCaptureManager.shared.profileIdentity(for: device.screen), profile != bound {
            return false
        }
        return true
    }

    static func unpreparedStatus(captureEligible: Bool) -> [String: Any] {
        guard !captureEligible else {
            return ["backend": "usb", "state": InputBackendReadiness.preparing.rawValue, "capabilities": []]
        }
        return ["backend": "usb", "state": InputBackendReadiness.identityUnverified.rawValue,
                "reason": USBPreparationFailure.Reason.identityMismatch.rawValue,
                "capabilities": [], "requiresCalibration": false, "sessionCurrent": false,
                "detail": "USB capture or physical identity is awaiting verification"]
    }

    func handleWakeObservation(for device: Device, frameRestored: Bool,
                               unlockedFrameAt: TimeInterval? = nil,
                               now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let candidate = lock.withLock { () -> USBDeviceInput? in
            guard !stopped, selections[device.id]?.permits(.usb) == true,
                  let entry = entries[device.id], !entry.isRetired,
                  entry.captureID == device.screen.associationIdentity else { return nil }
            let snapshot = entry.wakeRecoveryEvidence
            guard wakeRecovery.permitsRetry(
                captureID: entry.captureID, becameReady: snapshot.becameReady,
                reason: snapshot.reason, failedAt: snapshot.failedAt,
                frameRestored: frameRestored, unlockedFrameAt: unlockedFrameAt, now: now
            ) else { return nil }
            return entry
        }
        guard let candidate else { return }
        candidate.retire()
        refresh(device)
    }

    func refresh(_ device: Device) {
        let allowed = lock.withLock { !stopped && selections[device.id]?.permits(.usb) == true }
        guard allowed else { return }
        if let entry = input(device) {
            entry.validateCapture()
            if !entry.isRetired { return }
        }
        // Startup capture objects exist before physical/display identity is
        // confirmed. Wait without inspecting or latching a preparation failure.
        guard canPrepareCurrentCapture(for: device) else { return }
        // Launch selection also needs preflight, without blocking a 30Hz UI tick
        // or launching duplicate inspections before the first one completes.
        let generation = lock.withLock { () -> UUID? in
            guard !stopped, selections[device.id]?.permits(.usb) == true,
                  refreshing.insert(device.id).inserted else { return nil }
            return selections[device.id]?.generation
        }
        guard let generation else { return }
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { _ = lock.withLock { refreshing.remove(device.id) } }
            do { try select(.usb, device: device, expectedGeneration: generation) }
            catch {
                // An obsolete discovery result is not a failure of the saved
                // USB choice. The next current verified capture may prepare;
                // no click, key or text request is queued or replayed here.
                guard (error as? USBInputFailure)?.code != .staleSession,
                      ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen) else {
                    log("USB preparation deferred for \(device.id): \(error)")
                    return
                }
                lock.withLock {
                    // Keep the selected route and surface its failure. A USB
                    // default must never silently fall back to Bluetooth.
                    if !stopped, selections[device.id]?.generation == generation, entries[device.id] == nil {
                        selections[device.id]?.fail(generation, message: String(describing: error))
                    }
                }
                log("USB selection refused for \(device.id): \(error)")
            }
        }
    }
    /// Capture removal or identity replacement retires only its own input.
    /// Temporary gates release held input without retiring an idle transport.
    /// Validate even when no control window is polling. Keep each entry owned until explicit
    /// selection/shutdown can confirm release and exit. New capture metadata may
    /// choose a default and prepare its route, but never replay any user input.
    /// Do not hold our lock across capture reads.
    func captureDidChange() {
        USBPhysicalIdentity.shared.invalidate()
        let current = lock.withLock { stopped ? [] : Array(entries.values) }
        for input in current { input.validateCapture() }
        // Restored USB preferences must prepare in quiet mode too; no visible
        // PhoneControlView is required to poll them into readiness.
        let devices = DeviceRegistry.shared.all()
        applyLaunchSelection(to: devices)
        for device in devices where selected(device.id) == .usb {
            refresh(device)
        }
        // Share the backend inspection with pointer selection, including saved
        // BLE routes and quiet mode. Explicit choices still win in applyDefault.
        for screen in ScreenCaptureManager.shared.all { inspectSystemIfNeeded(screen) }
    }

    private func inspectSystemIfNeeded(_ screen: ScreenCaptureSession) {
        let profileID = ScreenCaptureManager.shared.profileIdentity(for: screen)
        let bound = USBPhysicalIdentity.shared.knownUDID(for: screen.id)
        guard let udid = profileID ?? bound else { return }
        let key = Inspection(capture: screen.associationIdentity, udid: udid)
        let work = lock.withLock { () -> PointerSystem? in
            guard !stopped, selections[screen.id]?.backend != .usb,
                  selectionRequests[screen.id] == nil || profileID != nil else { return nil }
            if let current = inspections[screen.id], current.key == key {
                // A newly learned UUID binding can make the previously read
                // version eligible for USB without another metadata inspection.
                guard bound == udid, selectionRequests[screen.id] == nil, let version = current.system.version,
                      InputBackendKind.defaultForIOSVersion(version.version) == .usb else { return nil }
                inspections[screen.id] = (key, .checking)
                return current.system
            }
            inspections[screen.id] = (key, .checking)
            return .checking
        }
        guard let work else { return }
        DispatchQueue.global(qos: .utility).async { [self] in
            let system = work.pending
                ? try? USBBackendCompatibility.systemVersion(physicalID: profileID ?? screen.id)
                : work.version
            let eligible = system.map { InputBackendKind.defaultForIOSVersion($0.version) == .usb } == true
            let waitingForBinding = eligible && USBPhysicalIdentity.shared.knownUDID(for: screen.id) == nil
            // Publish completion only after the default decision. Otherwise a
            // reconnect could wake BLE while the native identity read blocks.
            defer {
                let current = lock.withLock {
                    guard !stopped, inspections[screen.id]?.key == key else { return false }
                    inspections[screen.id] = (key, .finished(system))
                    return true
                }
                if current {
                    // A binding notification could have raced the transition
                    // from checking to finished. Reuse this read in that case.
                    if waitingForBinding, USBPhysicalIdentity.shared.knownUDID(for: screen.id) == key.udid,
                       let latest = ScreenCaptureManager.shared.all.first(where: {
                           $0.id == screen.id && $0.associationIdentity == key.capture
                       }) {
                        inspectSystemIfNeeded(latest)
                    }
                    bluetoothRouteChanged(screen.id, false)
                }
            }
            // The serial is enough to read iOS metadata, not to select USB for
            // an opaque capture. Resolve off the UI thread and recheck ownership
            // and explicit choices after any native enumeration.
            guard let system, eligible, !waitingForBinding,
                  lock.withLock({ !stopped && inspections[screen.id]?.key == key && selectionRequests[screen.id] == nil }),
                  USBPhysicalIdentity.shared.knownUDID(for: screen.id) == key.udid,
                  USBPhysicalIdentity.shared.resolvedUDID(for: screen.id) == key.udid,
                  let device = DeviceRegistry.shared.all().first(where: {
                      $0.id == screen.id && $0.screen.associationIdentity == key.capture
                  }), ScreenCaptureManager.shared.isCurrent(device.screen),
                  (ScreenCaptureManager.shared.profileIdentity(for: device.screen) ?? key.udid) == key.udid,
                  applyDefault(physicalID: screen.id, version: system.version, inspection: key) else { return }
            log("Default input USB for iOS \(system.version): \(screen.id)")
            refresh(device)
        }
    }
    func status(_ device: Device) -> [String: Any] {
        let (state, isStopped) = lock.withLock { (selections[device.id], stopped) }
        if isStopped {
            return ["backend": (state?.backend ?? .ble).rawValue, "state": "disconnected",
                    "detail": "Application input is shutting down; no replay or restart", "capabilities": [],
                    "sessionCurrent": false]
        }
        if let state, state.transitioning || state.failure != nil {
            return ["backend": state.backend.rawValue, "state": state.failure == nil ? "preparing" : "failed",
                    "detail": state.failure ?? "Releasing previous input session", "capabilities": [],
                    "sessionCurrent": false]
        }
        guard state?.backend == .usb else { return ["backend": "ble"] }
        if let active = input(device) { return active.status }
        let activelyRefreshing = lock.withLock { refreshing.contains(device.id) }
        return Self.unpreparedStatus(captureEligible: activelyRefreshing || canPrepareCurrentCapture(for: device))
    }
    /// Close admission first, then wait for transitions, preparation and every
    /// current/retiring worker's release/PING AND exit. A bounded timeout is a
    /// failed shutdown, not permission to claim that contacts were released.
    @discardableResult
    func stop(waitTimeout: TimeInterval = 4) -> Bool {
        let (work, old, initiate) = lock.withLock { () -> (DispatchGroup, [USBDeviceInput], Bool) in
            if let shutdownWork { return (shutdownWork, [], false) }
            stopped = true
            launchUSBUDID = nil
            for id in Array(selections.keys) {
                var state = selections[id]!; _ = state.begin(state.backend); selections[id] = state
            }
            var seen = Set<ObjectIdentifier>()
            let old = (Array(entries.values) + retiring.values.flatMap { $0 }).filter {
                seen.insert(ObjectIdentifier($0)).inserted
            }
            entries.removeAll()
            let work = DispatchGroup(); work.enter(); shutdownWork = work
            return (work, old, true)
        }
        if initiate {
            for entry in old { entry.retire() }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                transitionWork.wait()
                // Do not short-circuit: all owners must get a release attempt.
                let released = old.map { $0.retireAndWait() }.allSatisfy { $0 }
                lock.withLock { shutdownReleased = released; retiring.removeAll() }
                work.leave()
            }
        }
        let timeout = waitTimeout.isFinite ? max(0, min(waitTimeout, 60)) : 0
        guard work.wait(timeout: .now() + timeout) == .success else { return false }
        return lock.withLock { shutdownReleased }
    }
}
final class USBDeviceInput {
    let physicalID: String
    let captureID: UUID
    private weak var boundScreen: ScreenCaptureSession?
    private var boundSize: CGSize?
    private var screen: ScreenCaptureSession? { lock.withLock { boundScreen } }
    private let lock = NSLock()
    private let queue: DispatchQueue
    private var client: USBTouchClient?
    private var preparationStarted = false
    private var becameReady = false
    private var failedAt: TimeInterval?
    private var readiness: InputBackendReadiness = .preparing
    private var preparationFailure: USBPreparationFailure?
    private var retired = false
    private var capturePaused = false
    var isRetired: Bool { lock.withLock { retired } }
    private var pendingMotion: USBTouchPoint?
    private var motionScheduled: UUID?
    private var admission = USBWindowInputAdmission()
    private var synchronousGesture = false
    private let wheelGate = USBWheelGate()
    private let keyboardGate = USBKeyboardGate()
    private var motionGeneration: UInt64 = 0
    private var screenValid: Bool {
        guard let screen else { return false }
        let manager = ScreenCaptureManager.shared
        return manager.isCurrent(screen) && manager.permitsPointerAssociation(for: screen)
    }
    var isReady: Bool {
        lock.withLock { !retired && readiness == .ready && client?.sessionID != nil } && screenValid
    }
    var isKeyboardReady: Bool {
        isReady && lock.withLock { client?.supportsKeyboard == true }
    }
    var isButtonsReady: Bool { isReady && lock.withLock { client?.supportsButtons == true } }
    var wakeRecoveryEvidence: (becameReady: Bool, reason: USBPreparationFailure.Reason?, failedAt: TimeInterval?) {
        lock.withLock {
            let failure = retired ? nil : (preparationFailure ?? client?.error)
            return (becameReady, failure?.reason, failedAt)
        }
    }
    var status: [String: Any] {
        let captureValid = screenValid
        return lock.withLock {
            let alive = captureValid && !retired && readiness == .ready && client?.sessionID != nil
            let failure = retired ? nil : (preparationFailure ?? client?.error)
            var result: [String: Any] = ["backend": "usb", "state": !captureValid ? "identityUnverified" : (alive ? "ready" : (failure?.readiness.rawValue ?? readiness.rawValue)),
                    "capabilities": alive ? ["tap", "swipe", "drag"] + (client?.supportsKeyboard == true ? ["text", "key"] : []) + (client?.supportsButtons == true ? USBHardwareButton.allCases.map(\.rawValue) : []) : [],
                    "requiresCalibration": false, "sessionCurrent": alive, "detail": failure?.description ?? ""]
            if !captureValid { result["reason"] = USBPreparationFailure.Reason.identityMismatch.rawValue }
            else if !alive, let failure { result["reason"] = failure.reason.rawValue }
            return result
        }
    }
    init(device: Device) {
        physicalID = device.id; captureID = device.screen.associationIdentity; boundScreen = device.screen
        boundSize = device.screen.expectedSize ?? device.screen.size
        queue = DispatchQueue(label: "iphone-use.usb-input.\(device.id)")
    }
    func prepare() {
        guard lock.withLock({
            if retired || preparationStarted { return false }
            preparationStarted = true; return true
        }) else { return }
        queue.async { [self] in
            do {
                guard !lock.withLock({ retired }) else { return }
                guard screenValid else { throw USBPreparationFailure(.identityMismatch, "USB capture identity is not verified") }
                // The worker and broker bind to the full USB UDID, not to the
                // app's capture identity (an opaque UUID on macOS 27).
                let usbUDID: String
                do { usbUDID = try USBPhysicalIdentity.shared.udid(for: physicalID) }
                catch { throw USBPreparationFailure(.identityMismatch, "USB physical identity unconfirmed: \(error)") }
                guard screenValid else { throw USBPreparationFailure(.identityMismatch, "USB capture identity changed while resolving the device") }
                let fresh = try USBTouchClient(physicalID: usbUDID)
                // A failed capture/dimension check still owns a live worker;
                // retain it for shutdown/transition release confirmation.
                lock.withLock {
                    client = fresh
                    if retired { fresh.close() }
                }
                try fresh.waitUntilReady()
                var resolvedSize = screen?.size
                if resolvedSize == nil {
                    let frameDeadline = ProcessInfo.processInfo.systemUptime + 4.0
                    while resolvedSize == nil, screenValid, !lock.withLock({ retired }),
                          ProcessInfo.processInfo.systemUptime < frameDeadline {
                        Thread.sleep(forTimeInterval: 0.05)
                        resolvedSize = screen?.size
                    }
                }
                guard screenValid, let size = resolvedSize, let dimensions = fresh.dimensions,
                      Self.captureMatchesDisplay(size, display: dimensions) else {
                    fresh.close(); throw USBPreparationFailure(.identityMismatch, "USB display/capture identity or dimensions changed")
                }
                lock.withLock {
                    guard !retired else { fresh.close(); return }
                    boundSize = size
                    becameReady = true
                    failedAt = nil
                    readiness = .ready
                    preparationFailure = nil
                }
            } catch { fail(error) }
        }
    }
    func validateCapture() {
        let manager = ScreenCaptureManager.shared
        guard let current = manager.all.first(where: {
            $0.id == physicalID && $0.associationIdentity == captureID
        }) else { retire(); return }
        let rebound = lock.withLock { () -> Bool in
            guard boundScreen !== current else { return false }
            boundScreen = current
            return true
        }
        let valid = screenValid
        let size = valid ? (current.expectedSize ?? current.size) : nil
        let action = lock.withLock { () -> (cancel: Bool, retire: Bool) in
            // Folding can preserve the physical association while replacing
            // the digitizer. Keep the previous size across a temporary frame gap.
            if let size, let boundSize, size != boundSize { return (false, true) }
            if boundSize == nil { boundSize = size }
            let wasPaused = capturePaused
            capturePaused = !valid
            let cancel = (rebound || (!valid && !wasPaused)) && !retired
            return (cancel, cancel && synchronousGesture)
        }
        // Temporary identity checks release held input without discarding an
        // idle exact-device transport. Interrupting a synchronous gesture does
        // close its worker: retire it so refresh can prepare after confirmed release.
        if action.retire { retire() }
        else if action.cancel { cancel() }
    }
    private func fail(_ error: Error) {
        keyboardGate.cancel()
        lock.withLock {
            let failure = USBPreparationFailure(error)
            readiness = failure.readiness; preparationFailure = failure; admission.clearWindow()
            failedAt = ProcessInfo.processInfo.systemUptime
            client?.close()
        }
    }
    private func current() throws -> USBTouchClient {
        guard screenValid else { throw USBInputFailure(.notReady, "USB capture identity unavailable") }
        return try lock.withLock {
            guard !retired, readiness == .ready, let client, client.sessionID != nil else {
                throw USBInputFailure(.notReady, "USB input not ready; prepare explicitly, no Bluetooth fallback")
            }
            return client
        }
    }
    private func reserveOperation() throws -> (UInt64, UUID) {
        try lock.withLock {
            guard !retired else { throw USBInputFailure(.staleSession, "USB input session retired") }
            guard let ticket = admission.beginOperation() else {
                throw USBInputFailure(.busy, "USB pointer busy or release pending")
            }
            return (motionGeneration, ticket)
        }
    }
    private func withOperation(_ perform: (UInt64) throws -> Void) throws {
        let (generation, ticket) = try reserveOperation()
        defer { finishOperation(ticket) }
        try queue.sync { try perform(generation) }
    }
    private func finishOperation(_ ticket: UUID) { lock.withLock { admission.finishOperation(ticket) } }
    func gesture(_ operation: String, points: [USBTouchPoint], duration: Double) throws {
        try USBTouchRequest.validate(operation, points: points, duration: duration)
        try withOperation { generation in
            guard beginSynchronousInput(generation: generation) else {
                throw USBInputFailure(.staleSession, "USB gesture session changed before dispatch")
            }
            defer { lock.withLock { synchronousGesture = false } }
            do { try current().send(operation, points: points, duration: duration) } catch { fail(error); throw error }
        }
    }
    func keyboard(_ strokes: [USBKeyboardStroke]) throws {
        if strokes.isEmpty { return }
        try USBKeyboardRequest.validate(strokes)
        try withOperation { try performKeyboard(strokes, generation: $0) }
    }
    func button(_ button: USBHardwareButton) throws {
        try withOperation { try performButton(button, generation: $0) }
    }
    private func performButton(_ button: USBHardwareButton, generation: UInt64) throws {
        guard beginSynchronousInput(generation: generation) else {
            throw USBInputFailure(.staleSession, "USB button session changed before dispatch")
        }
        defer { lock.withLock { synchronousGesture = false } }
        let active = try current()
        guard active.supportsButtons else { throw USBInputFailure(.unsupported, "USB Indigo button service unavailable") }
        do { try active.send(button.rawValue) } catch { fail(error); throw error }
    }
    func buttonFromWindow(_ button: USBHardwareButton,
                          completion: ((Result<Void, Error>) -> Void)? = nil) -> Bool {
        guard isButtonsReady else { return false }
        return enqueueWindowInput(cost: 1, completion: completion) { try self.performButton(button, generation: $0) }
    }
    func type(_ request: TypeTextRequest, ocr: () -> USBKeyboardObservation?) throws {
        try withOperation { generation in
            var dispatched = false
            do {
                try withKeyboardSession(generation: generation) { active in
                    try request.performUSB(ocr: ocr,
                        checkCurrent: { try self.checkKeyboardSession(active, generation: generation) },
                        send: { strokes in
                            try self.sendKeyboard(strokes, on: active, generation: generation)
                            dispatched = true
                        })
                }
            } catch let error as USBInputFailure {
                // An acknowledged earlier batch (e.g. IME toggle or pinyin)
                // remains input even if the next lease check sends nothing.
                throw error.includingPriorInput(dispatched)
            }
        }
    }
    func key(_ name: String, modifiers: [String]) throws {
        try keyboard([USBKeyboardRequest.key(name, modifiers: modifiers)])
    }

    /// Reserve this phone through clipboard verification and the single paste
    /// stroke. During discovery there are no held keys to cancel on the worker.
    func paste(prepare: (String, @escaping () -> Bool) throws -> Void) throws {
        let stroke = try USBKeyboardRequest.key("v", modifiers: ["command"])
        try withOperation { generation in
            let active = try current()
            guard active.supportsKeyboard else { throw USBInputFailure(.unsupported, StringsWorkbench.current.waitingInput) }
            try checkKeyboardSession(active, generation: generation)
            try prepare(active.physicalID) { [self] in
                (try? checkKeyboardSession(active, generation: generation)) != nil
            }
            try withKeyboardSession(generation: generation) { session in
                guard session === active else { throw USBInputFailure(.staleSession, StringsWorkbench.current.textCancelled) }
                try sendKeyboard([stroke], on: active, generation: generation)
            }
        }
    }

    func typeFromKeyboard(_ text: String, modifiers: [String]) -> Bool {
        guard let strokes = try? USBKeyboardRequest.text(text, modifiers: modifiers) else { return false }
        return enqueueKeyboard(strokes)
    }
    func keyFromKeyboard(_ name: String, modifiers: [String],
                         completion: ((Result<Void, Error>) -> Void)? = nil) -> Bool {
        guard let stroke = try? USBKeyboardRequest.key(name, modifiers: modifiers) else { return false }
        return enqueueKeyboard([stroke], completion: completion)
    }
    private func enqueueKeyboard(_ strokes: [USBKeyboardStroke],
                                 completion: ((Result<Void, Error>) -> Void)? = nil) -> Bool {
        guard isKeyboardReady else { return false }
        if strokes.isEmpty { return true }
        return enqueueWindowInput(cost: strokes.count, completion: completion) { try self.performKeyboard(strokes, generation: $0) }
    }
    /// Keyboard and Indigo buttons share admission, bounded expiry and invalidation.
    private func enqueueWindowInput(cost: Int, completion: ((Result<Void, Error>) -> Void)?,
                                    perform: @escaping (UInt64) throws -> Void) -> Bool {
        guard let ticket = keyboardGate.begin(strokes: cost) else { return false }
        guard let (generation, operation) = try? reserveOperation() else { keyboardGate.finish(ticket); return false }
        queue.async { [self] in
            defer { keyboardGate.finish(ticket); finishOperation(operation) }
            guard keyboardGate.isCurrent(ticket) else {
                completion?(.failure(USBInputFailure(.staleSession, "USB window input expired or cancelled; no replay")))
                return
            }
            do { try perform(generation); completion?(.success(())) }
            catch { completion?(.failure(error)) }
        }
        return true
    }
    private func performKeyboard(_ strokes: [USBKeyboardStroke], generation: UInt64) throws {
        try withKeyboardSession(generation: generation) { active in
            try sendKeyboard(strokes, on: active, generation: generation)
        }
    }
    /// Shared dispatch boundary for API gestures, keyboard batches and wheel work.
    /// Cancellation closes the active worker while this flag is set.
    private func beginSynchronousInput(generation: UInt64) -> Bool {
        lock.withLock {
            guard !retired, !admission.held, !admission.releasing, motionGeneration == generation else { return false }
            synchronousGesture = true; return true
        }
    }
    private func withKeyboardSession(generation: UInt64, perform: (USBTouchClient) throws -> Void) throws {
        guard beginSynchronousInput(generation: generation) else {
            throw USBInputFailure(.staleSession, "USB keyboard session changed before dispatch")
        }
        defer { lock.withLock { synchronousGesture = false } }
        let active = try current()
        guard active.supportsKeyboard else { throw USBInputFailure(.unsupported, "USB keyboard surface unavailable") }
        try perform(active)
    }
    private func checkKeyboardSession(_ active: USBTouchClient, generation: UInt64) throws {
        guard lock.withLock({ !retired && !admission.held && !admission.releasing && motionGeneration == generation }),
            try current() === active else {
            throw USBInputFailure(.staleSession, "USB keyboard session changed before dispatch")
        }
    }
    private func sendKeyboard(_ strokes: [USBKeyboardStroke], on active: USBTouchClient, generation: UInt64) throws {
        try checkKeyboardSession(active, generation: generation)
        do { try active.send("keyboard", strokes: strokes) } catch { fail(error); throw error }
    }
    func scroll(at point: USBTouchPoint, delta: Double) {
        guard delta.isFinite, abs(delta) > 0.0001, let token = wheelGate.begin() else { return }
        guard let (generation, operation) = try? reserveOperation() else { wheelGate.finish(token); return }
        queue.async { [self] in
            defer { wheelGate.finish(token); finishOperation(operation) }
            guard wheelGate.isCurrent(token) else { return }
            guard beginSynchronousInput(generation: generation) else { return }
            defer { lock.withLock { synchronousGesture = false } }
            let end = USBTouchPoint(x: point.x, y: max(0.05, min(0.95, point.y + delta)))
            do { try current().send("swipe", points: [point, end], duration: 0.18) } catch { fail(error) }
        }
    }
    @discardableResult
    func down(_ point: USBTouchPoint) -> Bool {
        guard (try? point.validate()) != nil, isReady else { return false }
        let generation = lock.withLock { () -> UInt64? in
            // Reserve before enqueue, not when the old API operation finishes.
            // A rejected mouse-down owns no move/up and is never replayed.
            guard !retired, admission.beginWindow() else { return nil }
            pendingMotion = nil; motionScheduled = nil
            return motionGeneration
        }
        guard let generation else { return false }
        wheelGate.cancel()
        keyboardGate.cancel()
        enqueue("down", point: point, generation: generation)
        return true
    }
    func move(_ point: USBTouchPoint) {
        let schedule = lock.withLock { () -> (UUID, UInt64)? in
            guard admission.held && !retired else { return nil }
            pendingMotion = point
            guard motionScheduled == nil else { return nil }
            let ticket = UUID(); motionScheduled = ticket
            return (ticket, motionGeneration)
        }
        if let (ticket, generation) = schedule {
            queue.async { [self] in
                let target = lock.withLock { () -> USBTouchPoint? in
                    guard motionScheduled == ticket else { return nil }
                    defer { pendingMotion = nil; motionScheduled = nil }; return pendingMotion
                }
                if let target { perform("move", point: target, generation: generation) }
            }
        }
    }
    func up(_ point: USBTouchPoint) {
        let work = lock.withLock { () -> (UInt64, UUID)? in
            guard !retired, let ticket = admission.endWindow() else { return nil }
            pendingMotion = nil; motionScheduled = nil; return (motionGeneration, ticket)
        }
        guard let (generation, ticket) = work else { return }
        queue.async { [self] in
            defer { lock.withLock { admission.finishRelease(ticket) } }
            perform("up", point: point, generation: generation)
        }
    }
    func cancel() {
        wheelGate.cancel()
        keyboardGate.cancel()
        let (generation, ticket, active) = lock.withLock { () -> (UInt64, UUID, USBTouchClient?) in
            pendingMotion = nil; motionScheduled = nil; motionGeneration &+= 1
            return (motionGeneration, admission.cancelWindow(), synchronousGesture ? client : nil)
        }
        if let active {
            // Closing stdin interrupts an in-flight tap/swipe immediately, not
            // after it finishes on the same serial command queue.
            active.close(); fail(AXDTX.Failure("USB gesture cancelled; explicitly reselect to prepare"))
            return
        }
        queue.async { [self] in
            defer { lock.withLock { admission.finishRelease(ticket) } }
            guard lock.withLock({ motionGeneration == generation && !retired }) else { return }
            if let client = lock.withLock({ self.client }), client.sessionID != nil {
                do { try client.send("cancel") } catch { fail(error) }
            }
        }
    }
    private func enqueue(_ operation: String, point: USBTouchPoint, generation: UInt64) {
        queue.async { [self] in perform(operation, point: point, generation: generation) }
    }
    private func perform(_ operation: String, point: USBTouchPoint, generation: UInt64) {
        guard lock.withLock({ motionGeneration == generation && !retired }) else { return }
        do { try current().send(operation, points: [point]) } catch { fail(error) }
    }
    func retire() {
        wheelGate.cancel()
        keyboardGate.cancel()
        lock.withLock {
            retired = true; readiness = .disconnected; admission.clearWindow(); pendingMotion = nil; motionScheduled = nil
            client?.close()
        }
    }
    func retireAndWait() -> Bool {
        retire()
        return queue.sync { lock.withLock { client }?.closeAndWait() ?? true }
    }

    /// CoreMediaIO iOS screen capture delivers YUV 4:2:0 frames and pads odd
    /// hardware display dimensions up to the next even integer (for example,
    /// iPhone 14 Pro / 15 / 15 Pro / 16 report 1179x2556 via CoreDevice while
    /// AVFoundation captures 1180x2556). Accept either an exact match or +1
    /// even padding of an odd display dimension without relaxing even axes.
    static func captureMatchesDisplay(_ capture: CGSize, display: (Int, Int)) -> Bool {
        guard capture.width.isFinite, capture.height.isFinite,
            capture.width > 0, capture.height > 0,
            capture.width.rounded() == capture.width,
            capture.height.rounded() == capture.height
        else { return false }
        return captureAxisMatchesDisplay(Int(capture.width), display: display.0)
            && captureAxisMatchesDisplay(Int(capture.height), display: display.1)
    }

    private static func captureAxisMatchesDisplay(_ capture: Int, display: Int) -> Bool {
        guard capture > 0, display > 0 else { return false }
        return capture == display || (display % 2 == 1 && capture == display + 1)
    }
}

/// Lock-confined admission, independent of the serial worker queue. Window
/// presses never wait behind admitted API/keyboard/wheel work, or a prior up's
/// release/PING. Old completions cannot reopen a newer release barrier.
struct USBWindowInputAdmission {
    private(set) var held = false
    private var release: UUID?
    private var operations: Set<UUID> = []
    var releasing: Bool { release != nil }
    mutating func beginOperation() -> UUID? {
        guard !held, !releasing else { return nil }
        let ticket = UUID(); operations.insert(ticket); return ticket
    }
    mutating func finishOperation(_ ticket: UUID) { operations.remove(ticket) }
    mutating func beginWindow() -> Bool {
        guard !held, !releasing, operations.isEmpty else { return false }
        held = true; return true
    }
    mutating func endWindow() -> UUID? {
        guard held else { return nil }
        return cancelWindow()
    }
    mutating func cancelWindow() -> UUID {
        held = false
        let ticket = UUID(); release = ticket; return ticket
    }
    mutating func finishRelease(_ ticket: UUID) { if release == ticket { release = nil } }
    mutating func clearWindow() { held = false; release = nil }
}

/// At most one queued/in-flight wheel swipe. Drop excess events rather than
/// replaying a backlog after the user has stopped scrolling or changed backend.
final class USBWheelGate {
    private let lock = NSLock()
    private var active: UUID?
    func begin() -> UUID? { lock.withLock {
        guard active == nil else { return nil }
        let token = UUID(); active = token; return token
    } }
    func isCurrent(_ token: UUID) -> Bool { lock.withLock { active == token } }
    func finish(_ token: UUID) { lock.withLock { if active == token { active = nil } } }
    func cancel() { lock.withLock { active = nil } }
}

/// Bounds automatic wake/unlock re-preparation to pre-session readiness gates
/// (zero commands ever dispatched) and prevents retry loops on landscape or
/// unrecognized animated lock screens.
struct USBWakeRecoveryGate {
    private var unconfirmedUnlockedRetries: Set<UUID> = []

    mutating func reset(captureID: UUID) {
        unconfirmedUnlockedRetries.remove(captureID)
    }

    mutating func permitsRetry(captureID: UUID, becameReady: Bool, reason: USBPreparationFailure.Reason?,
                               failedAt: TimeInterval?, frameRestored: Bool,
                               unlockedFrameAt: TimeInterval? = nil, now: TimeInterval) -> Bool {
        guard !becameReady, let reason else { return false }
        if frameRestored {
            unconfirmedUnlockedRetries.remove(captureID)
        }
        switch reason {
        case .deviceLocked, .displayUnavailable, .connectionUnavailable, .timedOut:
            if frameRestored { return true }
            guard let failedAt, let unlockedFrameAt,
                  now - unlockedFrameAt <= 5.0, now - failedAt >= 1.0,
                  unconfirmedUnlockedRetries.insert(captureID).inserted else { return false }
            return true
        default:
            return false
        }
    }
}
