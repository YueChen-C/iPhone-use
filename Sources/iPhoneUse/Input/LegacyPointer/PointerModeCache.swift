import Foundation

/// A preference for the next motion proof, never authorization to drive a host.
/// The curve stays independent so an absolute success does not destroy it.
struct PointerModeCache: Codable, Equatable {
    enum Mode: String, Codable { case absolute, relative }

    enum Decision: String {
        case absolute, relative, discover, systemChanged

        /// A partial subscription is common during reconnect. Wait for our
        /// report instead of silently switching a known phone to the other mode.
        func probes(reports: Set<ReportID>, force: Bool = false) -> (absolute: Bool, relative: Bool) {
            let absolute = reports.contains(.absolutePointer)
            let relative = reports.contains(.relativeMouse)
            // Explicit rematching may use the only available channel, but
            // must not re-test both modes when the preferred one is present.
            if force && absolute != relative { return (absolute, relative) }
            return (self != .relative && absolute, self != .absolute && relative)
        }
    }

    private let schema: Int
    let udid: String
    let system: IOSSystemVersion?
    let mode: Mode
    // Schema 1 relative records already describe the curve. An old absolute
    // record has no evidence about the system that verified its backup curve.
    private let backupCurveSystem: IOSSystemVersion?
    private var curveSystem: IOSSystemVersion? { mode == .relative ? system : backupCurveSystem }

    func requiresCurveVerification(on current: IOSSystemVersion?) -> Bool {
        guard let curveSystem else { return mode == .absolute }
        return current.map(curveSystem.differs) ?? false
    }

    static func fileURL(udid: String, directory: URL) -> URL {
        let name = RelativePointerCalibration.screenFileURL(screenID: udid, directory: directory).lastPathComponent
        return directory.appendingPathComponent("modes", isDirectory: true).appendingPathComponent(name)
    }

    static func load(udid: String?, directory: URL = RelativePointerCalibration.directoryURL) -> Self? {
        guard let id = RelativePointerCalibration.canonicalScreenID(udid),
              let data = try? Data(contentsOf: fileURL(udid: id, directory: directory)),
              let record = try? JSONDecoder().decode(Self.self, from: data),
              record.schema == 1, record.udid == id else { return nil }
        return record
    }

    static func decision(record: Self?, system: IOSSystemVersion?, usableCurve: Bool) -> Decision {
        // Only relative devices need to check whether a new OS gained absolute support.
        if record?.mode == .absolute { return .absolute }
        if record?.requiresCurveVerification(on: system) == true { return .systemChanged }
        // Also migrate pre-cache installations, but not broken or rotated profiles.
        return usableCurve ? .relative : .discover
    }

    static func adoptRelative(udid: String, system: IOSSystemVersion?,
                              directory: URL = RelativePointerCalibration.directoryURL) throws {
        let record = load(udid: udid, directory: directory)
        guard decision(record: record, system: system, usableCurve: true) == .relative else { return }
        try save(.relative, udid: udid, system: system, directory: directory)
    }

    /// Called only after the association/measurement commit checks. Missing
    /// metadata is not evidence of an upgrade and must not erase a known build.
    static func save(_ mode: Mode, udid: String, system: IOSSystemVersion?,
                     directory: URL = RelativePointerCalibration.directoryURL) throws {
        guard let id = RelativePointerCalibration.canonicalScreenID(udid) else {
            throw DeviceError("pointer mode requires a physical iPhone UDID")
        }
        let previous = load(udid: id, directory: directory)
        let old = mode == .relative ? previous?.curveSystem : previous?.system
        var version = system ?? old
        if let old, version?.version == old.version, version?.build == nil { version = old }
        let updated = Self(schema: 1, udid: id, system: version, mode: mode,
            backupCurveSystem: mode == .absolute ? previous?.curveSystem : nil)
        guard updated != previous else { return }
        let url = fileURL(udid: id, directory: directory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: url, options: .atomic)
    }
}
