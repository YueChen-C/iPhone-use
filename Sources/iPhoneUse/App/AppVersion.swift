import Foundation

/// Resolves the version string the workbench header shows.
///
/// The release pipeline stamps `CFBundleShortVersionString` from the Git tag
/// (`v2.0.2` → `2.0.2`) into the generated app bundle, so the header follows the
/// published release instead of a hand-edited constant. Plain `swift run`
/// executions have no application bundle; `IPHONE_USE_VERSION` covers those.
enum AppVersion {
    /// Environment override for bundle-less development runs.
    static let environmentKey = "IPHONE_USE_VERSION"
    /// Shown only when neither the bundle nor the override provides a version.
    static let developmentFallback = "dev"
    /// Longest version the header may render before it truncates.
    static let maximumBundleValueLength = 40

    static var display: String {
        resolve(
            bundleValue: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            environmentValue: ProcessInfo.processInfo.environment[environmentKey])
    }

    /// The application bundle value wins so a built app always reports the
    /// release it shipped as; the environment only fills in for bundle-less runs.
    static func resolve(bundleValue: String?, environmentValue: String? = nil) -> String {
        for candidate in [bundleValue, environmentValue] {
            if let version = normalized(candidate) { return version }
        }
        return developmentFallback
    }

    /// Accepts `2.0.2`, `v2.0.2`, `2.0.2-beta.1`, and rejects anything that would
    /// render as path or whitespace noise in the header.
    static func normalized(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V") ? String(trimmed.dropFirst()) : trimmed
        guard stripped.first?.isNumber == true,
            stripped.utf8.count <= maximumBundleValueLength,
            !stripped.contains(where: { $0.isWhitespace || $0 == "/" || $0 == "\\" })
        else { return nil }
        return stripped
    }
}
