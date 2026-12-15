import XCTest

@testable import iPhoneUse

final class AutomaticCalibrationStatusTests: XCTestCase {
    func testNewStartFailureIsNotMaskedByStaleCompletedJob() {
        let status = DeviceRegistry.automaticCalibrationStatus(
            adaptation: ["state": "complete", "result": "previous-run"],
            startFailure: "USB route is not ready", needsCalibration: true, hasPhysicalIdentity: true)

        XCTAssertEqual(status?["state"] as? String, "not_started")
        XCTAssertEqual(status?["reason"] as? String, "USB route is not ready")
    }

    func testActiveMeasurementIsNotMaskedByLaterStartFailure() {
        let status = DeviceRegistry.automaticCalibrationStatus(
            adaptation: ["state": "measuring", "progress": 0.4],
            startFailure: "another attempt was rejected", needsCalibration: true, hasPhysicalIdentity: true)

        XCTAssertEqual(status?["state"] as? String, "measuring")
        XCTAssertEqual(status?["progress"] as? Double, 0.4)
        XCTAssertNil(DeviceRegistry.calibrationStartFailureToRecord(
            "another attempt was rejected", adaptation: ["state": "measuring"]))
    }

    func testMissingPhysicalIdentityIsReportedOnlyWhenCalibrationIsNeeded() {
        let waiting = DeviceRegistry.automaticCalibrationStatus(
            adaptation: nil, startFailure: nil, needsCalibration: true, hasPhysicalIdentity: false)
        XCTAssertEqual(waiting?["state"] as? String, "waiting_for_physical_identity")

        XCTAssertNil(DeviceRegistry.automaticCalibrationStatus(
            adaptation: nil, startFailure: nil, needsCalibration: false, hasPhysicalIdentity: false))
        XCTAssertNil(DeviceRegistry.automaticCalibrationStatus(
            adaptation: nil, startFailure: nil, needsCalibration: true, hasPhysicalIdentity: true))
    }

    func testRejectedRepeatDuringMeasurementCannotMaskItsLaterCompletion() {
        let failure = DeviceRegistry.calibrationStartFailureToRecord(
            "already running", adaptation: ["state": "measuring"])
        let completed = DeviceRegistry.automaticCalibrationStatus(
            adaptation: ["state": "complete"], startFailure: failure,
            needsCalibration: false, hasPhysicalIdentity: true)

        XCTAssertEqual(completed?["state"] as? String, "complete")
    }
}
