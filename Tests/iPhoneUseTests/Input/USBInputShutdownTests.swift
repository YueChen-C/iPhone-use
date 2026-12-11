import XCTest
@testable import iPhoneUse

final class USBInputShutdownTests: XCTestCase {
    private let udid = "00008101-0018242C3400001E"

    func testDefaultBLESelectionAndUSBRouteRemainIsolatedPerDevice() {
        let controller = USBInputController(requireUSB: { _ in })
        XCTAssertEqual(controller.selected("target"), .ble)
        let oldGeneration = controller.generation("target")
        XCTAssertTrue(controller.permitsBLE("target", generation: oldGeneration))
        XCTAssertTrue(controller.applyDefault(physicalID: "target", version: "17.3"))
        XCTAssertEqual(controller.selected("target"), .usb)
        XCTAssertFalse(controller.permitsBLE("target", generation: nil))
        XCTAssertFalse(controller.permitsBLE("target", generation: oldGeneration))
        XCTAssertEqual(controller.selected("peer"), .ble)
        XCTAssertTrue(controller.permitsBLE("peer", generation: nil))
        XCTAssertTrue(controller.stop(waitTimeout: 1))
    }

    func testCaptureChangeDoesNotPrepareAnUnboundLaunchSelectionOrSwitchBackend() throws {
        let controller = USBInputController(requireUSB: { _ in XCTFail("The launch override has no verified capture") })
        try controller.selectAtLaunch(physicalID: udid)
        let generation = controller.generation(udid)
        controller.captureDidChange()
        XCTAssertEqual(controller.selected(udid), .ble)
        XCTAssertEqual(controller.generation(udid), generation)
        XCTAssertTrue(controller.permitsBLE(udid, generation: generation))
        XCTAssertTrue(controller.stop(waitTimeout: 1))
    }

    func testCaptureChangeCannotReopenStoppedAdmission() throws {
        let controller = USBInputController(requireUSB: { _ in })
        try controller.selectAtLaunch(physicalID: udid)
        XCTAssertTrue(controller.stop(waitTimeout: 1))
        let generation = controller.generation(udid)
        controller.captureDidChange()
        XCTAssertEqual(controller.generation(udid), generation)
        XCTAssertFalse(controller.permitsBLE(udid, generation: nil))
        XCTAssertFalse(controller.permitsBLE("other", generation: nil))
        XCTAssertTrue(controller.stop(waitTimeout: 0))
    }

    func testStopWithoutWorkersClosesAdmissionAndIsIdempotent() throws {
        let controller = USBInputController(requireUSB: { _ in })
        XCTAssertTrue(controller.permitsBLE("fixture", generation: nil))
        XCTAssertTrue(controller.stop(waitTimeout: 1))
        XCTAssertFalse(controller.permitsBLE("fixture", generation: nil))
        XCTAssertThrowsError(try controller.selectAtLaunch(physicalID: udid)) { error in
            XCTAssertEqual((error as? USBInputFailure)?.code, .staleSession)
        }
        XCTAssertEqual(controller.selected("fixture"), .ble)
        XCTAssertTrue(controller.stop(waitTimeout: 0))
    }

    func testStopInvalidatesPreviouslySelectedRouteAndUnknownBLEInputs() {
        let controller = USBInputController(requireUSB: { _ in })
        XCTAssertTrue(controller.applyDefault(physicalID: "fixture", version: "17.3"))
        let generation = controller.generation("fixture")
        XCTAssertTrue(controller.stop(waitTimeout: 1))
        XCTAssertNotEqual(controller.generation("fixture"), generation)
        XCTAssertFalse(controller.permitsBLE("fixture", generation: generation))
        XCTAssertFalse(controller.permitsBLE("other-fixture", generation: nil))
    }

    func testUnconfirmedInputReleaseCannotProduceSuccessfulSignalExit() throws {
        let cleanCapture = ScreenCaptureStopResult(initiated: true, captureDrained: true, usbRestored: true)
        XCTAssertEqual(Application.terminationExitCode(for: cleanCapture, usbInputReleased: true), 0)
        XCTAssertEqual(Application.terminationExitCode(for: cleanCapture, usbInputReleased: false), 1)
    }

    func testInvalidTimeoutCannotReopenAdmission() throws {
        for timeout in [Double.nan, .infinity, -1] {
            let controller = USBInputController(requireUSB: { _ in })
            _ = controller.stop(waitTimeout: timeout)
            XCTAssertFalse(controller.permitsBLE("fixture", generation: nil))
            XCTAssertTrue(controller.stop(waitTimeout: 1))
        }
    }
}
