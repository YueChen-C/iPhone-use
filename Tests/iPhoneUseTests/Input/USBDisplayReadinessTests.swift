import XCTest
@testable import iPhoneUse

final class USBDisplayReadinessTests: XCTestCase {
    private func screen(primary: Any = true, external: Any = false,
                        size: [NSNumber] = [1170, 2532]) -> [String: Any] {
        ["primary": primary, "external": external, "currentOrientation": "rot0",
         "nativeOrientation": "rot0", "currentMode": ["size": size]]
    }

    private func reply(_ screens: [[String: Any]]) -> [String: Any] {
        ["CoreDevice.output": ["backlightState": "activeOn", "displays": screens]]
    }

    private func panel(cover: Bool, active: Bool) -> [String: Any] {
        var value = screen(primary: cover, size: cover ? [1398, 2034] : [2007, 2853])
        value["uniqueId"] = cover ? "cover" : "inner"
        value["currentOrientation"] = cover ? "rot0" : "rot90"
        value["active"] = active
        value["backlightState"] = active ? "activeOn" : "off"
        return value
    }

    private func reject(_ screens: [[String: Any]], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try USBTouchSession.displayDimensions(reply(screens)), file: file, line: line) {
            XCTAssertEqual(($0 as? USBPreparationFailure)?.reason, .displayUnavailable, file: file, line: line)
        }
    }

    func testExactlyOneTypedPrimaryWithSecondaryDisplaysRemainsSupported() throws {
        for screens in [[screen()], [screen(primary: false, external: true), screen()],
                        [screen(), screen(primary: false, external: true)]] {
            let size = try USBTouchSession.displayDimensions(reply(screens))
            XCTAssertEqual(size.0, 1170); XCTAssertEqual(size.1, 2532)
        }
    }

    func testDuoChoosesLitPanelAndMatchesOnlyItsOrientedCapture() throws {
        let external = screen(primary: false, external: true)
        let coverFrame = CGSize(width: 1398, height: 2034)
        let innerFrame = CGSize(width: 2034, height: 1432)
        let point = USBTouchPoint(x: 0.25, y: 0.5)
        let folded = try USBTouchSession.activeDisplay(reply([
            panel(cover: false, active: false), external, panel(cover: true, active: true)]))
        XCTAssertEqual(folded.panelID, "cover")
        XCTAssertEqual(folded.nativePoint(point), point)
        XCTAssertTrue(USBDeviceInput.captureMatchesDisplay(coverFrame, display: folded.dimensions))
        XCTAssertFalse(USBDeviceInput.captureMatchesDisplay(innerFrame, display: folded.dimensions))

        var inner = panel(cover: false, active: true)
        let cover = panel(cover: true, active: false)
        let open = try USBTouchSession.activeDisplay(reply([external, cover, inner]))
        XCTAssertEqual(open.panelID, "inner")
        XCTAssertEqual(open.captureSize, CGSize(width: 2034, height: 1431))
        XCTAssertTrue(USBDeviceInput.captureMatchesDisplay(innerFrame, display: open.dimensions))
        XCTAssertFalse(USBDeviceInput.captureMatchesDisplay(coverFrame, display: open.dimensions))
        XCTAssertEqual(open.nativePoint(point), USBTouchPoint(x: 0.5, y: 0.75))
        inner["currentOrientation"] = "rot270"
        let rotated = try USBTouchSession.activeDisplay(reply([inner, cover]))
        XCTAssertNotEqual(open, rotated)
        XCTAssertEqual(rotated.nativePoint(point), USBTouchPoint(x: 0.5, y: 0.25))
    }

    func testDuoInactiveBacklightCanLagThePanelSwitch() throws {
        let cover = panel(cover: true, active: true)
        var inner = panel(cover: false, active: false)
        let folded = try USBTouchSession.activeDisplay(reply([cover, inner]))
        inner["backlightState"] = "activeOn"
        XCTAssertEqual(try USBTouchSession.activeDisplay(reply([inner, cover])), folded)
    }

    func testDuoRejectsTransitionStatesAndAmbiguousPanelIdentity() {
        let cover = panel(cover: true, active: false)
        let inner = panel(cover: false, active: true)
        reject([cover, panel(cover: false, active: false)])
        reject([panel(cover: true, active: true), inner])
        for field in ["active", "uniqueId"] {
            var missing = cover
            missing.removeValue(forKey: field)
            reject([missing, inner])
        }
        for change: [String: Any] in [["uniqueId": "cover"], ["uniqueId": " "], ["active": 1],
                                      ["backlightState": "off"], ["currentOrientation": "unknown"]] {
            reject([cover, inner.merging(change) { _, new in new }])
        }
    }

    func testDuplicatePrimaryIsRejectedRegardlessOfOrderOrDimensions() {
        let landscape = screen(size: [2532, 1170])
        reject([screen(), landscape]); reject([landscape, screen()])
        reject([screen(), screen()]); reject([]); reject([screen(primary: false)])
    }

    func testPrimaryAndExternalFlagsRejectNumericStringOrAbsentValues() {
        for value: Any in [NSNumber(value: 1), NSNumber(value: 0), "true", NSNull()] {
            reject([screen(primary: value)]); reject([screen(external: value)])
            reject([screen(), screen(primary: value, external: true)])
        }
        var missingPrimary = screen(); missingPrimary.removeValue(forKey: "primary")
        var missingExternal = screen(); missingExternal.removeValue(forKey: "external")
        reject([missingPrimary]); reject([missingExternal]); reject([screen(), missingPrimary])
    }

    func testBooleanDimensionsAreRejectedRatherThanCoercedToOne() {
        reject([screen(size: [NSNumber(value: true), 2532])])
        reject([screen(size: [1170, NSNumber(value: true)])])
    }

    func testNativeWireScalarTypesSurviveXPCDecode() throws {
        let answer = USBXPCValue.dictionary(["CoreDevice.output": .dictionary([
            "backlightState": .text("activeOn"), "displays": .array([.dictionary([
                "primary": .bool(true), "external": .bool(false),
                "currentOrientation": .text("rot0"), "nativeOrientation": .text("rot0"),
                "currentMode": .dictionary(["size": .array([.uint(1170), .uint(2532)])])])])])])
        var decoder = AXRSDDecoder(data: answer.encode())
        let decoded = try XCTUnwrap(try decoder.object() as? [String: Any])
        let size = try USBTouchSession.displayDimensions(decoded)
        XCTAssertEqual(size.0, 1170); XCTAssertEqual(size.1, 2532)
    }
}
