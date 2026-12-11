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
/// Resolution never guesses between phones. A direct UDID-shaped identity is
/// accepted as-is; an opaque identity is bound only when exactly one USB iOS
/// device is attached (the same single-device evidence the capture pipeline
/// already uses) or when a previously learned binding is still attached.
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
    private let queue = DispatchQueue(label: "iphone-use.usb-physical-identity")
    private let lock = NSLock()
    private var cached: (devices: [String], at: Date)?
    private var bindings: [String: String]

    /// Injected dependencies keep resolution testable without devices, files or
    /// child processes. Production defaults are the read-only `ddi devices`
    /// enumeration and the per-user binding file.
    init(
        loadAttachedUDIDs: @escaping () throws -> [String] = USBPhysicalIdentity.systemAttachedUDIDs,
        store: USBPhysicalIdentityStore = USBPhysicalIdentityFileStore(),
        now: @escaping () -> Date = Date.init,
        cacheLifetime: TimeInterval = 2
    ) {
        self.loadAttachedUDIDs = loadAttachedUDIDs
        self.store = store
        self.now = now
        self.cacheLifetime = cacheLifetime
        bindings = store.load()
    }

    /// Full USB UDID for one app-level capture/screen identity.
    func udid(for identity: String) throws -> String {
        let trimmed = identity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 256,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw Failure.malformedIdentity }
        // macOS 26 and earlier used the USB UDID as the capture UID. Keep that
        // path unchanged and free of extra device work.
        if let canonical = NativeDDIInspection.canonicalUDID(trimmed) { return canonical }
        let attached = try attachedUDIDs()
        let bound = lock.withLock { bindings[trimmed] }
        if let bound, attached.contains(where: { NativeDDIInspection.sameIdentity($0, bound) }) {
            return bound
        }
        // A binding whose phone is no longer attached is stale. Drop it before
        // any single-device binding so a detached phone's UDID can never be
        // reused for another capture identity.
        if bound != nil { removeBinding(identity: trimmed) }
        // A lone attached USB device is the same single-device evidence that
        // already admits a lone capture source. Bind it once; later multi-device
        // sessions reuse the persisted binding instead of guessing by name.
        if attached.count == 1 {
            learn(identity: trimmed, udid: attached[0])
            return attached[0]
        }
        throw Failure.unresolved(attachedDeviceCount: attached.count)
    }

    /// Optional variant for non-throwing reporting paths.
    func resolvedUDID(for identity: String) -> String? {
        try? udid(for: identity)
    }

    /// Attached USB iOS device UDIDs. Enumeration is read-only and cached for
    /// `cacheLifetime` so status polling never spawns a child per frame.
    func attachedUDIDs(forceRefresh: Bool = false) throws -> [String] {
        try queue.sync {
            let now = self.now()
            if !forceRefresh, let cached, now.timeIntervalSince(cached.at) < cacheLifetime {
                return cached.devices
            }
            let devices: [String]
            do { devices = try loadAttachedUDIDs() }
            catch let failure as Failure { throw failure }
            catch { throw Failure.listing(String(describing: error)) }
            let normalized = Array(Set(devices.compactMap(NativeDDIInspection.canonicalUDID))).sorted()
            lock.withLock { cached = (normalized, now) }
            return normalized
        }
    }

    func invalidate() {
        lock.withLock { cached = nil }
    }

    /// Persist one learned capture identity -> USB UDID binding. Only canonical
    /// UDIDs and bounded printable identities are stored.
    @discardableResult
    func learn(identity: String, udid: String) -> Bool {
        let trimmed = identity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 256,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let canonical = NativeDDIInspection.canonicalUDID(udid)
        else { return false }
        let updated: [String: String]? = lock.withLock {
            guard bindings[trimmed] != canonical else { return nil }
            var next = bindings
            next[trimmed] = canonical
            if next.count > USBPhysicalIdentityFileStore.maximumBindings {
                // Cheap bound: drop an unrelated entry, never the one just
                // learned. Bindings are only an optimization; losing one
                // requires re-learning through single-device attachment.
                if let stale = next.keys.first(where: { $0 != trimmed }) { next.removeValue(forKey: stale) }
            }
            bindings = next
            return next
        }
        if let updated { store.save(updated) }
        return true
    }

    private func removeBinding(identity: String) {
        let updated: [String: String]? = lock.withLock {
            guard bindings.removeValue(forKey: identity) != nil else { return nil }
            return bindings
        }
        if let updated { store.save(updated) }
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
/// never authorizes another phone. A lone attached device re-learns its exact
/// binding; multiple attached devices stay unresolved until learned singly.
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
              payload.schemaVersion == 1, payload.bindings.count <= Self.maximumBindings
        else { return [:] }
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
        let payload = Payload(schemaVersion: 1, bindings: bindings)
        guard let data = try? JSONEncoder().encode(payload), data.count <= Self.maximumBytes else { return }
        do {
            try data.write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {}
    }
}
