import Darwin
import Foundation

/// Owner-only bounded rotating log file under `~/Library/Logs/iPhoneUse` (or
/// `IPHONE_USE_STATE_DIR` / `IPHONE_USE_LOG_FILE` when explicitly configured).
/// LaunchServices discards stderr for bundled GUI apps; mirroring `log(_:)` here
/// preserves USB/capture diagnostics without unbounded disk growth.
final class DiagnosticLog {
    static let shared = DiagnosticLog()
    static let defaultMaxBytes = 1_048_576

    private let lock = NSLock()
    private let fileURL: URL?
    private let maxBytes: Int

    init(fileURL: URL?, maxBytes: Int = DiagnosticLog.defaultMaxBytes) {
        self.fileURL = fileURL
        self.maxBytes = max(1024, maxBytes)
    }

    convenience init(environment: [String: String] = ProcessInfo.processInfo.environment,
                     homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                     maxBytes: Int = DiagnosticLog.defaultMaxBytes) {
        self.init(fileURL: Self.resolveFileURL(environment: environment, homeDirectory: homeDirectory),
                  maxBytes: maxBytes)
    }

    static func resolveFileURL(environment: [String: String], homeDirectory: URL) -> URL? {
        if let explicit = environment["IPHONE_USE_LOG_FILE"] {
            let trimmed = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return nil }
            guard trimmed.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: trimmed)
        }
        let directory: URL
        if let stateDir = environment["IPHONE_USE_STATE_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !stateDir.isEmpty {
            guard stateDir.hasPrefix("/") else { return nil }
            directory = URL(fileURLWithPath: stateDir, isDirectory: true)
        } else {
            directory = homeDirectory.appendingPathComponent("Library/Logs/iPhoneUse", isDirectory: true)
        }
        return directory.appendingPathComponent("iphone-use.log", isDirectory: false)
    }

    static func sanitizeWorkerLine(_ raw: String, limit: Int = 1024) -> String {
        let trimmedInput = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmedInput.unicodeScalars.map { scalar -> Character in
            if scalar == "\t" { return " " }
            if CharacterSet.controlCharacters.contains(scalar) { return "?" }
            return Character(scalar)
        }
        let trimmed = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "…"
    }

    func append(_ entry: String) {
        guard let fileURL, !entry.isEmpty else { return }
        let data = Data(entry.utf8)
        lock.withLock {
            let directory = fileURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            rotateIfNeededLocked(at: fileURL, incomingCount: data.count)
            let fd = Darwin.open(fileURL.path, O_CREAT | O_WRONLY | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return }
            defer { Darwin.close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return }
            _ = fchmod(fd, 0o600)
            data.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                var written = 0
                while written < buffer.count {
                    let count = Darwin.write(fd, base.advanced(by: written), buffer.count - written)
                    if count < 0 {
                        if errno == EINTR { continue }
                        break
                    }
                    if count == 0 { break }
                    written += count
                }
            }
        }
    }

    private func rotateIfNeededLocked(at url: URL, incomingCount: Int) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return }
        guard Int(info.st_size) + incomingCount > maxBytes else { return }
        let rotated = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".1")
        var rotatedInfo = stat()
        if lstat(rotated.path, &rotatedInfo) == 0, (rotatedInfo.st_mode & S_IFMT) != S_IFREG {
            return
        }
        _ = Darwin.rename(url.path, rotated.path)
    }
}
