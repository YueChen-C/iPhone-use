import AppKit
import XCTest

@testable import iPhoneUse

/// The workbench header reports the release version, so these tests pin the
/// resolution rules that replace the hand-edited `2.0` literal.
final class AppVersionTests: XCTestCase {
    func testBuiltAppReportsItsBundleVersionOverTheEnvironment() {
        XCTAssertEqual(AppVersion.resolve(bundleValue: "2.0.2", environmentValue: "9.9.9"), "2.0.2")
    }

    func testReleaseTagPrefixIsStrippedSoTheHeaderReadsLikeAVersion() {
        XCTAssertEqual(AppVersion.resolve(bundleValue: "v2.0.2"), "2.0.2")
        XCTAssertEqual(AppVersion.resolve(bundleValue: "  V2.0.2-beta.1  "), "2.0.2-beta.1")
    }

    func testBundleLessRunUsesTheEnvironmentOverride() {
        XCTAssertEqual(AppVersion.resolve(bundleValue: nil, environmentValue: "2.0.2"), "2.0.2")
        XCTAssertEqual(AppVersion.resolve(bundleValue: "", environmentValue: "v2.0.2"), "2.0.2")
        XCTAssertEqual(AppVersion.resolve(bundleValue: "unknown", environmentValue: "2.0.2"), "2.0.2")
    }

    func testUnusableValuesFallBackToTheDevelopmentLabel() {
        let unusable: [String?] = [nil, "", "   ", "v", "-beta", "2.0 2", "2.0/../3", String(repeating: "2", count: 41)]
        for raw in unusable {
            XCTAssertEqual(
                AppVersion.resolve(bundleValue: raw), AppVersion.developmentFallback, String(describing: raw))
        }
        XCTAssertFalse(AppVersion.display.isEmpty)
    }

    func testHeaderWidthFitsTheRenderedVersionLabel() {
        let font = NSFont.systemFont(ofSize: 10)
        XCTAssertLessThanOrEqual(WorkbenchRootView.versionMaximumWidth, 319 - 247, "never overlaps the breadcrumb")
        for version in ["2.0", "2.0.2", "2.0.2-beta.1", "2.0.2-beta.1-candidate"] {
            let label = NSTextField(labelWithString: version)
            label.font = font
            let rendered = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 800, height: 20)).width ?? 0
            let reserved = WorkbenchRootView.versionWidth(for: version, font: font)
            if rendered <= WorkbenchRootView.versionMaximumWidth {
                XCTAssertGreaterThanOrEqual(reserved, rendered, "\(version) would truncate")
            } else {
                XCTAssertEqual(reserved, WorkbenchRootView.versionMaximumWidth, "\(version) clamps at the cap")
            }
        }
        XCTAssertGreaterThan(
            WorkbenchRootView.versionWidth(for: "2.0.2", font: font),
            WorkbenchRootView.versionWidth(for: "2.0", font: font))
    }

    func testWorkbenchHeaderShowsTheResolvedVersion() {
        _ = NSApplication.shared
        let root = WorkbenchRootView(frame: NSRect(x: 0, y: 0, width: 1440, height: 850), preview: true)
        root.refreshLocalization()
        XCTAssertEqual(root.displayVersion, AppVersion.display)
        root.stop()
    }
}
