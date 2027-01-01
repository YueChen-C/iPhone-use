import Foundation

/// A phone: its USB screen, and the Bluetooth host that drives it once matched and connected.
struct Device {
    let screen: ScreenCaptureSession
    let host: UUID?
    let bluetoothState: DeviceBluetoothState

    var id: String { screen.id }
    var lockState: DeviceLockState { DeviceLockMonitor.shared.state(for: screen) }

    var json: [String: Any] {
        var info: [String: Any] = [
            "id": id, "name": screen.name, "bluetooth": host != nil, "lockState": lockState.rawValue,
        ]
        info["bluetoothState"] = bluetoothState.rawValue
        info["input"] = USBInputController.shared.status(self)
        if let size = screen.size {
            info["width"] = Int(size.width)
            info["height"] = Int(size.height)
        }
        return info
    }
}

struct DeviceError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

extension BluetoothMatchRetry {
    enum Intent {
        case retry, recalibrate, rediscover

        // The desktop recheck measures an already matched phone separately.
        // API rediscovery must run a fresh trajectory even for a healthy pair.
        var acceptsExistingAssociation: Bool { self != .rediscover }
        func probeDecision(cached: @autoclosure () -> PointerModeCache.Decision) -> PointerModeCache.Decision {
            self == .retry ? cached() : .discover
        }
    }
}

/// Matches each phone's Bluetooth connection to its USB screen. Bluetooth does not say which
/// phone is which, so matching moves the pointer through one connection and looks for the
/// screen where it moved. Matches are saved, so a phone is matched once.
final class DeviceRegistry {
    static let shared = DeviceRegistry()

    private let lock = NSLock()
    // DeviceInput creation may wait for the Bluetooth queue. Keep it separate from
    // matching state, which Bluetooth callbacks access on that queue.
    private let inputLock = NSLock()
    private var pairings: [String: UUID] = [:]
    /// Physical identity observed when a pairing was verified. Kept separate
    /// from the capture IDs that key pairings and from the host's saved curve.
    private var pairingCalibrationIdentities: [String: DevicePairingStore.CalibrationIdentity] = [:]
    /// Cache identity includes both the BLE session and USB device. Keeping the
    /// entry together prevents an DeviceInput from being reused for another screen.
    private struct CachedInput {
        let input: DeviceInput
        let screenID: String?
        let profileScreenID: String?
        let screenObject: ObjectIdentifier?
        let routeGeneration: UUID?
        let liveAbsoluteSize: CGSize?
        let returningToBLE: Bool
        let profile: PointerProfile
        var system: IOSSystemVersion? { profile.inspection.version }
    }

    /// A normal coordinate input needs a measured curve or a positive absolute
    /// proof. Missing files (including a marker we couldn't write before USB
    /// identity was known) are not evidence of absolute positioning.
    struct PointerProfile {
        let provenAbsoluteSize: CGSize?
        let calibration: RelativePointerCalibration?
        let physicalIdentityUnresolved: Bool
        let inspection: USBInputController.PointerSystem
        let requiresSystemVerification: Bool
        var calibrationRequired: Bool { provenAbsoluteSize == nil && calibration == nil }

        init(host: UUID, udid: String?, size: CGSize?, liveAbsoluteSize: CGSize?, returningToBLE: Bool,
             inspection: USBInputController.PointerSystem, directory: URL = RelativePointerCalibration.directoryURL) {
            self.inspection = inspection
            let record = liveAbsoluteSize == nil ? PointerModeCache.load(udid: udid, directory: directory) : nil
            provenAbsoluteSize = liveAbsoluteSize ?? (returningToBLE && record?.mode == .absolute ? size : nil)
            physicalIdentityUnresolved = provenAbsoluteSize == nil && udid == nil
            calibration = provenAbsoluteSize == nil ? RelativePointerCalibration.loadMatchingScreen(
                host: host, screenSize: size, screenID: udid, directory: directory) : nil
            requiresSystemVerification = calibration != nil && (inspection.pending
                || record?.requiresCurveVerification(on: inspection.version) == true)
        }

        func admission(_ mode: PointerCalibrationMode, input: DeviceInput, size: CGSize) -> PointerCalibrationAdmission? {
            if inspection.pending && (!mode.reusesExisting || provenAbsoluteSize != size) {
                return .rejected(StringsAPI.current.calibrationCheckingSystem)
            }
            return mode.cachedAdmission(input: input, size: size, provenAbsoluteSize: provenAbsoluteSize)
        }
    }
    private enum ReplacementRecovery {
        case notApplicable
        case blocked
        case recovered([String: UUID])
    }
    private var inputs: [UUID: CachedInput] = [:]
    /// Keeps status reads from replacing a retired input between calibration
    /// measurement and its atomic profile commit.
    private var calibrationCommitReservations: [UUID: CachedInput] = [:]
    private var retiringInputs: [String: [DeviceInput]] = [:]
    private var matchPending = false
    private var usableScreenRetries: Set<String> = []
    private let matchQueue = DispatchQueue(label: "iphone-use.match")
    /// Accessed only by matchQueue (and its synchronous probe callbacks).
    private var probeSchedule = DevicePairingProbeSchedule()
    private var identityRetrySchedule = CaptureIdentityRetrySchedule()
    private var probeActivities: [ObjectIdentifier: (input: DeviceInput, sequence: UInt64)]?
    private struct ProbeEvidence {
        let session: UUID?
        var probedAbsolute = false
        var scores: [ObjectIdentifier: Int] = [:]
        var absoluteScreens: Set<ObjectIdentifier> = []
        var results: [ObjectIdentifier: DevicePairingRecovery.ProbeResult] = [:]
        var orientations: [ObjectIdentifier: RelativePointerScreenMatcher.Orientation] = [:]
        var pointerOrigins: [ObjectIdentifier: (point: CGPoint, activity: UInt64)] = [:]
        var preparedScreens: Set<ObjectIdentifier> = []
        var binding: PointerCalibrationJobs.MotionBinding?
        var reusableCurve = false
        var failure: String?
    }
    /// Recovery and generic discovery share one motion proof per host/round.
    /// Failed observations cannot immediately start the same trajectory again.
    private var probeEvidence: [UUID: ProbeEvidence] = [:]
    private var probingCancelled = false
    private var calibrationJobs = PointerCalibrationJobs()
    private var calibrationStartFailures = PointerCalibrationStartFailures()
    private var calibrationRetryTimer: DispatchSourceTimer?
    /// Persisted identities are candidates until motion confirms the physical
    /// phone and Bluetooth session. A continuously present phone retains that
    /// proof across capture remaps; separate capture verification gates input.
    struct Association: Hashable {
        let screen: UUID
        let host: UUID
        let session: UUID
    }
    private var verifiedAssociations: Set<Association> = []
    /// Never persist or carry an HID-to-capture rotation into another session.
    private var pointerOrientations: [Association: RelativePointerScreenMatcher.Orientation] = [:]

    private let pairingStore = DevicePairingStore()

    func start() {
        load()
        ScreenCaptureManager.shared.onScreensChanged = { [weak self] in
            USBInputController.shared.captureDidChange()
            self?.matchQueue.async {
                self?.syncBluetoothForCurrentScreens()
            }
            self?.scheduleMatch()
        }
        HIDPeripheral.shared.onHostsChanged = { [weak self] in
            // Dispatch off HIDPeripheral.queue before querying queue-synchronized readers.
            self?.matchQueue.async {
                guard let self else { return }
                let screens = ScreenCaptureManager.shared.all
                let sessions = self.currentHostSessions()
                self.lock.withLock {
                    self.promoteVerifiedAssociationsLocked(screens: screens, sessions: sessions)
                }
                self.reconnectSavedBluetoothHosts(for: screens)
            }
            self?.scheduleMatch()
        }
        DeviceLockMonitor.shared.onUsableFrameRestored = { [weak self] screenID in
            if let device = self?.all().first(where: { $0.id == screenID }) {
                USBInputController.shared.handleWakeObservation(for: device, frameRestored: true)
            }
            self?.scheduleMatch(usableScreenID: screenID)
            self?.matchQueue.async {
                guard let self, let device = self.all().first(where: { $0.id == screenID }),
                    device.host != nil,
                    self.lock.withLock({ self.calibrationJobs.shouldRetryOnUsableFrame(screenID: screenID) })
                else { return }
                self.automaticallyCalibrate(device, retry: true)
            }
        }
        DeviceLockMonitor.shared.onUnlockedFrameObserved = { [weak self] screenID, receivedAt in
            guard let device = self?.all().first(where: { $0.id == screenID }) else { return }
            USBInputController.shared.handleWakeObservation(
                for: device, frameRestored: false, unlockedFrameAt: receivedAt)
        }
        DeviceLockMonitor.shared.start()
        let timer = DispatchSource.makeTimerSource(queue: matchQueue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in self?.scheduleAutomaticCalibrations() }
        calibrationRetryTimer = timer
        timer.resume()
        matchQueue.async { [weak self] in
            self?.syncBluetoothForCurrentScreens()
        }
    }

    private func syncBluetoothForCurrentScreens() {
        dispatchPrecondition(condition: .onQueue(matchQueue))
        let snapshot = ScreenCaptureManager.shared.sampleScreensWithRevision()
        let sessions = currentHostSessions()
        lock.withLock {
            promoteVerifiedAssociationsLocked(screens: snapshot.screens, sessions: sessions)
        }
        HIDPeripheral.shared.setUSBScreenDemand(snapshot.retainsUSBDemand, revision: snapshot.revision)
        reconnectSavedBluetoothHosts(for: snapshot.screens)
    }

    /// Public trigger to force immediate BLE reconnect attempt for saved paired hosts.
    func reconnectBluetooth(resetExhausted: Bool = true) {
        matchQueue.async { [weak self] in
            guard let self else { return }
            let screens = ScreenCaptureManager.shared.all
            self.reconnectSavedBluetoothHosts(for: screens, manualRetry: resetExhausted)
        }
    }

    /// Reconnects hosts that unexpectedly disconnected during idle, in parallel with USB resume.
    /// Normally the retained USB demand keeps the existing Bluetooth session alive.
    func prewakeBluetoothForIdleResume(
        observeUSBTopology: @escaping () -> USBValeriaConfigurator.IOSUSBTopologyObservation =
            USBValeriaConfigurator.currentIOSUSBTopology
    ) {
        matchQueue.async { [weak self] in
            guard let self else { return }
            let topology = observeUSBTopology()
            guard topology.hasAttachedDevices else { return }
            let revision = ScreenCaptureManager.shared.mintUSBDemandRevision()
            HIDPeripheral.shared.setUSBScreenDemand(true, revision: revision)
            self.reconnectSavedBluetoothHosts(for: [], prewakeTopology: topology)
        }
    }

    func all() -> [Device] {
        buildDevices(from: ScreenCaptureManager.shared.all)
    }

    private func buildDevices(from screens: [ScreenCaptureSession]) -> [Device] {
        let sessions = currentHostSessions()
        let (pairings, verified, orientations) = lock.withLock {
            (self.pairings, self.verifiedAssociations, self.pointerOrientations)
        }
        return screens.map { screen in
            let host = pairings[screen.id].flatMap { host -> UUID? in
                guard ScreenCaptureManager.shared.isCurrent(screen), let session = sessions[host],
                    verified.contains(
                        Association(screen: screen.associationIdentity, host: host, session: session)),
                    orientations[Association(screen: screen.associationIdentity, host: host, session: session)] != nil
                else { return nil }
                return host
            }
            let state = DeviceBluetoothState.resolve(
                screenID: screen.id, matchedHost: host, pairings: pairings, connectedHosts: Set(sessions.keys))
            return Device(screen: screen, host: host, bluetoothState: state)
        }
    }

    private func currentHostSessions() -> [UUID: UUID] {
        Dictionary(
            uniqueKeysWithValues: HIDPeripheral.shared.hostDetails.compactMap { detail in
                detail.session.map { (detail.host, $0) }
            })
    }

    /// The caller holds `lock`; readers must never mint authorization as a side effect.
    private func promoteVerifiedAssociationsLocked(screens: [ScreenCaptureSession], sessions: [UUID: UUID]) {
        Self.promoteVerifiedAssociations(
            &verifiedAssociations,
            screenIdentities: Dictionary(uniqueKeysWithValues: screens.map { ($0.id, $0.associationIdentity) }),
            pairings: pairings, sessions: sessions)
    }

    /// Value-only transitions keep authorization tests independent of USB and Bluetooth hardware.
    static func promoteVerifiedAssociations(
        _ verified: inout Set<Association>, screenIdentities: [String: UUID],
        pairings: [String: UUID], sessions: [UUID: UUID]
    ) {
        for (id, identity) in screenIdentities {
            guard let host = pairings[id], let session = sessions[host],
                verified.contains(where: { $0.screen == identity && $0.host == host })
            else { continue }
            verified.insert(Association(screen: identity, host: host, session: session))
        }
    }

    static func invalidateReplacedAssociations(
        _ verified: inout Set<Association>, screenID: String, host: UUID,
        screenIdentities: [String: UUID], pairings: [String: UUID]
    ) {
        let replacedHost = pairings[screenID].flatMap { $0 == host ? nil : $0 }
        let replacedScreens = Set(
            pairings.compactMap { id, existing in
                existing == host && id != screenID ? screenIdentities[id] : nil
            })
        let identity = screenIdentities[screenID]
        verified = verified.filter {
            $0.host != replacedHost && !replacedScreens.contains($0.screen)
                && ($0.host != host || $0.screen == identity)
                && ($0.screen != identity || $0.host == host)
        }
    }

    /// Device details plus the active pointer mode. Keeping this in the status
    /// endpoint makes it possible to verify which input path the running process
    /// actually loaded, instead of inferring it from a calibration file on disk.
    func status() -> [[String: Any]] {
        all().map { device in
            var info = device.json
            if let host = device.host {
                let cached = inputSnapshot(for: host, screen: device.screen)
                let deviceInput = cached.input
                var pointer = deviceInput.pointerStatus
                pointer["iosVersion"] = cached.system?.version
                pointer["iosBuild"] = cached.system?.build
                pointer["iosVersionPending"] = cached.profile.inspection.pending
                if !ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen) {
                    pointer["ready"] = false
                    pointer["state"] = "screen-unverified"
                }
                pointer["host"] = host.uuidString
                let context = calibrationFailureContext(
                    for: device.screen, host: host, session: deviceInput.session,
                    route: cached.routeGeneration ?? USBInputController.shared.generation(device.id))
                let (adaptation, startFailure): ([String: Any]?, String?) = lock.withLock {
                    let adaptation = deviceInput.session.flatMap { session in
                        calibrationJobs.status(screenID: device.id, identity: .init(
                            screenID: device.id, host: host, session: session))
                    }
                    return (adaptation, calibrationStartFailures.reason(for: context))
                }
                if let automaticCalibration = Self.automaticCalibrationStatus(
                    adaptation: adaptation, startFailure: startFailure,
                    needsCalibration: deviceInput.needsCalibration,
                    hasPhysicalIdentity: cached.profileScreenID != nil)
                {
                    pointer["automaticCalibration"] = automaticCalibration
                }
                info["pointer"] = pointer
            } else {
                let context = calibrationFailureContext(for: device.screen, host: nil, session: nil,
                    route: USBInputController.shared.generation(device.id))
                let reason = lock.withLock { calibrationStartFailures.reason(for: context) }
                var pointer: [String: Any] = ["state": "unpaired"]
                if let reason { pointer["automaticCalibration"] = ["state": "not_started", "reason": reason] }
                info["pointer"] = pointer
            }
            return info
        }
    }

    static func automaticCalibrationStatus(
        adaptation: [String: Any]?, startFailure: String?,
        needsCalibration: Bool, hasPhysicalIdentity: Bool
    ) -> [String: Any]? {
        if let startFailure, adaptation?["state"] as? String != "measuring" {
            return ["state": "not_started", "reason": startFailure]
        }
        if let adaptation { return adaptation }
        guard needsCalibration, !hasPhysicalIdentity else { return nil }
        return [
            "state": "waiting_for_physical_identity",
            "reason": StringsAPI.current.physicalIdentityUnresolved,
        ]
    }

    private func calibrationFailureContext(
        for screen: ScreenCaptureSession, host: UUID?, session: UUID?, route: UUID
    ) -> PointerCalibrationStartFailures.Context {
        .init(screenID: screen.id, source: screen.sourceInstanceID, run: screen.captureRun,
            route: route, host: session == nil ? nil : host, session: session)
    }

    /// Connected Bluetooth hosts that no present screen is matched to.
    func unmatchedHosts() -> [UUID] {
        let matched = Set(all().compactMap(\.host))
        return HIDPeripheral.shared.connectedHosts.filter { !matched.contains($0) }
    }

    /// Explain which gate currently limits a match request. The legacy
    /// `matched` response remains the list of newly committed associations.
    func matchDiagnostics(found: [String: UUID], probeRequested: Bool) -> [String: Any] {
        let manager = ScreenCaptureManager.shared
        let screens = bluetoothAssociationScreens
        let hosts = HIDPeripheral.shared.connectedHosts
        let pointerReadyHosts = hosts.filter { host in
            let session = HIDPeripheral.shared.connectionSession(for: host)
            return !HIDPeripheral.shared.subscribedPointerReports(for: host, session: session).isEmpty
        }
        let devices = all()
        let unmatchedHostList = unmatchedHosts()
        let unmatchedHostCount = unmatchedHostList.count
        let probeSnapshot = matchQueue.sync { probeEvidence }
        let relevantEvidence = unmatchedHostList.compactMap { probeSnapshot[$0] }
        let probeFailure = relevantEvidence.compactMap(\.failure).first
        let probeHitCount = relevantEvidence.reduce(0) { total, evidence in
            total + evidence.results.values.filter { $0 == .hit }.count
        }
        let phase = MatchDiagnosticsPhase.classify(
            newMatches: found.count,
            associationPermitted: manager.permitsPointerAssociation,
            screenCount: screens.count,
            screensWithFrames: screens.filter { $0.frame() != nil }.count,
            connectedHostCount: hosts.count,
            pointerReadyHostCount: pointerReadyHosts.count,
            unmatchedScreenCount: devices.filter { $0.host == nil }.count,
            unmatchedHostCount: unmatchedHostCount, probeFailure: probeFailure,
            probeHitCount: probeHitCount, commitRejected: found.isEmpty && probeHitCount > 0)
        let strings = StringsAPI.current
        return [
            "phase": phase,
            "reason": strings.matchReason(phase),
            "probeRequested": probeRequested,
            "probePolicy": strings.matchProbePolicy,
            "probeStage": probeFailure ?? (probeHitCount > 0 ? "motion_observed_commit_recheck" : "not_observed"),
            "newMatches": found.count,
            "eligibleScreens": screens.count,
            "screensWithFrames": screens.filter { $0.frame() != nil }.count,
            "connectedHosts": hosts.count,
            "pointerReadyHosts": pointerReadyHosts.count,
            "unmatchedScreens": devices.filter { $0.host == nil }.count,
            "unmatchedHosts": unmatchedHostCount,
        ]
    }

    /// Start calibration for selected devices and return an immediate per-screen
    /// admission result. The long-running progress remains available in /status.
    func startCalibration(
        devices: [Device], retry: Bool = true, verifyOnly: Bool = false
    ) -> [[String: String]] {
        devices.map { device in
            automaticallyCalibrate(device, retry: retry, verifyOnly: verifyOnly).response(screenID: device.id)
        }
    }

    /// A phone by id, name or id prefix. Without a query there must be exactly one phone.
    func find(_ query: String?) throws -> Device {
        let devices = all()
        if let query, !query.isEmpty {
            let q = query.lowercased()
            let hit =
                devices.first { $0.id.lowercased() == q } ?? devices.first { $0.screen.name.lowercased() == q }
                ?? devices.first { $0.id.lowercased().hasPrefix(q) }
            guard let hit else {
                throw DeviceError(StringsAPI.current.noPhoneMatches(query, Self.describe(devices)))
            }
            return hit
        }
        guard !devices.isEmpty else {
            throw DeviceError(StringsAPI.current.noScreen)
        }
        guard devices.count == 1 else {
            throw DeviceError(StringsAPI.current.multiplePhones(devices.count, Self.describe(devices)))
        }
        return devices[0]
    }

    /// Resolve only an already verified connection. A normal input request must
    /// never restart discovery after it has just cancelled background motion.
    func input(for device: Device) throws -> DeviceInput {
        let matched = try find(device.id)
        guard USBInputController.shared.permitsBLE(matched.id, generation: nil) else {
            throw DeviceError("Selected input backend is not ready for Bluetooth; no cross-backend fallback")
        }
        if let host = matched.host {
            guard ScreenCaptureManager.shared.permitsPointerAssociation(for: matched.screen) else {
                throw DeviceError(StringsAPI.current.screenIdentityUnverified(matched.screen.name))
            }
            return input(for: host, screen: matched.screen)
        }
        if matched.bluetoothState == .disconnected {
            throw DeviceError(
                StringsAPI.current.noBluetoothConnection(
                    device.screen.name, HIDPeripheral.shared.localName))
        }
        throw DeviceError(StringsAPI.current.ambiguousBluetooth(device.screen.name))
    }

    func input(for host: UUID, screen: ScreenCaptureSession? = nil) -> DeviceInput {
        inputSnapshot(for: host, screen: screen).input
    }

    private func inputSnapshot(for host: UUID, screen: ScreenCaptureSession?) -> CachedInput {
        // Resolve the profile before taking the input cache lock to avoid nesting it with the manager lock.
        let calibrationID = screen.flatMap { profileIdentity(for: $0) }
        return inputLock.withLock {
            // Serialize the session snapshot with cache access so a delayed old
            // session cannot replace a newer DeviceInput and split the input queues.
            let session = HIDPeripheral.shared.connectionSession(for: host)
            let inspection = screen.map { USBInputController.shared.pointerSystem(for: $0, udid: calibrationID) } ?? .finished(nil)
            let screenID = screen?.id
            let routeGeneration = screenID.map { USBInputController.shared.generation($0) }
            let screenSize = screen?.size
            let (orientation, absoluteSize, returningToBLE, curveVerification) = lock.withLock {
                () -> (RelativePointerScreenMatcher.Orientation?, CGSize?, Bool, PointerCalibrationJobs.CurveVerification?) in
                guard let screen, let session, let routeGeneration else { return (nil, nil, false, nil) }
                let orientation = pointerOrientations[
                    Association(screen: screen.associationIdentity, host: host, session: session)]
                let binding = screenSize.map { size in
                    PointerCalibrationJobs.MotionBinding(
                        identity: .init(screenID: screen.id, host: host, session: session),
                        capture: screen.associationIdentity, routeGeneration: routeGeneration, size: size)
                }
                let live = binding.map(calibrationJobs.usesAbsolute) == true
                let returning = orientation != nil && binding.map(calibrationJobs.absoluteBeforeRouteChange) == true
                let verification = calibrationID.map { calibrationJobs.curveVerification(for: $0) }
                return (orientation, live ? screenSize : nil, returning, verification)
            }
            if let reserved = calibrationCommitReservations[host],
                reserved.input.session == session, reserved.screenID == screenID,
                reserved.profileScreenID == calibrationID,
                reserved.routeGeneration == routeGeneration,
                reserved.screenObject == screen.map(ObjectIdentifier.init)
            {
                return reserved
            }
            if let cached = inputs[host], !cached.input.isRetired,
                cached.input.session == session, cached.screenID == screenID,
                cached.profileScreenID == calibrationID,
                cached.profile.inspection == inspection,
                cached.input.curveVerification === curveVerification,
                cached.routeGeneration == routeGeneration,
                cached.liveAbsoluteSize == absoluteSize,
                cached.returningToBLE == returningToBLE,
                cached.screenObject == screen.map(ObjectIdentifier.init),
                orientation == nil || cached.input.pointerOrientation == orientation
            {
                return cached
            }
            if let old = inputs[host], let id = old.screenID,
               old.routeGeneration != routeGeneration {
                retiringInputs[id, default: []].append(old.input)
            }
            let profile = PointerProfile(host: host, udid: calibrationID, size: screenSize,
                liveAbsoluteSize: absoluteSize, returningToBLE: returningToBLE, inspection: inspection)
            let input = makeInput(
                host: host, session: session, screen: screen, routeGeneration: routeGeneration,
                profileScreenID: calibrationID, profile: profile, curveVerification: curveVerification)
            let cached = CachedInput(
                input: input, screenID: screenID, profileScreenID: calibrationID,
                screenObject: screen.map(ObjectIdentifier.init), routeGeneration: routeGeneration,
                liveAbsoluteSize: absoluteSize, returningToBLE: returningToBLE, profile: profile)
            inputs[host] = cached
            return cached
        }
    }

    /// Use the identity published by capture discovery. This lookup must not
    /// enumerate USB or vary with the native attachment cache's expiry.
    func profileIdentity(for screen: ScreenCaptureSession) -> String? {
        ScreenCaptureManager.shared.profileIdentity(for: screen)
    }

    /// Returns a cached input for a still-current Bluetooth session without
    /// changing the screen identity associated with the normal input cache.
    /// Recovery uses this only for its isolated probe: an absent USB screen
    /// must not cause an old input queue to be rebound to the newly discovered
    /// screen before the probe proves the replacement.
    private func cachedInput(for host: UUID, session: UUID) -> DeviceInput? {
        inputLock.withLock {
            guard let cached = inputs[host], cached.input.session == session else { return nil }
            return cached.input
        }
    }

    /// Called while inputLock is held. Resolve calibration and the live screen
    /// provider once for each cached session/screen pair.
    private func makeInput(
        host: UUID, session: UUID?, screen: ScreenCaptureSession?, routeGeneration: UUID?, profileScreenID: String?,
        profile: PointerProfile, curveVerification: PointerCalibrationJobs.CurveVerification?
    ) -> DeviceInput {
        let screenID = screen?.id
        let calibration = profile.calibration
        let provenAbsoluteSize = profile.provenAbsoluteSize
        let rejected =
            provenAbsoluteSize == nil && (screenID.flatMap { id in
                session.map { session in
                    lock.withLock {
                        calibrationJobs.hasRejectedCalibration(.init(screenID: id, host: host, session: session))
                    }
                }
            } ?? false)
        let input = DeviceInput(
            host: host, session: session, calibration: calibration,
            calibrationRequired: profile.calibrationRequired,
            requiresSystemVerification: profile.requiresSystemVerification,
            physicalIdentityUnresolved: profile.physicalIdentityUnresolved,
            calibrationFilePresent: provenAbsoluteSize == nil && FileManager.default.fileExists(
                atPath: RelativePointerCalibration.fileURL(host: host).path),
            calibrationRejected: rejected,
            curveVerification: curveVerification,
            calibrationIsVerified: { [weak self] in
                guard calibration != nil else { return true }
                guard let self, let screenID, let session else { return false }
                return self.lock.withLock {
                    self.calibrationJobs.isVerified(.init(screenID: screenID, host: host, session: session))
                }
            },
            relativePointerOrientation: lock.withLock {
                guard let screen, let session else { return .identity }
                return pointerOrientations[
                    Association(screen: screen.associationIdentity, host: host, session: session)] ?? .identity
            },
            screenSize: screenID.map { id in
                // USB reconnect creates a new ScreenCaptureSession while the
                // Bluetooth session may remain unchanged.
                { ScreenCaptureManager.shared.all.first { $0.id == id }?.size }
            },
            inputIsAllowed: { [weak screen] in
                let manager = ScreenCaptureManager.shared
                guard let screen else { return screenID == nil && manager.permitsPointerAssociation }
                return USBInputController.shared.permitsBLE(screen.id, generation: routeGeneration)
                    && manager.permitsPointerAssociation(for: screen)
                    && (profileScreenID == nil || manager.profileIdentity(for: screen) == profileScreenID)
                    && (provenAbsoluteSize == nil || screen.size == provenAbsoluteSize)
            })
        return input
    }

    private func loadCalibration(
        host: UUID, screen: ScreenCaptureSession?, profileScreenID: String? = nil
    ) -> RelativePointerCalibration? {
        guard let screen, let profileScreenID else { return nil }
        return RelativePointerCalibration.loadMatchingScreen(
            host: host, screenSize: screen.size, screenID: profileScreenID)
    }

    func pair(_ device: Device, host: UUID) {
        store([device.id: host], motionVerified: false)
        bluetoothRouteDidChange(device.id, retry: true)
        scheduleMatch()
    }

    func isAutomaticallyCalibrating(screenID: String) -> Bool {
        lock.withLock { calibrationJobs.isRunning(screenID: screenID) }
    }

    /// Cancels measurement or discovery without waiting behind its input queue
    /// or trying to rematch the phone. The actual user action can then proceed.
    func cancelBackgroundMotion(for device: Device) {
        // A USB route being prepared at startup also has no Bluetooth host.
        // Cancel only this screen's input, never a different phone's discovery.
        // Unowned probes check capture and route generations before each send.
        let input = inputLock.withLock {
            inputs.values.first { $0.screenID == device.id }?.input
        }
        input?.cancelBackgroundMotion()
    }

    func releaseForBackendSwitch(_ device: Device) -> Bool {
        let old = inputLock.withLock { () -> [DeviceInput] in
            var old = retiringInputs[device.id] ?? []
            for cached in inputs.values where cached.screenID == device.id {
                if !old.contains(where: { $0 === cached.input }) { old.append(cached.input) }
            }
            retiringInputs[device.id] = old
            return old
        }
        let unreleased = old.filter { !$0.releaseForBackendSwitch() }
        inputLock.withLock { retiringInputs[device.id] = unreleased }
        return unreleased.isEmpty
    }

    /// Reuse saved curves unless an OS change or a measured mismatch requires verification.
    @discardableResult
    private func automaticallyCalibrate(
        _ device: Device, retry: Bool = false, verifyOnly: Bool = false
    ) -> PointerCalibrationAdmission {
        startPointerCalibration(device, retry: retry, mode: verifyOnly ? .verifyOnly : .automatic)
    }

    /// Choose the coordinate mode from observed landings on the exact capture
    /// selected when the button was pressed, not the iOS version or saved curve.
    func recalibrate(
        _ device: Device, onPhaseChange: @escaping (PointerRecalibrationPhase) -> Void,
        completion: @escaping (Result<PointerRecalibrationResult, Error>) -> Void
    ) {
        withManualBluetoothAssociation(for: device, intent: .recalibrate, onPhaseChange: onPhaseChange) { result, route in
            do {
                let current = try result.get()
                onPhaseChange(.checkingPointer)
                if case .rejected(let reason) = self.startPointerCalibration(
                    current, retry: true, mode: .recalibrate, expectedRoute: route, completion: completion)
                {
                    throw DeviceError(reason)
                }
            } catch {
                completion(.failure(error))
            }
        }
    }

    func retryBluetoothAssociation(_ device: Device, completion: @escaping (Result<Void, Error>) -> Void) {
        withManualBluetoothAssociation(for: device) { result, route in
            do {
                let current = try result.get()
                _ = self.startPointerCalibration(current, retry: false, mode: .automatic, expectedRoute: route)
                completion(.success(()))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func withManualBluetoothAssociation(
        for device: Device, intent: BluetoothMatchRetry.Intent = .retry, onPhaseChange: ((PointerRecalibrationPhase) -> Void)? = nil,
        completion: @escaping (Result<Device, Error>, UUID) -> Void
    ) {
        let route = USBInputController.shared.generation(device.id)
        let target = device.screen.recalibrationTarget
        guard USBInputController.shared.permitsBLE(device.id, generation: route),
            device.lockState != .suspected, device.lockState != .paused
        else {
            matchQueue.async { completion(.failure(BluetoothMatchRetryError.unavailable), route) }
            return
        }
        let expectedSession = device.host.flatMap { HIDPeripheral.shared.connectionSession(for: $0) }
        ScreenCaptureManager.shared.recheckSingleDeviceProfile(for: device.screen, run: target.run, onScheduled: {
            onPhaseChange?(.verifyingIdentity)
        }) {
            self.matchQueue.async {
                completion(Result {
                    try self.ensureBluetoothAssociation(
                        for: device, route: route, target: target, expectedSession: expectedSession,
                        intent: intent, onMatching: { onPhaseChange?(.matchingBluetooth) })
                }, route)
            }
        }
    }

    /// A manual recovery works even if the automatic retry budget has run
    /// out. It does not reset that budget or force a rematch on other phones.
    private func ensureBluetoothAssociation(
        for device: Device, route: UUID, target: PointerRecalibrationTarget, expectedSession: UUID?,
        intent: BluetoothMatchRetry.Intent, onMatching: () -> Void
    ) throws -> Device {
        dispatchPrecondition(condition: .onQueue(matchQueue))
        let manager = ScreenCaptureManager.shared
        let devices = all()
        guard let current = devices.first(where: { $0.screen.recalibrationTarget == target }),
            USBInputController.shared.permitsBLE(current.id, generation: route),
            current.lockState != .suspected, current.lockState != .paused,
            manager.permitsPointerAssociation(for: current.screen), current.screen.size != nil,
            device.host == nil || (device.host == current.host && expectedSession != nil
                && current.host.flatMap { HIDPeripheral.shared.connectionSession(for: $0) } == expectedSession)
        else { throw BluetoothMatchRetryError.unavailable }
        if current.host != nil && intent.acceptsExistingAssociation { return current }
        guard current.bluetoothState.canRecheckPointer else { throw BluetoothMatchRetryError.unavailable }
        if intent == .rediscover {
            guard !isAutomaticallyCalibrating(screenID: current.id) else { throw DeviceInput.InputError.pointerBusy }
            guard !USBInputController.shared.pointerSystem(for: current.screen, udid: profileIdentity(for: current.screen)).pending
            else { throw DeviceError(StringsAPI.current.calibrationCheckingSystem) }
        }
        // A different phone using USB Touch can still own an unknown BLE
        // connection. Count it for ambiguity even though we never probe it.
        let unresolved = Set(devices.filter { $0.host == nil }.map(\.id))
        let pairings = lock.withLock { self.pairings }
        let sessions = currentHostSessions()
        guard let host = current.host ?? BluetoothMatchRetry.candidate(
            for: current.id, unresolvedScreenIDs: unresolved, pairings: pairings, connectedHosts: Set(sessions.keys)
        ) else { throw BluetoothMatchRetryError.ambiguous }
        guard let session = sessions[host],
            expectedSession == nil || expectedSession == session,
            current.host == nil || pairings[current.id] == host,
            !HIDPeripheral.shared.subscribedPointerReports(for: host, session: session).isEmpty
        else { throw BluetoothMatchRetryError.unavailable }

        onMatching()
        beginProbeRound()
        defer { probeActivities = nil }
        log("manual Bluetooth matching started for \(current.screen.name)")
        let isCurrent = {
            USBInputController.shared.permitsBLE(current.id, generation: route)
                && HIDPeripheral.shared.connectionSession(for: host) == session
        }
        guard probe(host, among: [current.screen], intent: intent, isCurrent: isCurrent) === current.screen else {
            guard isCurrent() else { throw BluetoothMatchRetryError.unavailable }
            log("manual Bluetooth matching found no unique pointer motion on \(current.screen.name)")
            throw BluetoothMatchRetryError.notObserved
        }
        guard isCurrent(), store([current.id: host], expectingPairings: pairings, intent: intent),
            let verified = all().first(where: { $0.screen === current.screen && $0.host == host })
        else { throw BluetoothMatchRetryError.unavailable }
        log("manual Bluetooth matching verified for \(current.screen.name)")
        return verified
    }

    /// Explicit single-phone recovery. Never clear pairings or run discovery
    /// on the other phones as a side effect of selecting this one.
    func rediscoverPointer(for device: Device) throws -> (host: UUID, admission: PointerCalibrationAdmission) {
        let route = USBInputController.shared.generation(device.id)
        let target = device.screen.recalibrationTarget
        let session = device.host.flatMap { HIDPeripheral.shared.connectionSession(for: $0) }
        return try matchQueue.sync {
            let verified = try ensureBluetoothAssociation(for: device, route: route, target: target,
                expectedSession: session, intent: .rediscover, onMatching: {})
            guard let host = verified.host, let evidence = probeEvidence[host], let binding = evidence.binding,
                binding.identity.session == HIDPeripheral.shared.connectionSession(for: host),
                binding.routeGeneration == route, verified.screen.recalibrationTarget == target
            else { throw BluetoothMatchRetryError.unavailable }
            let absolute = evidence.absoluteScreens.contains(ObjectIdentifier(verified.screen))
            let admission = startPointerCalibration(verified, retry: true,
                mode: absolute ? .automatic : .rediscoveredRelative, expectedRoute: route, expectedBinding: binding)
            return (host, admission)
        }
    }

    private func startPointerCalibration(
        _ device: Device, retry: Bool, mode: PointerCalibrationMode,
        expectedRoute: UUID? = nil, expectedBinding: PointerCalibrationJobs.MotionBinding? = nil,
        completion: ((Result<PointerRecalibrationResult, Error>) -> Void)? = nil
    ) -> PointerCalibrationAdmission {
        let routeGeneration = expectedRoute ?? USBInputController.shared.generation(device.id)
        let context = calibrationFailureContext(
            for: device.screen, host: device.host,
            session: device.host.flatMap { HIDPeripheral.shared.connectionSession(for: $0) }, route: routeGeneration)
        let strings = StringsAPI.current
        func record(_ outcome: PointerCalibrationAdmission, for failureContext: PointerCalibrationStartFailures.Context)
            -> PointerCalibrationAdmission
        {
            lock.withLock {
                calibrationStartFailures.record(
                    outcome, for: failureContext, measuring: calibrationJobs.isRunning(screenID: device.id))
            }
            return outcome
        }
        func rejected(_ reason: String) -> PointerCalibrationAdmission { record(.rejected(reason), for: context) }
        guard USBInputController.shared.permitsBLE(device.id, generation: routeGeneration) else {
            return rejected(strings.calibrationRequiresBluetooth)
        }
        guard device.lockState != .suspected, device.lockState != .paused else {
            return rejected(strings.calibrationRequiresUnlockedScreen)
        }
        guard ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen) else {
            return rejected(strings.calibrationRequiresDisplayIdentity)
        }
        guard let host = device.host else {
            return rejected(device.bluetoothState == .disconnected
                ? strings.calibrationSessionNotEstablished : strings.calibrationRequiresMatchedHost)
        }
        guard let size = device.screen.size, size.width <= 4096, size.height <= 4096 else {
            return rejected(strings.calibrationRequiresFrame)
        }
        guard let expectedSession = context.session else { return rejected(strings.calibrationSessionNotEstablished) }
        // The capture route publishes identity evidence before calibration can use it.
        let cached = inputSnapshot(for: host, screen: device.screen)
        let input = cached.input
        let currentSession = HIDPeripheral.shared.connectionSession(for: host)
        guard input.session == expectedSession, currentSession == expectedSession else {
            // Report the failed start in the session that status will now see.
            let currentContext = context.withSession(host: host, session: currentSession)
            return record(.rejected(strings.calibrationSessionChanged), for: currentContext)
        }
        guard !input.isRetired else { return rejected(strings.calibrationRetryUnavailable) }
        let session = expectedSession
        guard cached.routeGeneration == routeGeneration else { return rejected(strings.calibrationRequiresBluetooth) }
        let identity = PointerCalibrationJobs.Identity(screenID: device.id, host: host, session: session)
        let binding = PointerCalibrationJobs.MotionBinding(identity: identity, capture: device.screen.associationIdentity,
            routeGeneration: routeGeneration, size: size)
        if let expectedBinding {
            guard expectedBinding == binding, lock.withLock({
                mode == .rediscoveredRelative ? calibrationJobs.matchedRelative(binding) : calibrationJobs.usesAbsolute(binding)
            }) else { return rejected(strings.calibrationPairingChanged) }
        }
        if let admission = cached.profile.admission(mode, input: input, size: size) {
            return record(admission, for: context)
        }
        guard let profileScreenID = cached.profileScreenID else {
            return rejected(strings.physicalIdentityUnresolved)
        }
        let relativeMatched = lock.withLock {
            calibrationJobs.matchedRelative(binding, requiresSystemVerification: cached.profile.requiresSystemVerification)
        }
        let absoluteReady = mode.probesAbsolute(relativeMatched: relativeMatched)
            && HIDPeripheral.shared.isReady(report: .absolutePointer, host: host, session: session)
        let reportReady = absoluteReady || HIDPeripheral.shared.isReady(report: .relativeMouse, host: host, session: session)
        guard reportReady else {
            return rejected(strings.calibrationRequiresPointerSubscription)
        }
        let identityConfirmed = {
            let manager = ScreenCaptureManager.shared
            return manager.identityState == .singleDevice || manager.identityVerified(for: device.screen)
        }
        // Restricted fallback matching proves motion ownership, but cannot
        // justify rewriting a template under an unconfirmed physical USB ID.
        guard !mode.savesProfile || identityConfirmed() else {
            return rejected(strings.calibrationRequiresVerifiedProfileIdentity)
        }
        let activity = input.inputActivitySequence
        let began = lock.withLock { () -> (Bool, String?) in
            guard pairings[device.id] == host else {
                return (false, strings.calibrationPairingChanged)
            }
            guard calibrationJobs.begin(identity, retry: retry, mode: mode) else {
                return (false, strings.calibrationRetryUnavailable)
            }
            calibrationStartFailures.clear(screenID: device.id)
            return (true, nil)
        }
        guard began.0 else {
            let reason = began.1 ?? strings.calibrationStartFailed
            // Periodic polling must not replace the previous job's result.
            return retry ? rejected(reason) : .rejected(reason)
        }
        log("automatic pointer calibration started for \(device.screen.name)")
        DispatchQueue.global(qos: .userInitiated).async {
            var failure: Error?
            var verifiedProfile: RelativePointerCalibration?
            var saved = false
            var reused = false
            var result: PointerRecalibrationResult = .relative
            defer {
                self.inputLock.withLock {
                    if self.calibrationCommitReservations[host]?.input === input {
                        self.calibrationCommitReservations[host] = nil
                    }
                }
                self.lock.withLock {
                    self.calibrationJobs.finish(
                        identity, failure: failure.map { String(describing: $0) },
                        profile: verifiedProfile, saved: saved, reused: reused,
                        userInterrupted: failure != nil && input.inputActivitySequence != activity)
                }
                if let failure { completion?(.failure(failure)) }
                else { completion?(.success(result)) }
            }
            let isReady = { (report: ReportID) in
                USBInputController.shared.permitsBLE(device.id, generation: routeGeneration)
                    && ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen) && input.isCurrentSession
                    && HIDPeripheral.shared.isReady(report: report, host: host, session: session)
                    && self.lock.withLock { self.pairings[device.id] == host }
                    && ScreenCaptureManager.shared.all.contains { $0 === device.screen }
                    && self.profileIdentity(for: device.screen) == profileScreenID
                    && device.screen.size == size
                    && (!mode.savesProfile || identityConfirmed())
            }
            do {
                let originalFiles = try RelativePointerCalibration.storageSnapshot(host: host, screenID: profileScreenID)
                guard
                    !mode.reusesExisting || self.loadCalibration(host: host, screen: device.screen, profileScreenID: profileScreenID)
                        == input.calibration
                else { throw DeviceError("pointer calibration changed before measurement; reload it first") }
                let measureRelative = {
                    var lastSequence = device.screen.observationFrame()?.sequence ?? 0
                    let expectedCaptureRun = device.screen.captureRun
                    return try input.measureRelativePointer(
                        screenID: profileScreenID, size: size, activity: activity,
                        reuseExisting: mode.verifyExistingCurve(input.calibration, size: size),
                        isReady: { isReady(.relativeMouse) },
                        capture: { device.screen.thumbnail(width: Int(size.width), height: Int(size.height)) },
                        captureAfter: { boundary in
                            guard let observation = device.screen.pairingObservation(
                                width: Int(size.width), height: Int(size.height), includeFullResolution: false,
                                afterSequence: lastSequence, afterReceivedAt: boundary,
                                expectedCaptureRun: expectedCaptureRun)
                            else { return nil }
                            lastSequence = observation.sequence
                            return observation.pixels
                        },
                        onMismatch: {
                            self.lock.withLock { self.calibrationJobs.rejectExisting(identity) }
                            log("saved pointer curve no longer matches \(device.screen.name); measuring replacement")
                        },
                        progress: { count in
                            self.lock.withLock { self.calibrationJobs.progress(identity, count: count) }
                        })
                }
                let measurement = try mode.measure(
                    relativeMatched: relativeMatched,
                    verifyAbsolute: {
                        // Missing transport support is different from an interrupted probe.
                        guard HIDPeripheral.shared.isReady(report: .absolutePointer, host: host, session: session) else {
                            log("absolute pointer report unavailable for \(device.screen.name); checking relative fallback")
                            return false
                        }
                        var lastSequence = device.screen.observationFrame()?.sequence ?? 0
                        let expectedRun = device.screen.captureRun
                        let verified = try input.verifyAbsolutePointer(
                            activity: activity, isReady: { isReady(.absolutePointer) },
                            capture: {
                                device.screen.thumbnail(width: PointerScreenMatcher.width, height: PointerScreenMatcher.height)
                            },
                            captureAfter: { boundary in
                                guard let observation = device.screen.pairingObservation(
                                    width: PointerScreenMatcher.width, height: PointerScreenMatcher.height,
                                    includeFullResolution: false, afterSequence: lastSequence,
                                    afterReceivedAt: boundary, expectedCaptureRun: expectedRun)
                                else { return nil }
                                lastSequence = observation.sequence
                                return observation.pixels
                            })
                        if !verified {
                            log("absolute pointer targets did not match for \(device.screen.name); checking relative fallback")
                        }
                        return verified
                    }, measureRelative: measureRelative)
                let resolution: AutomaticPointerCalibration.Resolution?
                switch measurement {
                case .absolute:
                    result = .absolute
                    resolution = nil
                case .measuredRelative(let measured):
                    result = .relative
                    resolution = measured
                }
                let report: ReportID = result == .absolute ? .absolutePointer : .relativeMouse
                guard isReady(report) else { throw DeviceError("device changed during pointer calibration") }
                guard try RelativePointerCalibration.storageSnapshot(host: host, screenID: profileScreenID) == originalFiles
                else {
                    throw DeviceError("pointer calibration files changed during measurement; existing files preserved")
                }
                let profile = resolution?.profile
                verifiedProfile = profile
                if !mode.savesProfile {
                    log("automatic pointer measurement verified for \(device.screen.name); saved profile unchanged")
                    return
                }
                // A probe queued after measurement can call back into the
                // registry from this input queue. Reserve the exact cache entry
                // before retiring, so /status cannot replace it in the commit
                // window. No registry lock is held while waiting on the input queue.
                let reserved = self.inputLock.withLock { () -> Bool in
                    guard let cached = self.inputs[host], cached.input === input,
                        cached.screenID == device.id, cached.profileScreenID == profileScreenID,
                        cached.routeGeneration == routeGeneration,
                        cached.screenObject == ObjectIdentifier(device.screen)
                    else { return false }
                    self.calibrationCommitReservations[host] = cached
                    return true
                }
                guard reserved else {
                    throw DeviceError("pointer input changed before automatic pointer calibration commit")
                }
                try input.retireForCalibrationReload(ifActivityUnchanged: activity)
                guard self.profileIdentity(for: device.screen) == profileScreenID else {
                    throw DeviceError("physical USB identity changed before saving pointer calibration")
                }
                guard USBInputController.shared.permitsBLE(device.id, generation: routeGeneration),
                    ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen),
                    HIDPeripheral.shared.connectionSession(for: host) == session,
                    HIDPeripheral.shared.isReady(report: report, host: host, session: session),
                    ScreenCaptureManager.shared.all.contains(where: { $0 === device.screen }),
                    device.screen.size == size
                else { throw DeviceError("device changed before saving pointer calibration") }
                // Cache construction can wait for Bluetooth callbacks that
                // need the registry lock, so acquire the cache lock first.
                try self.inputLock.withLock {
                    try self.lock.withLock {
                        guard USBInputController.shared.permitsBLE(device.id, generation: routeGeneration),
                            ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen),
                            self.pairings[device.id] == host,
                            device.screen.size == size
                        else {
                            throw DeviceError("device pairing changed during automatic pointer calibration")
                        }
                        guard self.inputs[host]?.input === input, input.isRetired,
                            self.calibrationCommitReservations[host]?.input === input
                        else {
                            throw DeviceError("pointer input changed during automatic pointer calibration")
                        }
                        guard identityConfirmed(), self.profileIdentity(for: device.screen) == profileScreenID else {
                            throw DeviceError("physical USB identity changed before saving pointer calibration")
                        }
                        guard USBInputController.shared.pointerSystem(for: device.screen, udid: profileScreenID) == cached.profile.inspection,
                            try RelativePointerCalibration.storageSnapshot(host: host, screenID: profileScreenID) == originalFiles
                        else { throw DeviceError("pointer system or profile changed before commit") }
                        if let profile {
                            guard profile.screenID == profileScreenID else { throw DeviceInput.InputError.calibrationMismatch }
                            if resolution?.reused == true {
                                try PointerModeCache.save(.relative, udid: profileScreenID, system: cached.system)
                                reused = true
                            } else {
                                try profile.saveVerified(ifUnchanged: originalFiles, system: cached.system)
                                saved = true
                            }
                            self.calibrationJobs.clearRejection(screenID: device.id)
                            self.calibrationJobs.recordRelative(binding)
                        } else {
                            try PointerModeCache.save(.absolute, udid: profileScreenID, system: cached.system)
                            self.calibrationJobs.recordAbsolute(binding)
                        }
                        self.calibrationJobs.completeCurveVerification(for: profileScreenID)
                        self.inputs[host] = nil
                        self.calibrationCommitReservations[host] = nil
                    }
                }
                log("pointer calibration verified for \(device.screen.name); mode=\(result), saved=\(saved)")
            } catch {
                if mode != .recalibrate, self.lock.withLock({ self.calibrationJobs.hasRejectedCalibration(identity) }) {
                    input.rejectCalibration()
                }
                failure = error
                log("automatic pointer calibration stopped for \(device.screen.name): \(error)")
            }
        }
        return .started
    }

    private func scheduleAutomaticCalibrations() {
        let devices = all()
        let sessions = currentHostSessions()
        let contexts = Dictionary(uniqueKeysWithValues: devices.map { device in
            (device.id, calibrationFailureContext(
                for: device.screen, host: device.host, session: device.host.flatMap { sessions[$0] },
                route: USBInputController.shared.generation(device.id)))
        })
        lock.withLock { calibrationStartFailures.retain(contexts) }
        for device in devices where device.host != nil { automaticallyCalibrate(device) }
    }

    /// Rebuild only this phone's input after calibration changes. Old window
    /// references retire and re-resolve on their next refresh; Bluetooth and
    /// every other phone's input remain intact.
    func reloadCalibration(for device: Device) throws {
        guard let host = device.host else { throw DeviceError("device has no matched Bluetooth connection") }
        guard !isAutomaticallyCalibrating(screenID: device.id) else { throw DeviceInput.InputError.pointerBusy }
        try inputLock.withLock {
            if let cached = inputs[host] { try cached.input.retireForCalibrationReload() }
            lock.withLock {
                calibrationJobs.invalidate(screenID: device.id)
                calibrationStartFailures.clear(screenID: device.id)
            }
            inputs[host] = nil
        }
    }

    /// Matches unmatched hosts to unmatched screens and waits for the result.
    /// `force` rematches every screen present; a screen nothing is found for keeps its match.
    /// Every new match is probed, including single-phone connections. `probe`
    /// remains accepted for compatibility with existing clients.
    /// `allowProbing` is false for passive UI refreshes. Topology changes and
    /// explicit matching may move pointers, with at most one delayed retry.
    @discardableResult
    func match(force: Bool = false, probe: Bool = false, allowProbing: Bool = true) -> [String: UUID] {
        if allowProbing {
            reconnectBluetooth()
            ScreenCaptureManager.shared.retryIdentityVerification(includeKnownSingleDeviceProfile: true)
        }
        return matchQueue.sync {
            runMatch(force: force, allowProbing: allowProbing, restartProbing: allowProbing)
        }
    }

    /// Recompute targets after the selection changes, not only on capture updates.
    func bluetoothRouteDidChange(_ id: String, retry: Bool) {
        matchQueue.async { [weak self] in
            guard let self else { return }
            self.reconnectSavedBluetoothHosts(for: ScreenCaptureManager.shared.all, retryDevice: retry ? id : nil)
            // A route leaving BLE changes the set of captures a previous
            // unowned probe was allowed to observe. Unchanged topology is a no-op.
            self.scheduleMatch()
        }
    }

    private func reconnectSavedBluetoothHosts(
        for screens: [ScreenCaptureSession], manualRetry: Bool = false, retryDevice: String? = nil,
        prewakeTopology: USBValeriaConfigurator.IOSUSBTopologyObservation? = nil
    ) {
        dispatchPrecondition(condition: .onQueue(matchQueue))
        let pairings = lock.withLock { self.pairings }
        let topology = prewakeTopology ?? ScreenCaptureManager.shared.observedUSBTopology
        let entries: [String: UInt64]
        if case .observed(let attached) = topology {
            entries = CaptureScreenMapping.usbEntries(sourceIDs: Set(pairings.keys), devices: attached.devices)
        } else {
            entries = [:]
        }
        // Quiet resume has no capture objects yet, so only exact USB registry
        // matches can wake a bonded host. Never sweep the historical pairings.
        let screenIDs = Set(screens.map(\.id))
        let presentIDs = screenIDs.union(entries.keys)
        let targets = HIDPeripheral.hostsToReconnect(pairings: pairings, presentScreenIDs: presentIDs) { id in
            USBInputController.shared.permitsBluetoothReconnect(id, requiresKnownBackend: !screenIDs.contains(id))
        }
        let attachments = entries.reduce(into: [UUID: UInt64]()) { result, entry in
            if let host = pairings[entry.key] { result[host] = entry.value }
        }
        var resetHosts = manualRetry ? targets : []
        if let retryDevice, let host = pairings[retryDevice], targets.contains(host) { resetHosts.insert(host) }
        HIDPeripheral.shared.reconnectKnownHosts(targets, resetHosts: resetHosts, attachments: attachments)
    }

    /// USB-selected captures cannot be targets of background BLE motion probes.
    private var bluetoothAssociationScreens: [ScreenCaptureSession] {
        ScreenCaptureManager.shared.associationScreens.filter { USBInputController.shared.permitsBLE($0.id, generation: nil) }
    }
    // MARK: Matching

    private func scheduleMatch(usableScreenID: String? = nil) {
        let alreadyPending = lock.withLock {
            if let usableScreenID { usableScreenRetries.insert(usableScreenID) }
            defer { matchPending = true }
            return matchPending
        }
        guard !alreadyPending else { return }
        matchQueue.asyncAfter(deadline: .now() + 1.5) {
            let usableScreenIDs = self.lock.withLock {
                self.matchPending = false
                defer { self.usableScreenRetries.removeAll() }
                return self.usableScreenRetries
            }
            let sessions = Dictionary(
                uniqueKeysWithValues: HIDPeripheral.shared.hostDetails.compactMap { detail in
                    detail.session.map { (detail.host, $0) }
                })
            if self.identityRetrySchedule.update(sessions) {
                ScreenCaptureManager.shared.retryIdentityVerification()
            }
            let retryUnmatched = self.all().contains { usableScreenIDs.contains($0.id) && $0.host == nil }
            if retryUnmatched { log("usable unlocked frame restored; retrying unmatched Bluetooth association") }
            self.runMatch(
                force: false, requireChangedTopology: !retryUnmatched)
        }
    }

    @discardableResult
    private func runMatch(
        force: Bool, allowProbing: Bool = true,
        restartProbing: Bool = false, requireChangedTopology: Bool = false
    ) -> [String: UUID] {
        guard ScreenCaptureManager.shared.permitsPointerAssociation else { return [:] }
        let screens = bluetoothAssociationScreens
        let hosts = HIDPeripheral.shared.connectedHosts
        let reconnectingHosts = restartProbing ? Set<UUID>() : HIDPeripheral.shared.reconnectingHosts
        let pendingVersions = Set(screens.compactMap { screen -> String? in
            let system = USBInputController.shared.pointerSystem(for: screen, udid: profileIdentity(for: screen))
            return system.pending ? screen.id : nil
        })
        if allowProbing {
            guard pendingVersions.isEmpty || pendingVersions.count < screens.count else { return [:] }
            let pointerReports = Dictionary(
                uniqueKeysWithValues: hosts.map { host in
                    let session = HIDPeripheral.shared.connectionSession(for: host)
                    return (host, HIDPeripheral.shared.subscribedPointerReports(for: host, session: session))
                })
            if !restartProbing {
                let hasCapturedFrame = screens.contains { $0.frame() != nil }
                let hasReadyPointerHost = pointerReports.values.contains { !$0.isEmpty }
                guard
                    DevicePairingProbeSchedule.isReadyForAutomaticProbe(
                        hasCapturedFrame: hasCapturedFrame, hasReadyPointerHost: hasReadyPointerHost)
                else { return [:] }
            }
            let topology = DevicePairingProbeSchedule.Topology(
                screens: Dictionary(uniqueKeysWithValues: screens.map { ($0.id, ObjectIdentifier($0)) }),
                sessions: Dictionary(
                    uniqueKeysWithValues: hosts.compactMap { host in
                        HIDPeripheral.shared.connectionSession(for: host).map { (host, $0) }
                    }),
                pointerReports: pointerReports,
                reconnectingHosts: reconnectingHosts, pendingVersions: pendingVersions)
            let changed = probeSchedule.update(topology, restart: restartProbing)
            guard !requireChangedTopology || changed else { return [:] }
            beginProbeRound()
        }
        defer {
            if allowProbing {
                if probingMayContinue() { scheduleAutomaticCalibrations() }
                probeActivities = nil
            }
        }
        if allowProbing, !force {
            verifySavedAssociations(screens: screens.filter { !pendingVersions.contains($0.id) }, hosts: hosts)
        }
        // Saved peers can match independently. Discovery of unowned hosts
        // needs the complete candidate set; inspection completion reschedules it.
        if allowProbing, !pendingVersions.isEmpty { return [:] }
        guard !allowProbing || probingMayContinue() else { return [:] }
        let savedPairings = lock.withLock { self.pairings }
        var pairings = savedPairings
        if force { for screen in screens { pairings[screen.id] = nil } }
        var recoveryBlocked = false

        if !force, allowProbing {
            switch recoverReplacedUSBDevice(screens: screens, hosts: hosts, pairings: pairings) {
            case .recovered(let recovered):
                guard
                    store(
                        recovered, expectingPairings: pairings
                    )
                else { return [:] }
                for (id, host) in recovered {
                    log(
                        "recovered USB replacement \(screens.first { $0.id == id }?.name ?? id) with bluetooth host \(host)"
                    )
                }
                scheduleProbingRetryIfNeeded()
                return recovered
            case .blocked:
                // Do not let generic matching bypass recovery's evidence checks.
                // A probing round can fail innocently — a locked phone shows no
                // pointer, fresh captures may not have frames — so request the
                // single delayed retry instead of probing again immediately. A completely new
                // USB screen is different: stale records for disconnected
                // screens must not strand it behind an unrelated BLE host whose
                // probe is unavailable. Generic matching still requires a
                // movement proof before it stores a new binding.
                recoveryBlocked = true
                scheduleProbingRetryIfNeeded()
            case .notApplicable:
                break
            }

            if let reclaimed = reclaimVerifiedScreenOwner(screens: screens, hosts: hosts, pairings: pairings),
                store(reclaimed, expectingPairings: pairings)
            {
                for (id, host) in reclaimed {
                    log(
                        "reclaimed \(screens.first { $0.id == id }?.name ?? id) for its verified bluetooth host \(host)"
                    )
                }
                scheduleProbingRetryIfNeeded()
                return reclaimed
            }
        }

        let matchedHosts = Set(screens.compactMap { pairings[$0.id] }.filter(hosts.contains))
        let freeScreenIDs = Set(
            DevicePairingRecovery.matchingScreenIDs(
                screenIDs: screens.map(\.id), pairings: pairings, connectedHosts: hosts,
                reconnectingHosts: reconnectingHosts, recoveryBlocked: recoveryBlocked))
        var freeScreens = screens.filter { freeScreenIDs.contains($0.id) }
        let freeHosts = DevicePairingRecovery.orderedDiscoveryHosts(
            connectedHosts: hosts, matchedHosts: matchedHosts, pairings: pairings)
        guard !freeScreens.isEmpty, !freeHosts.isEmpty else { return [:] }

        var found: [String: UUID] = [:]
        // New bindings always need a movement proof. A single connected host
        // can belong to a different, USB-disconnected phone, and the probe also
        // discovers phones that need relative calibration.
        if allowProbing {
            for host in freeHosts where !freeScreens.isEmpty {
                guard probingMayContinue() else { break }
                guard let screen = probe(host, among: freeScreens, force: force) else { continue }
                found[screen.id] = host
                freeScreens.removeAll { $0.id == screen.id }
            }
            // Probing rounds that leave screens unpaired may have run against a
            // locked phone or not-yet-ready captures; request the bounded retry.
            scheduleProbingRetryIfNeeded()
        }
        guard Set(HIDPeripheral.shared.connectedHosts) == Set(hosts),
            store(found, expectingPairings: savedPairings)
        else { return [:] }
        for (id, host) in found {
            log("matched \(screens.first { $0.id == id }?.name ?? id) to bluetooth host \(host)")
        }
        return found
    }

    private func verifySavedAssociations(screens: [ScreenCaptureSession], hosts: [UUID]) {
        let sessions = Dictionary(
            uniqueKeysWithValues: hosts.compactMap { host in
                HIDPeripheral.shared.connectionSession(for: host).map { (host, $0) }
            })
        let saved = lock.withLock {
            promoteVerifiedAssociationsLocked(screens: screens, sessions: sessions)
            return pairings
        }
        var found: [String: UUID] = [:]
        for screen in screens {
            guard probingMayContinue() else { break }
            guard let host = saved[screen.id], let session = sessions[host] else { continue }
            let key = Association(screen: screen.associationIdentity, host: host, session: session)
            guard !lock.withLock({ verifiedAssociations.contains(key) && pointerOrientations[key] != nil }) else {
                continue
            }
            guard let actual = probe(host, among: screens), found[actual.id] == nil else { continue }
            found[actual.id] = host
        }
        guard sessions.allSatisfy({ HIDPeripheral.shared.connectionSession(for: $0.key) == $0.value }) else { return }
        if store(found, expectingPairings: saved) {
            for (id, host) in found { log("verified current capture association \(id) with \(host)") }
        }
        if all().contains(where: { $0.host == nil }) { scheduleProbingRetryIfNeeded() }
    }

    /// Wait progressively longer for slow subscriptions, first frames or unlock.
    /// The finite retry schedule never polls continuously with pointer motion.
    private func scheduleProbingRetryIfNeeded() {
        guard probingMayContinue() else { return }
        let screens = bluetoothAssociationScreens
        let hosts = HIDPeripheral.shared.connectedHosts
        let pairings = lock.withLock { self.pairings }
        let matchedHosts = Set(all().compactMap(\.host))
        let freeScreens = screens.filter { pairings[$0.id].map { !matchedHosts.contains($0) } ?? true }
        guard !freeScreens.isEmpty else { return }
        guard hosts.contains(where: { !matchedHosts.contains($0) }) else { return }

        guard let token = probeSchedule.scheduleRetry(), let delay = probeSchedule.pendingRetryDelay else { return }
        let activity = probeActivities?.map { $0.value } ?? []
        matchQueue.asyncAfter(deadline: .now() + delay) {
            guard self.probeSchedule.beginRetry(token) else { return }
            guard activity.allSatisfy({ $0.input.inputActivitySequence == $0.sequence }) else {
                self.probeSchedule.cancel()
                return
            }
            self.runMatch(force: false, allowProbing: true, restartProbing: false)
        }
    }

    private func observeProbeActivity(_ input: DeviceInput) -> UInt64? {
        guard probingMayContinue() else { return nil }
        let key = ObjectIdentifier(input)
        if probeActivities?[key] == nil {
            probeActivities?[key] = (input, input.inputActivitySequence)
        }
        return input.inputActivitySequence
    }

    private func beginProbeRound() {
        probingCancelled = false
        probeEvidence = [:]
        // Enroll only inputs this round actually probes.
        probeActivities = [:]
    }

    /// A cancelled per-host probe must not immediately restart as a relative
    /// fallback or move another host in the same matching round.
    private func probingMayContinue() -> Bool {
        guard !probingCancelled, ScreenCaptureManager.shared.permitsPointerAssociation else { return false }
        guard probeActivities?.values.allSatisfy({ $0.input.inputActivitySequence == $0.sequence }) ?? true else {
            probingCancelled = true
            probeSchedule.cancel()
            log("pointer discovery stopped because the probed input changed")
            return false
        }
        return true
    }

    /// USB reconnects can expose a new capture identity while CoreBluetooth
    /// keeps the old host online. A verified calibration profile is the only
    /// persisted evidence we use to identify that stale pairing. Probe both
    /// hosts before replacing it; uncertain or failed probes leave the saved
    /// pairing untouched for an explicit `/match` retry.
    private func recoverReplacedUSBDevice(
        screens: [ScreenCaptureSession], hosts: [UUID], pairings: [String: UUID]
    ) -> ReplacementRecovery {
        // Keep recovery intentionally narrow until multi-screen evidence can be
        // scored as a complete one-to-one matrix.
        guard screens.count == 1, let screen = screens.first else { return .notApplicable }
        let screenIDs = Set(screens.map(\.id))
        let matchedHosts = Set(screens.compactMap { pairings[$0.id] }.filter(hosts.contains))
        let freeHosts = hosts.filter { !matchedHosts.contains($0) }
        let historical = lock.withLock { pairingCalibrationIdentities }
        let currentIdentity = profileIdentity(for: screen)
        func ownership(for id: String, host: UUID) -> DevicePairingRecovery.CalibrationOwnership {
            let independentIdentity = id == screen.id ? currentIdentity
                : (historical[id].flatMap { $0.host == host ? $0.udid : nil }
                    ?? USBPhysicalIdentity.shared.knownUDID(for: id))
            return .init(independentIdentity: independentIdentity,
                profileIdentity: RelativePointerCalibration.boundScreenID(host: host))
        }
        let mismatchedIDs: Set<String>
        if let host = pairings[screen.id], hosts.contains(host),
            ownership(for: screen.id, host: host) == .differs
        {
            mismatchedIDs = [screen.id]
        } else {
            mismatchedIDs = []
        }
        let verifiedAbsentIDs = Set(
            pairings.compactMap { id, host -> String? in
                guard !screenIDs.contains(id), hosts.contains(host),
                    ownership(for: id, host: host) == .matches
                else { return nil }
                return id
            })

        // Older versions could save a replacement USB identity against the
        // still-connected old host before it had any calibration identity.
        // In that case, first test only truly unmapped hosts. Probe the current
        // mapping only after exactly one candidate clearly affects this screen.
        let isCurrentSessionVerified: Bool = {
            guard let mappedHost = pairings[screen.id],
                let session = HIDPeripheral.shared.connectionSession(for: mappedHost)
            else { return false }
            return lock.withLock {
                verifiedAssociations.contains(
                    Association(screen: screen.associationIdentity, host: mappedHost, session: session))
            }
        }()
        if mismatchedIDs.isEmpty,
            let mappedHost = pairings[screen.id], hosts.contains(mappedHost),
            DevicePairingRecovery.shouldVerifyUnidentifiedCurrentMapping(
                isCurrentSessionVerified: isCurrentSessionVerified,
                boundScreenID: RelativePointerCalibration.boundScreenID(host: mappedHost)),
            let candidate = DevicePairingRecovery.currentMappingCandidate(
                screenIDs: screens.map(\.id), pairings: pairings,
                connectedHosts: hosts, unmatchedHosts: freeHosts)
        {
            return verifyUnidentifiedCurrentMapping(
                candidate, screen: screen, screens: screens, hosts: hosts, pairings: pairings)
        }

        guard
            DevicePairingRecovery.shouldAttemptRecovery(
                screenID: screen.id, pairings: pairings,
                mismatchedCalibrationScreenIDs: mismatchedIDs,
                verifiedAbsentScreenPairingIDs: verifiedAbsentIDs)
        else { return .notApplicable }
        guard
            let candidate = DevicePairingRecovery.candidate(
                screenIDs: screens.map(\.id), pairings: pairings, connectedHosts: hosts,
                unmatchedHosts: freeHosts, mismatchedCalibrationScreenIDs: mismatchedIDs,
                verifiedAbsentScreenPairingIDs: verifiedAbsentIDs),
            candidate.screenID == screen.id
        else { return .blocked }

        guard
            RelativePointerCalibration.load(host: candidate.mappedHost, screenSize: nil) != nil,
            ownership(for: candidate.mappedScreenID, host: candidate.mappedHost)
                == (candidate.mappedScreenID == screen.id ? .differs : .matches)
        else { return .blocked }

        // probeAndReplace probes candidates first, so the mapped phone's
        // pointer only moves once a replacement is actually plausible.
        guard
            case .recovered(let replacement) = probeAndReplace(
                candidate, screen: screen, screens: screens, hosts: hosts, pairings: pairings)
        else { return .blocked }
        return .recovered(replacement)
    }

    /// Verifies an unidentified saved mapping with a candidate-first probe.
    /// This avoids moving the mapped phone's pointer when an unrelated BLE host
    /// appears, while still repairing stale USB-to-host pairs created by older
    /// releases once the current screen has a unique replacement candidate.
    private func verifyUnidentifiedCurrentMapping(
        _ candidate: DevicePairingRecovery.Candidate, screen: ScreenCaptureSession,
        screens: [ScreenCaptureSession], hosts: [UUID], pairings: [String: UUID]
    ) -> ReplacementRecovery {
        probeAndReplace(candidate, screen: screen, screens: screens, hosts: hosts, pairings: pairings)
    }

    /// Repairs a stored pairing that a device swap crossed onto the wrong
    /// host. The claimant — a connected host whose saved calibration was
    /// measured on the paired screen — is probed before the paired host, so
    /// an unverifiable claim never moves the currently paired phone.
    private func reclaimVerifiedScreenOwner(
        screens: [ScreenCaptureSession], hosts: [UUID], pairings: [String: UUID]
    ) -> [String: UUID]? {
        let identities = Dictionary(uniqueKeysWithValues: screens.compactMap { screen in
            profileIdentity(for: screen).map { (screen.id, $0) }
        })
        guard
            let candidate = DevicePairingRecovery.verifiedOwnerClaim(
                screenIDs: screens.map(\.id), pairings: pairings, connectedHosts: hosts,
                isVerifiedOwner: { host, id in
                    guard let identity = identities[id] else { return false }
                    return RelativePointerCalibration.isBoundToScreen(host: host, screenID: identity)
                }),
            let screen = screens.first(where: { $0.id == candidate.screenID })
        else { return nil }
        guard
            case .recovered(let replacement) = probeAndReplace(
                candidate, screen: screen, screens: screens, hosts: hosts, pairings: pairings)
        else { return nil }
        return replacement
    }

    /// Shared replacement proof: every candidate host is probed before the
    /// currently mapped one, a second hit aborts without touching the mapped
    /// phone, and the pairing is replaced only on a complete, unambiguous
    /// result set over an unchanged snapshot.
    private func probeAndReplace(
        _ candidate: DevicePairingRecovery.Candidate, screen: ScreenCaptureSession,
        screens: [ScreenCaptureSession], hosts: [UUID], pairings: [String: UUID]
    ) -> ReplacementRecovery {
        let probeHosts = [candidate.mappedHost] + candidate.unmatchedHosts
        let sessions = Dictionary(
            uniqueKeysWithValues: probeHosts.compactMap { host in
                HIDPeripheral.shared.connectionSession(for: host).map { (host, $0) }
            })
        guard sessions.count == probeHosts.count,
            recoverySnapshotIsCurrent(screens: screens, hosts: hosts, pairings: pairings, sessions: sessions)
        else { return .blocked }

        var probeResults: [UUID: DevicePairingRecovery.ProbeResult] = [:]
        for host in candidate.unmatchedHosts {
            guard recoverySnapshotIsCurrent(screens: screens, hosts: hosts, pairings: pairings, sessions: sessions),
                let expectedSession = sessions[host]
            else { return .blocked }

            let profileScreenID = profileIdentity(for: screen)
            let calibration = profileScreenID.map {
                RelativePointerCalibration.pairingProbeCalibration(host: host, screenID: $0)
            } ?? .unavailable
            let result = probeOutcome(
                host, on: screen, calibration: calibration, expectedSession: expectedSession,
                input: cachedInput(for: host, session: expectedSession))
            guard result != .unavailable else { return .blocked }
            probeResults[host] = result

            // A second hit already makes the candidate set ambiguous. Stop
            // here instead of moving more unrelated phones' pointers.
            if probeResults.values.filter({ $0 == .hit }).count > 1 { return .blocked }
        }
        guard DevicePairingRecovery.uniqueCandidateHit(for: candidate, probeResults: probeResults) != nil,
            recoverySnapshotIsCurrent(screens: screens, hosts: hosts, pairings: pairings, sessions: sessions),
            let mappedSession = sessions[candidate.mappedHost]
        else { return .blocked }

        let mappedCalibration: PairingProbeCalibration
        if let calibration = RelativePointerCalibration.load(host: candidate.mappedHost, screenSize: nil) {
            mappedCalibration = .calibrated(calibration)
        } else if RelativePointerCalibration.requiresCalibration(host: candidate.mappedHost, screenID: nil) {
            // A malformed calibration opts this host into calibrated reports;
            // an absolute probe could falsely classify it as a miss.
            mappedCalibration = .unavailable
        } else {
            mappedCalibration = .absolute
        }
        let mappedResult = probeOutcome(
            candidate.mappedHost, on: screen, calibration: mappedCalibration, expectedSession: mappedSession,
            input: cachedInput(for: candidate.mappedHost, session: mappedSession))
        probeResults[candidate.mappedHost] = mappedResult

        guard recoverySnapshotIsCurrent(screens: screens, hosts: hosts, pairings: pairings, sessions: sessions) else {
            return .blocked
        }
        guard let replacement = DevicePairingRecovery.replacement(for: candidate, probeResults: probeResults) else {
            return .blocked
        }
        return .recovered(replacement)
    }

    private func recoverySnapshotIsCurrent(
        screens: [ScreenCaptureSession], hosts: [UUID], pairings: [String: UUID], sessions: [UUID: UUID]
    ) -> Bool {
        let current = bluetoothAssociationScreens
        return ScreenCaptureManager.shared.permitsPointerAssociation && probingMayContinue()
            && current.count == screens.count && zip(current, screens).allSatisfy { $0 === $1 }
            && Set(HIDPeripheral.shared.connectedHosts) == Set(hosts)
            && lock.withLock({ self.pairings == pairings })
            && sessions.allSatisfy({ HIDPeripheral.shared.connectionSession(for: $0.key) == $0.value })
    }

    private func probeOutcome(
        _ host: UUID, on screen: ScreenCaptureSession,
        calibration: PairingProbeCalibration, expectedSession: UUID,
        input sharedInput: DeviceInput? = nil
    ) -> DevicePairingRecovery.ProbeResult {
        let routeGeneration = USBInputController.shared.generation(screen.id)
        let selectedCalibration: RelativePointerCalibration?
        let required: Bool
        switch calibration {
        case .calibrated(let profile):
            selectedCalibration = profile
            required = true
        case .absolute:
            selectedCalibration = nil
            required = false
        case .unavailable:
            selectedCalibration = nil
            required = true
        }
        let input =
            sharedInput
            ?? DeviceInput(
                host: host, session: expectedSession, calibration: selectedCalibration, calibrationRequired: required,
                inputIsAllowed: { [weak screen] in
                    guard let screen else { return false }
                    return USBInputController.shared.permitsBLE(screen.id, generation: routeGeneration)
                        && ScreenCaptureManager.shared.permitsPointerAssociation(for: screen)
                })
        guard input.host == host, input.session == expectedSession else { return .unavailable }
        let decision = probeDecision(for: screen, curve: selectedCalibration)
        let evidence = motionEvidence(input, decision: decision)
        let result = evidence.results[ObjectIdentifier(screen)] ?? .unavailable
        guard result == .hit else { return result }
        return finishProbe(input, on: screen, evidence: evidence) ? .hit : .unavailable
    }

    private func probeDecision(for screen: ScreenCaptureSession?, curve: RelativePointerCalibration?)
        -> PointerModeCache.Decision
    {
        guard let screen, let udid = profileIdentity(for: screen) else { return .discover }
        let system = USBInputController.shared.pointerSystem(for: screen, udid: udid).version
        let usable = curve?.screenID == udid && screen.size.map { curve?.matches($0) == true } == true
        return PointerModeCache.decision(record: PointerModeCache.load(udid: udid), system: system, usableCurve: usable)
    }

    /// Scores only rank captures. A unique complete absolute trajectory or a
    /// relative rectangle must identify the screen before its binding is usable.
    private func probe(
        _ host: UUID, among screens: [ScreenCaptureSession], intent: BluetoothMatchRetry.Intent = .retry, force: Bool = false,
        isCurrent: () -> Bool = { true }
    ) -> ScreenCaptureSession? {
        let knownID = lock.withLock { pairings.first { $0.value == host }?.key }
        let input: DeviceInput
        let knownScreen = bluetoothAssociationScreens.first(where: { $0.id == knownID })
        if let screen = knownScreen {
            input = self.input(for: host, screen: screen)
        } else {
            let captureSnapshot = bluetoothAssociationScreens
            let routes = captureSnapshot.map { ($0.id, USBInputController.shared.generation($0.id)) }
            let profileScreenID = screens.count == 1
                ? profileIdentity(for: screens[0]) : nil
            let probeCalibration = screens.count == 1 && profileScreenID == nil
                ? (calibration: nil, required: true)
                : RelativePointerCalibration.probeInputCalibration(host: host, screenID: profileScreenID)
            input = DeviceInput(
                host: host, session: HIDPeripheral.shared.connectionSession(for: host),
                calibration: probeCalibration.calibration,
                calibrationRequired: probeCalibration.required,
                inputIsAllowed: {
                    let manager = ScreenCaptureManager.shared
                    return manager.permitsPointerAssociation
                        && routes.allSatisfy { USBInputController.shared.permitsBLE($0.0, generation: $0.1) }
                        && self.bluetoothAssociationScreens.count == captureSnapshot.count
                        && captureSnapshot.allSatisfy { manager.permitsPointerAssociation(for: $0) }
                })
        }
        let candidate = knownScreen ?? (screens.count == 1 ? screens[0] : nil)
        let decision = intent.probeDecision(cached: probeDecision(for: candidate, curve: input.calibration))
        let evidence = motionEvidence(input, decision: decision, force: force, isCurrent: isCurrent)
        let hits = screens.filter { evidence.results[ObjectIdentifier($0)] == .hit }
        guard isCurrent(), hits.count == 1, let screen = hits.first,
            finishProbe(input, on: screen, evidence: evidence)
        else { return nil }
        return screen
    }

    /// All present screens are captured together. A unique absolute trajectory
    /// completes discovery directly; relative-only phones first try a local
    /// rectangle, then the edge-prepared path if that observation fails.
    private func motionEvidence(
        _ input: DeviceInput, decision: PointerModeCache.Decision, force: Bool = false, isCurrent: () -> Bool = { true }
    ) -> ProbeEvidence {
        let empty = ProbeEvidence(session: input.session)
        func finished(_ evidence: ProbeEvidence) -> ProbeEvidence {
            probeEvidence[input.host] = evidence
            return evidence
        }
        func failed(_ reason: String) -> ProbeEvidence {
            var evidence = ProbeEvidence(session: input.session)
            evidence.failure = reason
            return finished(evidence)
        }
        guard isCurrent() else { return failed("probe_cancelled") }
        guard let sequence = observeProbeActivity(input) else { return failed("probe_cancelled") }
        guard let session = input.session,
            HIDPeripheral.shared.connectionSession(for: input.host) == session
        else { return failed("session_changed") }
        if let cached = probeEvidence[input.host] {
            return cached.session == session ? cached : failed("session_changed")
        }
        guard input.isCurrentSession else { return failed("session_changed") }
        var evidence = empty
        // Even a failed or cancelled probe consumes this round's attempt.
        _ = finished(evidence)
        let screens = bluetoothAssociationScreens
        guard !screens.isEmpty else { evidence.failure = "probe_unavailable"; return finished(evidence) }
        let host = input.host
        let expectedCaptureRuns = Dictionary(uniqueKeysWithValues: screens.map {
            (ObjectIdentifier($0), $0.captureRun)
        })
        func interruptionFailure() -> String? {
            guard input.isCurrentSession, HIDPeripheral.shared.connectionSession(for: host) == session else {
                return "session_changed"
            }
            guard isCurrent(), probingMayContinue(), input.inputActivitySequence == sequence,
                screens.allSatisfy({ screen in ScreenCaptureManager.shared.all.contains { $0 === screen } })
            else { return "probe_cancelled" }
            return nil
        }
        func isReady(_ report: ReportID) -> Bool {
            isCurrent() && ScreenCaptureManager.shared.permitsPointerAssociation && self.probingMayContinue()
                && input.inputActivitySequence == sequence && input.isCurrentSession
                && HIDPeripheral.shared.isReady(report: report, host: host, session: session)
        }
        let subscribedReports = HIDPeripheral.shared.subscribedPointerReports(for: host, session: session)
        guard !subscribedReports.isEmpty else {
            return failed(interruptionFailure() ?? "waiting_for_pointer_subscription")
        }
        let probes = decision.probes(reports: subscribedReports, force: force)
        evidence.probedAbsolute = probes.absolute
        log("pointer discovery for \(host): \(decision.rawValue)")
        if probes.absolute {
            var freshFrameUnavailable = false
            func runAbsoluteTriangle(_ targets: [PointerScreenMatcher.ProbeTarget]) throws -> Bool {
                guard targets.count == 3 else { return false }
                var lastSequences = Dictionary(uniqueKeysWithValues: screens.map {
                    (ObjectIdentifier($0), $0.observationFrame()?.sequence ?? 0)
                })
                let captures = try input.pairingProbe(
                    calibration: nil,
                    firstPoint: CGPoint(x: targets[0].x, y: targets[0].y),
                    secondPoint: CGPoint(x: targets[1].x, y: targets[1].y),
                    returnToStart: true,
                    thirdPoint: CGPoint(x: targets[2].x, y: targets[2].y),
                    isReady: { isReady(.absolutePointer) },
                    capture: { nil },
                    captureAfter: { boundary in
                        guard let frames = Self.freshProbeThumbnails(
                            screens, lastSequences: &lastSequences,
                            expectedCaptureRuns: expectedCaptureRuns, afterReceivedAt: boundary,
                            width: PointerScreenMatcher.width, height: PointerScreenMatcher.height)
                        else {
                            freshFrameUnavailable = true
                            evidence.failure = "waiting_for_fresh_capture_frame"
                            return nil
                        }
                        return frames.flatMap(\.pixels)
                    })
                let pixels = PointerScreenMatcher.width * PointerScreenMatcher.height
                var sawPartialReversibleActivity = false
                if let intermediate = captures.intermediate, let returned = captures.returned {
                    for (i, screen) in screens.enumerated() {
                        let range = (i * pixels)..<((i + 1) * pixels)
                        let frames = [captures.before, captures.after, intermediate, returned].map { Array($0[range]) }
                        let key = ObjectIdentifier(screen)
                        let candidateScore = PointerScreenMatcher.score(
                            before: frames[0],
                            after: frames[1],
                            first: targets[0],
                            second: targets[1])
                        evidence.scores[key] = max(evidence.scores[key] ?? .min, candidateScore)
                        if PointerScreenMatcher.matchesAbsoluteRoundTrip(frames, targets: targets) {
                            if evidence.absoluteScreens.insert(key).inserted {
                                log("absolute pointer targets verified on \(screen.name) for \(host)")
                            }
                        } else if PointerScreenMatcher.hasReversibleTargetActivity(frames, targets: targets) {
                            sawPartialReversibleActivity = true
                        }
                    }
                }
                return sawPartialReversibleActivity
            }

            do {
                let sawPartialActivity = try runAbsoluteTriangle(PointerScreenMatcher.gutterProbeTargets)
                let matchedUniquely =
                    DevicePairingRecovery.absoluteProbeResults(
                        verified: screens.map { evidence.absoluteScreens.contains(ObjectIdentifier($0)) }) != nil
                if !matchedUniquely, sawPartialActivity {
                    if let reason = interruptionFailure() {
                        evidence.failure = reason
                        return finished(evidence)
                    }
                    _ = try runAbsoluteTriangle(PointerScreenMatcher.fallbackProbeTargets)
                }
            } catch {
                if let inputError = error as? DeviceInput.InputError {
                    evidence.failure = inputError == .pairingProbeBackpressure
                        ? "bluetooth_backpressure" : (evidence.failure ?? "probe_unavailable")
                } else {
                    evidence.failure = evidence.failure ?? "probe_unavailable"
                }
                if freshFrameUnavailable { evidence.failure = "waiting_for_fresh_capture_frame" }
                if let reason = interruptionFailure() { evidence.failure = reason }
                log("absolute probe \(host) unavailable: \(error)")
                // Any failed absolute sequence invalidates this round. In
                // particular, never follow a drain/frame failure with another
                // trajectory that could be evaluated against stale pixels.
                return finished(evidence)
            }
        }
        if let reason = interruptionFailure() { evidence.failure = reason; return finished(evidence) }
        if let results = DevicePairingRecovery.absoluteProbeResults(
            verified: screens.map { evidence.absoluteScreens.contains(ObjectIdentifier($0)) })
        {
            for (screen, result) in zip(screens, results) {
                evidence.results[ObjectIdentifier(screen)] = result
                if result == .hit { evidence.orientations[ObjectIdentifier(screen)] = .identity }
            }
            evidence.failure = nil
            log("absolute trajectory matched \(host); relative discovery skipped")
            return finished(evidence)
        }
        guard probes.relative, HIDPeripheral.shared.isReady(report: .relativeMouse, host: host, session: session) else {
            let reason = probes.absolute ? "no_unique_trajectory" : "waiting_for_pointer_subscription"
            evidence.failure = interruptionFailure() ?? reason
            return finished(evidence)
        }
        // Only a unique absolute trajectory can select absolute mode. A
        // relative match cannot resolve ambiguous absolute landings.
        evidence.absoluteScreens.removeAll()
        let order = PointerScreenMatcher.candidateOrder(
            scores: screens.map { evidence.scores[ObjectIdentifier($0)] ?? 0 })
        let rankedScreens = order.map { screens[$0] }
        var freshFrameUnavailable = false
        do {
            for preparePosition in [false, true] {
                var originFrames: [PointerMotionObservation.Frame] = []
                let originScreen = rankedScreens.first { screen in
                    guard let calibration = input.calibration, let size = screen.size else { return false }
                    return profileIdentity(for: screen) == calibration.screenID
                        && calibration.matches(size)
                }
                let expectedRuns = Dictionary(uniqueKeysWithValues: rankedScreens.map {
                    (ObjectIdentifier($0), $0.captureRun)
                })
                var lastSequences = Dictionary(uniqueKeysWithValues: rankedScreens.map {
                    (ObjectIdentifier($0), $0.observationFrame()?.sequence ?? 0)
                })
                let captures = try input.relativePairingProbe(
                    preparePosition: preparePosition, isReady: { isReady(.relativeMouse) },
                    capture: { rankedScreens.map { _ in nil } },
                    captureAfter: { boundary in
                        guard let frames = Self.freshProbeThumbnails(
                            rankedScreens, lastSequences: &lastSequences,
                            expectedCaptureRuns: expectedRuns, afterReceivedAt: boundary,
                            width: RelativePointerScreenMatcher.width, height: RelativePointerScreenMatcher.height,
                            fullResolutionScreen: originScreen.map(ObjectIdentifier.init))
                        else {
                            freshFrameUnavailable = true
                            evidence.failure = "waiting_for_fresh_capture_frame"
                            return rankedScreens.map { _ in nil }
                        }
                        if let originScreen, let size = originScreen.size,
                            let index = rankedScreens.firstIndex(where: { $0 === originScreen }),
                            let fullPixels = frames[index].fullResolutionPixels
                        {
                            originFrames.append(.init(
                                width: Int(size.width), height: Int(size.height), pixels: fullPixels))
                        }
                        return frames.map { Optional($0.pixels) }
                    })
                if let reason = interruptionFailure() { evidence.failure = reason; return finished(evidence) }
                for (i, screen) in rankedScreens.enumerated() {
                    let frames = captures.map { $0[i] }
                    let orientation = RelativePointerScreenMatcher.orientation(frames)
                    let result =
                        orientation != nil
                        ? DevicePairingRecovery.ProbeResult.hit : DevicePairingRecovery.probeResult(for: frames)
                    evidence.orientations[ObjectIdentifier(screen)] = orientation
                    evidence.results[ObjectIdentifier(screen)] = result
                    log(
                        "relative probe \(host) on \(screen.name): \(result), prepared=\(preparePosition), orientation=\(orientation?.rawValue ?? "unknown")"
                    )
                }
                if evidence.results.values.filter({ $0 == .hit }).count == 1 {
                    if let originScreen, evidence.results[ObjectIdentifier(originScreen)] == .hit,
                        let orientation = evidence.orientations[ObjectIdentifier(originScreen)],
                        let origin = PointerMotionObservation.closedRectangleOrigin(
                            originFrames, orientation: orientation)
                    {
                        evidence.pointerOrigins[ObjectIdentifier(originScreen)] = (origin, sequence)
                    }
                    break
                }
            }
        } catch {
            if let inputError = error as? DeviceInput.InputError {
                evidence.failure = inputError == .pairingProbeBackpressure
                    ? "bluetooth_backpressure" : (evidence.failure ?? "probe_unavailable")
            } else {
                evidence.failure = evidence.failure ?? "probe_unavailable"
            }
            log("relative probe \(host) unavailable: \(error)")
            if freshFrameUnavailable { evidence.failure = "waiting_for_fresh_capture_frame" }
            if let reason = interruptionFailure() { evidence.failure = reason }
            return finished(evidence)
        }
        if evidence.results.values.filter({ $0 == .hit }).isEmpty, evidence.failure == nil {
            evidence.failure = "no_unique_trajectory"
        }
        return finished(evidence)
    }

    /// All capture queues publish concurrently. Retain each screen's first usable
    /// snapshot before spending time rendering any of them, in one bounded round.
    static func freshProbeThumbnails<Screen: CaptureProbeScreen>(
        _ screens: [Screen], lastSequences: inout [ObjectIdentifier: UInt64],
        expectedCaptureRuns: [ObjectIdentifier: UInt64], afterReceivedAt: TimeInterval,
        width: Int, height: Int, fullResolutionScreen: ObjectIdentifier? = nil,
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: (TimeInterval) -> Void = Thread.sleep(forTimeInterval:)
    ) -> [CaptureProbeObservation]? {
        let deadline = now() + CaptureFrameFreshness.probeWaitBudget
        var frames: [ObjectIdentifier: ScreenCaptureFrameStore.Snapshot] = [:]
        while frames.count < screens.count {
            for screen in screens {
                let key = ObjectIdentifier(screen)
                guard screen.captureRun == expectedCaptureRuns[key] else { return nil }
                if frames[key] != nil { continue }
                guard let frame = screen.observationFrame(), frame.receivedAt <= deadline,
                    CaptureFrameFreshness.isUsable(
                        sequence: frame.sequence, after: lastSequences[key] ?? 0,
                        receivedAt: frame.receivedAt, now: now(), afterReceivedAt: afterReceivedAt)
                else { continue }
                frames[key] = frame
            }
            if frames.count == screens.count { break }
            let remaining = deadline - now()
            guard remaining > 0 else { return nil }
            sleep(min(CaptureFrameFreshness.pollInterval, remaining))
        }

        var observations: [CaptureProbeObservation] = []
        observations.reserveCapacity(screens.count)
        for screen in screens {
            let key = ObjectIdentifier(screen)
            guard let frame = frames[key], let run = expectedCaptureRuns[key],
                let observation = ScreenCaptureSource.renderProbeObservation(frame, captureRun: run,
                    width: width, height: height, includeFullResolution: key == fullResolutionScreen)
            else { return nil }
            observations.append(observation)
        }
        // A peer can restart after we retain its frame, including during rendering.
        // Advance all cursors together only after the whole batch is still valid.
        guard screens.allSatisfy({ $0.captureRun == expectedCaptureRuns[ObjectIdentifier($0)] }) else { return nil }
        for (key, frame) in frames { lastSequences[key] = frame.sequence }
        return observations
    }

    /// Identity verification must preserve an existing curve. Only a phone
    /// without any valid profile and without a proven absolute return path
    /// needs first-use measurement after the binding has been established.
    private func finishProbe(
        _ input: DeviceInput, on screen: ScreenCaptureSession, evidence: ProbeEvidence
    ) -> Bool {
        let key = ObjectIdentifier(screen)
        guard let session = input.session else { return false }
        guard ScreenCaptureManager.shared.permitsPointerAssociation(for: screen), probingMayContinue(),
            HIDPeripheral.shared.connectionSession(for: input.host) == session,
            evidence.session == session,
            evidence.results[key] == .hit,
            evidence.results.values.filter({ $0 == .hit }).count == 1,
            ScreenCaptureManager.shared.all.contains(where: { $0 === screen })
        else { return false }
        // A previous caller may have retired this input solely to reload the
        // mode established by this very proof. Its cached identity remains
        // valid within the round, without retiring or writing the marker twice.
        if probeEvidence[input.host]?.preparedScreens.contains(key) == true { return true }
        guard input.isCurrentSession else { return false }
        let profileScreenID = profileIdentity(for: screen)
        let profile = profileScreenID.flatMap {
            RelativePointerCalibration.loadMatchingScreen(host: input.host, screenSize: nil, screenID: $0)
        }
        guard let size = screen.size else { return false }
        let hasProfile = profile != nil
        probeEvidence[input.host]?.reusableCurve = profile?.matches(size) == true && !input.hasRejectedCalibration
        probeEvidence[input.host]?.binding = .init(
            identity: .init(screenID: screen.id, host: input.host, session: session),
            capture: screen.associationIdentity,
            routeGeneration: USBInputController.shared.generation(screen.id), size: size)
        let absoluteVerified = evidence.absoluteScreens.contains(key)
        guard let orientation = evidence.orientations[key] else { return false }
        input.adoptRelativePointerOrientation(orientation)
        if let origin = evidence.pointerOrigins[key],
            let profileScreenID,
            input.adoptObservedPointerOrigin(origin.point, screenID: profileScreenID, activity: origin.activity)
        {
            log("observed pointer origin retained for \(screen.name); initial homing skipped")
        }
        let report: ReportID = absoluteVerified ? .absolutePointer : .relativeMouse
        guard HIDPeripheral.shared.isReady(report: report, host: input.host, session: session) else { return false }
        let needsCurve = DevicePairingRecovery.shouldRequireCalibration(
            hasProfile: hasProfile, absoluteVerified: absoluteVerified)
        do {
            if needsCurve {
                if let profileScreenID {
                    try RelativePointerCalibration.markRequired(screenID: profileScreenID)
                } else {
                    // The motion binding survives a later USB identity publication.
                    // Never persist a requirement under an opaque capture UUID.
                    log("relative probe verified \(screen.name), awaiting physical USB identity")
                }
            }
            // Retire old window references on either mode transition, but keep
            // an unchanged relative input and its just-observed pointer origin.
            let wasAbsolute = input.calibration == nil && !input.needsCalibration
            if wasAbsolute != absoluteVerified || (needsCurve && profileScreenID != nil) {
                let beforeRetirement = input.inputActivitySequence
                try input.retireForCalibrationReload(ifActivityUnchanged: beforeRetirement)
                guard input.inputActivitySequence == beforeRetirement &+ 1 else { return false }
                probeActivities?[ObjectIdentifier(input)] = (input, input.inputActivitySequence)
            }
            probeEvidence[input.host]?.preparedScreens.insert(key)
            return true
        } catch {
            log("pointer mode recovery unavailable: \(error)")
            return false
        }
    }

    // MARK: Saved matches

    /// One host drives one screen, so a new match replaces the host's old one.
    @discardableResult
    private func store(
        _ found: [String: UUID],
        expectingPairings expectedPairings: [String: UUID]? = nil, motionVerified: Bool = true,
        intent: BluetoothMatchRetry.Intent = .retry
    ) -> Bool {
        guard !found.isEmpty else { return true }
        let screens = bluetoothAssociationScreens
        let sessions = Dictionary(
            uniqueKeysWithValues: HIDPeripheral.shared.hostDetails.compactMap { detail in
                detail.session.map { (detail.host, $0) }
            })
        if motionVerified {
            guard ScreenCaptureManager.shared.permitsPointerAssociation, probingMayContinue(),
                found.allSatisfy({ id, host in
                    guard let screen = screens.first(where: { $0.id == id }),
                        let session = sessions[host], let evidence = probeEvidence[host]
                    else { return false }
                    guard evidence.session == session,
                        evidence.preparedScreens.contains(ObjectIdentifier(screen))
                    else { return false }
                    guard let proof = evidence.binding else { return false }
                    let absolute = evidence.absoluteScreens.contains(ObjectIdentifier(screen))
                    return proof.identity == .init(screenID: id, host: host, session: session)
                        && proof.capture == screen.associationIdentity && proof.size == screen.size
                        && USBInputController.shared.permitsBLE(id, generation: proof.routeGeneration)
                        && HIDPeripheral.shared.isReady(report: absolute ? .absolutePointer : .relativeMouse,
                            host: host, session: session)
                })
            else { return false }
        }
        let physicalIdentities = motionVerified ? Dictionary(uniqueKeysWithValues:
            screens.filter { found[$0.id] != nil }.compactMap { screen in
                profileIdentity(for: screen).map { (screen.id, $0) }
            }) : [:]
        return lock.withLock {
            // Recovery is based on a snapshot taken before probing. Check it
            // again while holding the same lock used to publish pairings so a
            // concurrent explicit /pair cannot be overwritten by stale data.
            guard expectedPairings == nil || pairings == expectedPairings else { return false }
            for (id, host) in found {
                Self.invalidateReplacedAssociations(
                    &verifiedAssociations, screenID: id, host: host,
                    screenIdentities: Dictionary(uniqueKeysWithValues: screens.map { ($0.id, $0.associationIdentity) }),
                    pairings: pairings)
                for (other, existing) in pairings where existing == host && other != id {
                    pairings[other] = nil
                    pairingCalibrationIdentities[other] = nil
                }
                if pairings[id] != host { pairingCalibrationIdentities[id] = nil }
                pairings[id] = host
                if motionVerified {
                    pairingCalibrationIdentities[id] = physicalIdentities[id].map { .init(host: host, udid: $0) }
                }
                if motionVerified, let screen = screens.first(where: { $0.id == id }), let session = sessions[host] {
                    let association = Association(screen: screen.associationIdentity, host: host, session: session)
                    verifiedAssociations.insert(association)
                    pointerOrientations[association] = probeEvidence[host]?.orientations[ObjectIdentifier(screen)]
                    if let evidence = probeEvidence[host], let proof = evidence.binding {
                        let absolute = evidence.absoluteScreens.contains(ObjectIdentifier(screen))
                        if absolute {
                            calibrationJobs.recordAbsolute(proof)
                            if let udid = physicalIdentities[id] { calibrationJobs.completeCurveVerification(for: udid) }
                        } else {
                            // Block the old curve as soon as this association is published,
                            // including the interval before the measurement job is admitted.
                            calibrationJobs.recordRelative(proof, probedAbsolute: evidence.probedAbsolute,
                                rediscoveredProfileID: intent == .rediscover ? physicalIdentities[id] : nil)
                        }
                        if let udid = physicalIdentities[id], !calibrationJobs.isRunning(screenID: id) {
                            let system = USBInputController.shared.pointerSystem(for: screen, udid: udid)
                            guard !system.pending else { continue }
                            do {
                                if absolute {
                                    try PointerModeCache.save(.absolute, udid: udid, system: system.version)
                                    try RelativePointerCalibration.clearRequirementAfterAbsoluteProof(screenID: udid)
                                } else if evidence.reusableCurve && intent != .rediscover {
                                    // A rectangle proves ownership, not gain. Never stamp a new
                                    // OS on an old curve until the landing checks have passed.
                                    try PointerModeCache.adoptRelative(udid: udid, system: system.version)
                                }
                            } catch { log("could not persist pointer mode for \(screen.name): \(error)") }
                        }
                    }
                }
            }
            pointerOrientations = pointerOrientations.filter { association, _ in
                verifiedAssociations.contains(association) && sessions[association.host] == association.session
                    && screens.contains { $0.associationIdentity == association.screen }
            }
            pairingStore.saveCalibrationIdentities(pairingCalibrationIdentities)
            pairingStore.save(pairings)
            return true
        }
    }

    private func load() {
        guard let saved = pairingStore.load() else { return }
        let identities = pairingStore.loadCalibrationIdentities(for: saved)
        lock.withLock {
            pairings = saved
            pairingCalibrationIdentities = identities
        }
    }

    private static func describe(_ devices: [Device]) -> String {
        let table = StringsAPI.current
        guard !devices.isEmpty else { return table.describeEmpty }
        return table.describePrefix + devices.map { "\($0.screen.name) (\($0.id))" }.joined(separator: ", ")
    }
}
