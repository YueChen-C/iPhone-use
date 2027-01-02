import Darwin
import Foundation
import XCTest

@testable import iPhoneUse

final class DiagnosticLogTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("iphone-use-diag-log-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testEnvironmentResolutionHonorsAbsoluteOverridesAndDisablesEmptyLogFile() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        XCTAssertEqual(
            DiagnosticLog.resolveFileURL(environment: [:], homeDirectory: home)?.path,
            "/Users/example/Library/Logs/iPhoneUse/iphone-use.log")
        XCTAssertEqual(
            DiagnosticLog.resolveFileURL(
                environment: ["IPHONE_USE_STATE_DIR": "/tmp/iphone-use-state"], homeDirectory: home)?.path,
            "/tmp/iphone-use-state/iphone-use.log")
        XCTAssertNil(
            DiagnosticLog.resolveFileURL(
                environment: ["IPHONE_USE_STATE_DIR": "relative/path"], homeDirectory: home))
        XCTAssertEqual(
            DiagnosticLog.resolveFileURL(
                environment: ["IPHONE_USE_LOG_FILE": "/tmp/custom.log"], homeDirectory: home)?.path,
            "/tmp/custom.log")
        XCTAssertNil(
            DiagnosticLog.resolveFileURL(
                environment: ["IPHONE_USE_LOG_FILE": "   "], homeDirectory: home))
        XCTAssertNil(
            DiagnosticLog.resolveFileURL(
                environment: ["IPHONE_USE_LOG_FILE": "relative.log"], homeDirectory: home))
    }

    func testAppendCreatesOwnerOnlyFileAndRotatesWithinBound() throws {
        let dir = try makeTempDirectory()
        let file = dir.appendingPathComponent("iphone-use.log")
        let logger = DiagnosticLog(fileURL: file, maxBytes: 1024)

        let chunk = String(repeating: "a", count: 400) + "\n"
        logger.append(chunk)
        logger.append(chunk)

        var info = stat()
        XCTAssertEqual(lstat(file.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), chunk + chunk)

        // Third append exceeds 1024 bytes -> rotates prior content to .1.
        let latest = "latest-usb-failure-entry\n"
        logger.append(String(repeating: "b", count: 300) + "\n")
        logger.append(latest)

        let rotated = dir.appendingPathComponent("iphone-use.log.1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rotated.path))
        let currentText = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(currentText.hasSuffix(latest))
        XCTAssertLessThanOrEqual(currentText.utf8.count, 1024)
    }

    func testAppendRefusesSymlinkTarget() throws {
        let dir = try makeTempDirectory()
        let victim = dir.appendingPathComponent("victim.txt")
        try "untouched".write(to: victim, atomically: true, encoding: .utf8)
        let symlink = dir.appendingPathComponent("iphone-use.log")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: victim)

        let logger = DiagnosticLog(fileURL: symlink, maxBytes: 2048)
        logger.append("should-not-follow-symlink\n")

        XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "untouched")
    }

    func testSanitizeWorkerLineStripsControlCharactersAndBoundsLength() {
        let dirty = "  CoreDevice\t1011:\u{0007} control unavailable\n"
        XCTAssertEqual(DiagnosticLog.sanitizeWorkerLine(dirty), "CoreDevice 1011:? control unavailable")
        let huge = String(repeating: "x", count: 1200)
        let bounded = DiagnosticLog.sanitizeWorkerLine(huge, limit: 64)
        XCTAssertEqual(bounded, String(repeating: "x", count: 64) + "…")
    }
}
