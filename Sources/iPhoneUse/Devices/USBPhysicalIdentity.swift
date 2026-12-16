import Foundation

/// Resolves the app's capture/screen identity to the full USB UDID that native
/// Apple services require.
///
/// macOS 27 publishes iOS screen-capture devices with an opaque, stable
/// CoreMediaIO UUID (`AVCaptureDevice.uniqueID`) instead of the USB UDID that
/// older releases used. That UUID is a valid capture key but never a physical
/// identity: `ddi inspect`, identity screenshots and the USB touch broker all
/// bind to an exact USB UDID. Native call sites therefore resolve first and
/// never pass an opaque capture UUID to a native service.
///
/// A direct UDID-shaped identity is accepted as-is. An opaque identity needs
/// an independently verified capture binding and the same attached USB device.
final class USBPhysicalIdentity {
    enum Failure: Error, CustomStringConvertible, Equatable {
        case malformedIdentity
        case unresolved(attachedDeviceCount: Int)
        case listing(String)

        var description: String {
            switch self {
            case .malformedIdentity:
                return "USB physical identity is malformed; no native device call was made"
            case .unresolved(let count):
                return "USB physical identity is unconfirmed with \(count) attached USB devices; "
                    + "connect only the target phone or select Bluetooth"
            case .listing(let detail):
                return "USB physical device list unavailable: \(detail)"
            }
        }
    }

    static let shared = USBPhysicalIdentity()

    private let loadAttachedUDIDs: () throws -> [String]
    private let store: USBPhysicalIdentityStore
    private let now: () -> Date
    private let cacheLifetime: TimeInterval
    private let presentationFailureCooldown: TimeInterval
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var cached: (devices: [String], at: Date)?
    private var attachmentGeneration = UUID()
    private var presentationRefreshPending = false
    private var presentationFailureAt: Date?
    private var bindings: [String: String]

    /// Injected dependencies keep resolution testable without devices, files or
    /// child processes. Production defaults are the read-only `ddi devices`
    /// enumeration and the per-user binding file.
    init(
        loadAttachedUDIDs: @escaping () throws -> [String] = USBPhysicalIdentity.systemAttachedUDIDs,
        store: USBPhysicalIdentityStore = USBPhysicalIdentityFileStore(),
        now: @escaping () -> Date = Date.init,
        cacheLifetime: TimeInterval = 2,
        presentationFailureCooldown: TimeInterval = 10,
        queue: DispatchQueue = DispatchQueue(label: "iphone-use.usb-physical-identity")
    ) {
        self.loadAttachedUDIDs = loadAttachedUDIDs
        self.store = store
        self.now = now
        self.cacheLifetime = cacheLifetime
        self.presentationFailureCooldown = presentationFailureCooldown
        self.queue = queue
        bindings = store.load()
    }

    /// Full USB UDID for one app-level capture/screen identity.
    func udid(for identity: String) throws -> String {
        let trimmed = identity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 256,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw Failure.malformedIdentity }
        if let canonical = NativeDDIInspection.canonicalUDID(trimmed) { return canonical }
        let attached = try attachedUDIDs()
        if let bound = knownUDID(for: trimmed), attached.contains(bound) { return bound }
        // Retain a detached binding. Remaining phones cannot inherit its UUID.
        throw Failure.unresolved(attachedDeviceCount: attached.count)
    }

    /// A known binding is useful for admission checks, but does not prove attachment.
    func knownUDID(for identity: String) -> String? {
        let trimmed = identity.trimmingCharacters(in: .whitespacesAndNewlines)
        if let canonical = NativeDDIInspection.canonicalUDID(trimmed) { return canonical }
        return lock.withLock { bindings[trimmed] }
    }

    /// Optional variant for non-throwing reporting paths.
    func resolvedUDID(for identity: String) -> String? {
        try? udid(for: identity)
    }

    /// UI callers may use a fresh snapshot but must never wait for enumeration.
    func presentationUDID(for identity: String) -> String? {
        if let direct = NativeDDIInspection.canonicalUDID(identity) { return direct }
        guard let bound = knownUDID(for: identity) else { return nil }
        return lock.withLock {
            let now = self.now()
            if let cached, now.timeIntervalSince(cached.at) < cacheLifetime {
                return cached.devices.contains(bound) ? bound : nil
            }
            if let failedAt = presentationFailureAt,
                now.timeIntervalSince(failedAt) < presentationFailureCooldown
            { return nil }
            guard !presentationRefreshPending else { return nil }
            presentationRefreshPending = true
            queue.async { [self] in
                let generation = lock.withLock { attachmentGeneration }
                defer { lock.withLock { presentationRefreshPending = false } }
                do { _ = try readAttachedUDIDs(forceRefresh: false) }
                catch {
                    lock.withLock {
                        if attachmentGeneration == generation { presentationFailureAt = self.now() }
                    }
                }
            }
            return nil
        }
    }

    /// Attached USB iOS device UDIDs. Enumeration is read-only and cached for
    /// `cacheLifetime` so status polling never spawns a child per frame.
    func attachedUDIDs(forceRefresh: Bool = false) throws -> [String] {
        try queue.sync { try readAttachedUDIDs(forceRefresh: forceRefresh) }
    }

    // Only the enumeration queue calls this. The snapshot lock never spans native I/O.
    private func readAttachedUDIDs(forceRefresh: Bool) throws -> [String] {
        let (cached, generation) = lock.withLock { (self.cached, attachmentGeneration) }
        if !forceRefresh, let cached, now().timeIntervalSince(cached.at) < cacheLifetime {
            return cached.devices
        }
        let devices: [String]
        do { devices = try loadAttachedUDIDs() }
        catch let failure as Failure { throw failure }
        catch { throw Failure.listing(String(describing: error)) }
        let normalized = Array(Set(devices.compactMap(NativeDDIInspection.canonicalUDID))).sorted()
        lock.withLock {
            if attachmentGeneration == generation {
                self.cached = (normalized, now())
                presentationFailureAt = nil
            }
        }
        return normalized
    }

    func invalidate() {
        lock.withLock {
            attachmentGeneration = UUID()
            cached = nil
            presentationFailureAt = nil
        }
    }

    /// Called only after comparing an exact-device screenshot with the current
    /// capture source. A conflicting binding must never be overwritten.
    @discardableResult
    func learn(identity: String, udid: String) -> Bool {
        let trimmed = identity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 256,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let canonical = NativeDDIInspection.canonicalUDID(udid)
        else { return false }
        return lock.withLock {
            if let bound = bindings[trimmed] { return bound == canonical }
            guard bindings.count < USBPhysicalIdentityFileStore.maximumBindings else { return false }
            bindings[trimmed] = canonical
            store.save(bindings)
            return true
        }
    }

    /// Child process is the same executable so the read-only MobileDevice
    /// enumeration stays outside the GUI process and the DDI input lease.
    private static func systemAttachedUDIDs() throws -> [String] {
        guard let executable = Bundle.main.executableURL else {
            throw Failure.listing("application executable unavailable")
        }
        struct Reply: Decodable { let devices: [NativeDDIInspection.AttachedDevice] }
        let data = try DDINativeProcess.run(executable: executable, arguments: ["ddi", "devices"], timeout: 8)
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.devices.count <= 32 else { throw Failure.listing("device list exceeds limit") }
        return reply.devices.map(\.udid)
    }
}

/// Persisted capture identity -> USB UDID bindings.
protocol USBPhysicalIdentityStore: AnyObject {
    func load() -> [String: String]
    func save(_ bindings: [String: String])
}

/// Per-user bindings are an optimization only: losing or corrupting this file
/// never authorizes another phone. Opaque identities with missing bindings
/// need independent capture verification again.
final class USBPhysicalIdentityFileStore: USBPhysicalIdentityStore {
    static let maximumBindings = 64
    private static let maximumBytes = 256 * 1024

    let file: URL

    init(file: URL? = nil) {
        if let file {
            self.file = file
        } else {
            let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("iPhoneUse", isDirectory: true)
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            self.file = directory.appendingPathComponent("usb-physical-identities.json")
        }
    }

    private struct Payload: Codable {
        let schemaVersion: Int
        let bindings: [String: String]
    }

    func load() -> [String: String] {
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0, size <= Self.maximumBytes,
              let data = try? Data(contentsOf: file),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.schemaVersion == 2, payload.bindings.count <= Self.maximumBindings
        else { return [:] }
        // Schema 1 allowed binding by USB count alone and is not trusted.
        var result: [String: String] = [:]
        for (identity, udid) in payload.bindings {
            let bounded = !identity.isEmpty && identity.utf8.count <= 256
                && !identity.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            guard bounded, let canonical = NativeDDIInspection.canonicalUDID(udid),
                  result[identity] == nil else { continue }
            result[identity] = canonical
        }
        return result
    }

    func save(_ bindings: [String: String]) {
        guard bindings.count <= Self.maximumBindings else { return }
        let payload = Payload(schemaVersion: 2, bindings: bindings)
        guard let data = try? JSONEncoder().encode(payload), data.count <= Self.maximumBytes else { return }
        do {
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {}
    }
}
