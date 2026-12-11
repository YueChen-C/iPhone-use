import Foundation

/// Only an explicit, accepted transport choice is stored. Readiness, failures,
/// launch overrides and discovered defaults must never overwrite a user choice.
final class InputBackendPreferences {
    static let shared = InputBackendPreferences(defaults: .standard)
    static let defaultsKey = "IPHONE_USE_INPUT_BACKENDS"
    private let lock = NSLock()
    private let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    func load() -> [String: InputBackendKind] {
        lock.withLock { read() }
    }

    /// The stored key is the app's capture identity, which macOS 27 publishes as
    /// an opaque screen-capture UUID. It is a local route preference, never a
    /// native device address; native paths resolve it separately.
    static func isStorableIdentity(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128
            && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    func save(_ backend: InputBackendKind, physicalID: String) {
        guard Self.isStorableIdentity(physicalID) else { return }
        lock.withLock {
            var values = read()
            values[physicalID] = backend
            defaults.set(values.mapValues(\.rawValue), forKey: Self.defaultsKey)
        }
    }

    private func read() -> [String: InputBackendKind] {
        guard let values = defaults.dictionary(forKey: Self.defaultsKey) else { return [:] }
        var result: [String: InputBackendKind] = [:]
        for (id, value) in values {
            guard Self.isStorableIdentity(id),
                let value = value as? String, let backend = InputBackendKind(rawValue: value) else { continue }
            result[id] = backend
        }
        return result
    }
}
