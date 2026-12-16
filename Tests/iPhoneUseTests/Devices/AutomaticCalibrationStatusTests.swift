import XCTest

@testable import iPhoneUse

final class AutomaticCalibrationStatusTests: XCTestCase {
    private let context = PointerCalibrationStartFailures.Context(
        screenID: "screen", source: UUID(), run: 1, route: UUID(), host: UUID(), session: UUID())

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
        var failures = PointerCalibrationStartFailures()
        failures.record(.rejected("already running"), for: context, measuring: true)
        let completed = DeviceRegistry.automaticCalibrationStatus(
            adaptation: ["state": "complete"], startFailure: failures.reason(for: context),
            needsCalibration: false, hasPhysicalIdentity: true)

        XCTAssertEqual(completed?["state"] as? String, "complete")
    }

    func testSuccessfulNoWorkOutcomesClearOldFailureAndHaveDistinctAPIStates() {
        for (outcome, state): (PointerCalibrationAdmission, String) in [
            (.alreadyAbsolute, "already_absolute"), (.reused, "reused"),
        ] {
            var failures = PointerCalibrationStartFailures()
            failures.record(.rejected("temporary failure"), for: context)
            XCTAssertEqual(failures.reason(for: context), "temporary failure")
            failures.record(outcome, for: context)
            XCTAssertNil(failures.reason(for: context))
            XCTAssertEqual(outcome.response(screenID: context.screenID), ["screen": context.screenID, "state": state])
        }
    }

    func testStartFailureDoesNotCarryAcrossCaptureRestartRouteChangeOrNewBluetoothSession() {
        let nextRun = PointerCalibrationStartFailures.Context(screenID: context.screenID,
            source: context.source, run: 2, route: context.route, host: context.host, session: context.session)
        let nextRoute = PointerCalibrationStartFailures.Context(screenID: context.screenID,
            source: context.source, run: context.run, route: UUID(), host: context.host, session: context.session)
        let nextSession = PointerCalibrationStartFailures.Context(screenID: context.screenID,
            source: context.source, run: context.run, route: context.route, host: context.host, session: UUID())
        var failures = PointerCalibrationStartFailures()
        failures.record(.rejected("temporary failure"), for: context)
        for current in [nextRun, nextRoute, nextSession] {
            XCTAssertNil(failures.reason(for: current))
        }
        failures.retain([context.screenID: nextRun])
        XCTAssertNil(failures.reason(for: context))
    }

    func testMissingSessionFailureIsVisibleWhileUnpairedAndClearsOnReconnect() {
        let strings = StringsAPI.zh
        let noSession = context.withSession(host: context.host, session: nil)
        let unpaired = context.withSession(host: nil, session: nil)
        var failures = PointerCalibrationStartFailures()
        failures.record(.rejected(strings.calibrationSessionNotEstablished), for: noSession)
        failures.retain([context.screenID: unpaired])
        XCTAssertEqual(failures.reason(for: unpaired), strings.calibrationSessionNotEstablished)
        XCTAssertNil(failures.reason(for: context))
        XCTAssertNotEqual(strings.calibrationSessionNotEstablished, strings.calibrationSessionChanged)
    }

    func testSessionChangeDuringAdmissionIsReportedOnTheObservedSessionOnly() {
        let replacement = context.withSession(host: context.host, session: UUID())
        let reason = StringsAPI.en.calibrationSessionChanged
        var failures = PointerCalibrationStartFailures()
        failures.record(.rejected(reason), for: replacement)
        let status = DeviceRegistry.automaticCalibrationStatus(adaptation: nil, startFailure: failures.reason(for: replacement),
            needsCalibration: true, hasPhysicalIdentity: true)
        XCTAssertEqual(status?["state"] as? String, "not_started")
        XCTAssertEqual(status?["reason"] as? String, reason)
        XCTAssertNil(failures.reason(for: context))
    }
}
