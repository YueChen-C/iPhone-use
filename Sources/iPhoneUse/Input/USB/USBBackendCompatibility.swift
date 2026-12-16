import Foundation

struct IOSSystemVersion: Codable, Equatable {
    let version: String
    let build: String?

    func differs(from other: Self) -> Bool {
        version != other.version || (build != nil && other.build != nil && build != other.build)
    }
}

/// A window can cancel an in-flight read without changing the selected route.
final class USBBackendSelectionRequest {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// Eligibility only: iOS 17+ still needs the existing identity/service gates.
/// The isolated native inspection is read-only, exact-UDID bound and bounded.
enum USBBackendCompatibility {
    enum Failure: Error, CustomStringConvertible {
        case unsupported(String), unavailable, inspection(String), identity(String)
        var description: String {
            switch self {
            case .unsupported(let version): StringsUSBControl.current.requiresiOS17(version)
            case .unavailable: StringsUSBControl.current.versionUnavailable
            case .inspection(let diagnostic): StringsUSBControl.current.versionUnavailable + "\n" + diagnostic
            case .identity(let diagnostic): StringsUSBControl.current.identityUnavailable + "\n" + diagnostic
            }
        }
    }

    static func validate(version: String) throws {
        guard try majorVersion(version) >= 17 else { throw Failure.unsupported(version) }
    }

    private static func majorVersion(_ version: String) throws -> Int {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard version.utf8.count <= 64, (1...3).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let major = Int(parts[0]) else { throw Failure.unavailable }
        return major
    }

    static func require(physicalID: String) throws {
        try validate(version: version(physicalID: physicalID))
    }

    /// Resolve the app's capture identity to the full USB UDID before any native
    /// call. macOS 27 exposes an opaque CoreMediaIO UUID as the capture UID, so
    /// passing it to MobileDevice can never identify a phone.
    static func resolveUSBUDID(_ physicalID: String) throws -> String {
        do { return try USBPhysicalIdentity.shared.udid(for: physicalID) }
        catch { throw Failure.identity(String(describing: error)) }
    }

    /// Keep the original child/transport diagnostic. A read failure does not
    /// establish a DDI, trust or Developer Mode fault.
    static func version(
        physicalID: String, inspect: (String) throws -> String = inspectVersion,
        resolve: (String) throws -> String = { try USBPhysicalIdentity.shared.udid(for: $0) }
    ) throws -> String {
        try systemVersion(physicalID: physicalID, inspect: inspect, resolve: resolve).version
    }

    static func systemVersion(
        physicalID: String, inspect: (String) throws -> String = inspectVersion,
        resolve: (String) throws -> String = { try USBPhysicalIdentity.shared.udid(for: $0) }
    ) throws -> IOSSystemVersion {
        let usbUDID: String
        do { usbUDID = try resolve(physicalID) }
        catch let failure as Failure { throw failure }
        catch { throw Failure.identity(String(describing: error)) }
        do {
            let json = try inspect(usbUDID)
            guard let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  let value = object["productVersion"] as? String else { throw Failure.unavailable }
            _ = try majorVersion(value) // Older iOS versions are valid metadata for Bluetooth.
            let build = object["productBuild"] as? String
            return IOSSystemVersion(version: value, build: build?.isEmpty == false ? build : nil)
        } catch let error as Failure { throw error }
        catch { throw Failure.inspection(String(describing: error)) }
    }

    private static func inspectVersion(physicalID: String) throws -> String {
        guard let executable = Bundle.main.executableURL else { throw Failure.unavailable }
        return try DDIReviewClient(executable: executable).run(.productVersion(physicalID)).json
    }
}
