import XCTest

@testable import iPhoneUse

final class PointerCalibrationJobsTests: XCTestCase {
    func testAutomaticAndManualCalibrationPreferAbsoluteProofAndDoNotFallbackOnInterruption() throws {
        for mode in [PointerCalibrationMode.automatic, .recalibrate] {
            var measurements = 0
            func measure() -> String { measurements += 1; return "measured profile" }

            let absolute = try mode.measure(verifyAbsolute: { true }, measureRelative: measure)
            guard case .absolute = absolute else { return XCTFail("Expected verified absolute mode") }
            XCTAssertEqual(measurements, 0)

            let relative = try mode.measure(verifyAbsolute: { false }, measureRelative: measure)
            guard case .measuredRelative(let profile) = relative else {
                return XCTFail("Expected measurement when there is no reusable curve")
            }
            XCTAssertEqual(profile, "measured profile")
            XCTAssertEqual(measurements, 1)

            XCTAssertThrowsError(try mode.measure(
                verifyAbsolute: { throw DeviceInput.InputError.pairingProbeUnavailable }, measureRelative: measure))
            XCTAssertEqual(measurements, 1)
        }
    }

    func testAutomaticCalibrationDoesNotRepeatDiscoveryAfterRelativeMatch() throws {
        let result = try PointerCalibrationMode.automatic.measure(
            relativeMatched: true, verifyAbsolute: { XCTFail("Already tested during matching"); return false },
            measureRelative: { "verified" })
        guard case .measuredRelative("verified") = result else { return XCTFail("Expected relative verification") }
    }

    func testExplicitRecheckMeasuresWhenAbsoluteFailsEvenWithSavedCurve() throws {
        let result = try PointerCalibrationMode.recalibrate.measure(
            relativeMatched: true, verifyAbsolute: { false }, measureRelative: { "replacement" })
        guard case .measuredRelative(let profile) = result else { return XCTFail("Expected a fresh measurement") }
        XCTAssertEqual(profile, "replacement")
    }

    func testVerifyOnlyKeepsTheRelativeMeasurementPath() throws {
        let result = try PointerCalibrationMode.verifyOnly.measure(
            relativeMatched: true,
            verifyAbsolute: {
                XCTFail("verifyOnly measures the relative pointer without committing a mode change")
                return true
            }, measureRelative: { "measured profile" })
        guard case .measuredRelative(let profile) = result else { return XCTFail("Expected a relative measurement") }
        XCTAssertEqual(profile, "measured profile")
        XCTAssertFalse(PointerCalibrationMode.verifyOnly.savesProfile)
    }

    func testRelativeMotionIsScopedToOneBindingAndReplacedByAbsoluteProof() {
        var jobs = PointerCalibrationJobs()
        let id = PointerCalibrationJobs.Identity(screenID: "phone", host: UUID(), session: UUID())
        let proof = PointerCalibrationJobs.MotionBinding(identity: id, capture: UUID(), routeGeneration: UUID(),
            size: CGSize(width: 750, height: 1334))
        jobs.recordRelative(proof)
        XCTAssertTrue(jobs.matchedRelative(proof))
        for different in [
            PointerCalibrationJobs.Identity(screenID: "other", host: id.host, session: id.session),
            .init(screenID: id.screenID, host: UUID(), session: id.session),
            .init(screenID: id.screenID, host: id.host, session: UUID()),
        ] {
            XCTAssertFalse(jobs.matchedRelative(.init(identity: different, capture: proof.capture,
                routeGeneration: proof.routeGeneration, size: proof.size)))
        }
        XCTAssertFalse(jobs.matchedRelative(.init(identity: id, capture: UUID(),
            routeGeneration: proof.routeGeneration, size: proof.size)))
        XCTAssertFalse(jobs.matchedRelative(.init(identity: id, capture: proof.capture,
            routeGeneration: proof.routeGeneration, size: CGSize(width: 1334, height: 750))))
        XCTAssertFalse(jobs.matchedRelative(.init(identity: id, capture: proof.capture,
            routeGeneration: UUID(), size: proof.size)))
        jobs.recordAbsolute(proof)
        XCTAssertFalse(jobs.matchedRelative(proof))
        XCTAssertTrue(jobs.usesAbsolute(proof))
        jobs.recordRelative(proof)
        XCTAssertFalse(jobs.usesAbsolute(proof))
        jobs.invalidate(screenID: id.screenID)
        XCTAssertFalse(jobs.matchedRelative(proof))
    }

    func testRelativeRematchAfterCompletedAbsoluteJobAllowsOneNewCalibration() {
        var jobs = PointerCalibrationJobs()
        let id = PointerCalibrationJobs.Identity(screenID: "phone", host: UUID(), session: UUID())
        let proof = PointerCalibrationJobs.MotionBinding(identity: id, capture: UUID(), routeGeneration: UUID(),
            size: CGSize(width: 750, height: 1334))
        XCTAssertTrue(jobs.begin(id, retry: true, mode: .recalibrate))
        jobs.recordAbsolute(proof)
        jobs.finish(id, failure: nil)
        jobs.recordRelative(proof)
        XCTAssertFalse(jobs.usesAbsolute(proof))
        XCTAssertTrue(jobs.matchedRelative(proof))
        XCTAssertTrue(jobs.begin(id, retry: false), "A previous absolute success must not suppress a missing curve")
        jobs.recordRelative(proof)
        XCTAssertFalse(jobs.begin(id, retry: false))
        jobs.finish(id, failure: nil, saved: true)
        jobs.recordRelative(proof)
        XCTAssertFalse(jobs.begin(id, retry: false), "Repeated matching must not reset a relative job")
    }

    func testManualFailurePreservesExistingProofAndDoesNotMovePhoneAgainAutomatically() {
        var jobs = PointerCalibrationJobs()
        let id = PointerCalibrationJobs.Identity(screenID: "phone", host: UUID(), session: UUID())
        XCTAssertTrue(jobs.begin(id, retry: false, now: 0))
        jobs.finish(id, failure: nil, reused: true, now: 1)
        XCTAssertTrue(jobs.isVerified(id))
        XCTAssertTrue(jobs.begin(id, retry: true, mode: .recalibrate, now: 2))
        XCTAssertFalse(jobs.begin(id, retry: true, mode: .recalibrate, now: 2))
        jobs.finish(id, failure: "interrupted", now: 3)
        XCTAssertTrue(jobs.isVerified(id))
        XCTAssertFalse(jobs.shouldRetryOnUsableFrame(screenID: id.screenID))
        XCTAssertEqual(jobs.status(screenID: id.screenID)?["automaticRetryPending"] as? Bool, false)
        XCTAssertFalse(jobs.begin(id, retry: false, now: 100))
        XCTAssertTrue(jobs.begin(id, retry: true, mode: .recalibrate, now: 101))
    }

    func testAbsoluteProofIsScopedToTheExactLiveBindingAndClearedOnReload() {
        var jobs = PointerCalibrationJobs()
        let id = PointerCalibrationJobs.Identity(screenID: "phone", host: UUID(), session: UUID())
        let capture = UUID(), route = UUID(), size = CGSize(width: 750, height: 1334)
        let proof = PointerCalibrationJobs.AbsoluteProof(identity: id, capture: capture, routeGeneration: route, size: size)
        jobs.recordAbsolute(proof)
        XCTAssertTrue(jobs.usesAbsolute(proof))
        XCTAssertTrue(jobs.absoluteBeforeRouteChange(.init(identity: id, capture: capture, routeGeneration: UUID(), size: size)))
        XCTAssertFalse(jobs.absoluteBeforeRouteChange(.init(identity: id, capture: UUID(), routeGeneration: UUID(), size: size)))
        XCTAssertFalse(jobs.usesAbsolute(.init(identity: id, capture: UUID(), routeGeneration: route, size: size)))
        XCTAssertFalse(jobs.usesAbsolute(.init(identity: id, capture: capture, routeGeneration: UUID(), size: size)))
        XCTAssertFalse(jobs.usesAbsolute(.init(
            identity: id, capture: capture, routeGeneration: route, size: CGSize(width: 1334, height: 750))))
        let reconnected = PointerCalibrationJobs.Identity(screenID: id.screenID, host: id.host, session: UUID())
        XCTAssertFalse(jobs.absoluteBeforeRouteChange(.init(identity: reconnected, capture: capture, routeGeneration: UUID(), size: size)))
        XCTAssertFalse(jobs.usesAbsolute(.init(identity: reconnected, capture: capture, routeGeneration: route, size: size)))
        jobs.invalidate(screenID: id.screenID)
        XCTAssertFalse(jobs.usesAbsolute(proof))
    }

    func testForegroundTakeoverStopsAutomaticRetriesUntilExplicitRetryOrNewSession() {
        var jobs = PointerCalibrationJobs()
        let id = PointerCalibrationJobs.Identity(screenID: "phone", host: UUID(), session: UUID())
        XCTAssertTrue(jobs.begin(id, retry: false, now: 0))
        jobs.finish(id, failure: "interrupted", userInterrupted: true, now: 1)
        XCTAssertFalse(jobs.status(screenID: "phone")?["automaticRetryPending"] as? Bool ?? true)
        for now in [4.0, 17.0, 1000.0] {
            XCTAssertFalse(jobs.begin(id, retry: false, now: now), "background work must not fight the user")
        }
        XCTAssertTrue(jobs.begin(id, retry: true, now: 1001))
        jobs.finish(id, failure: "interrupted", userInterrupted: true, now: 1002)
        let reconnect = PointerCalibrationJobs.Identity(screenID: id.screenID, host: id.host, session: UUID())
        XCTAssertTrue(jobs.begin(reconnect, retry: false, now: 1003))
    }

    func testOnlyOneAttemptPerSessionUntilExplicitRetryOrReconnect() {
        var jobs = PointerCalibrationJobs()
        let identity = PointerCalibrationJobs.Identity(screenID: "phone", host: UUID(), session: UUID())
        XCTAssertTrue(jobs.begin(identity, retry: false))
        XCTAssertFalse(jobs.begin(identity, retry: true))
        jobs.progress(identity, count: 7)
        XCTAssertEqual(jobs.status(screenID: "phone")?["measuredCounts"] as? Int, 7)
        jobs.finish(identity, failure: "moving screen")
        XCTAssertFalse(jobs.begin(identity, retry: false))
        XCTAssertEqual(jobs.status(screenID: "phone")?["state"] as? String, "unavailable")
        XCTAssertTrue(jobs.begin(identity, retry: true))
        jobs.finish(identity, failure: nil)
        let newSession = PointerCalibrationJobs.Identity(screenID: "phone", host: identity.host, session: UUID())
        XCTAssertTrue(jobs.begin(newSession, retry: false))
        jobs.finish(identity, failure: "stale worker")
        XCTAssertTrue(jobs.isRunning(screenID: "phone"))
    }

    func testTransientFailuresRetryWithBackoffAndStopAfterThreeAttempts() {
        var jobs = PointerCalibrationJobs()
        let id = PointerCalibrationJobs.Identity(screenID: "phone", host: UUID(), session: UUID())
        XCTAssertFalse(jobs.isVerified(id))
        XCTAssertTrue(jobs.begin(id, retry: false, now: 0))
        jobs.finish(id, failure: "animation", now: 1)
        XCTAssertFalse(jobs.isVerified(id))
        XCTAssertFalse(jobs.begin(id, retry: false, now: 3))
        XCTAssertTrue(jobs.begin(id, retry: false, now: 4))
        jobs.finish(id, failure: "animation", now: 5)
        XCTAssertFalse(jobs.begin(id, retry: false, now: 16))
        XCTAssertTrue(jobs.begin(id, retry: false, now: 17))
        jobs.finish(id, failure: "animation", now: 18)
        XCTAssertFalse(jobs.begin(id, retry: false, now: 100))
        XCTAssertTrue(jobs.begin(id, retry: true, now: 100))
        jobs.finish(id, failure: nil, reused: true, now: 101)
        XCTAssertTrue(jobs.isVerified(id))
        XCTAssertFalse(jobs.begin(id, retry: false, now: 200))
        // A read-only diagnostic must not revoke a curve already verified in this session.
        XCTAssertTrue(jobs.begin(id, retry: true, now: 201))
        jobs.finish(id, failure: nil, now: 202)
        XCTAssertTrue(jobs.isVerified(id))
        let reconnect = PointerCalibrationJobs.Identity(screenID: id.screenID, host: id.host, session: UUID())
        XCTAssertFalse(jobs.isVerified(reconnect))
    }

    func testExplicitReloadCannotInheritVerificationForDifferentProfileContents() {
        var jobs = PointerCalibrationJobs()
        let id = PointerCalibrationJobs.Identity(screenID: "phone", host: UUID(), session: UUID())
        XCTAssertTrue(jobs.begin(id, retry: false))
        jobs.finish(id, failure: nil, reused: true)
        XCTAssertTrue(jobs.isVerified(id))
        jobs.invalidate(screenID: id.screenID)
        XCTAssertFalse(jobs.isVerified(id))
        XCTAssertTrue(jobs.begin(id, retry: false))
    }

    func testMeasuredMismatchSurvivesReconnectUntilSuccessfulReplacement() {
        var jobs = PointerCalibrationJobs()
        let id = PointerCalibrationJobs.Identity(screenID: "phone", host: UUID(), session: UUID())
        XCTAssertTrue(jobs.begin(id, retry: false))
        jobs.rejectExisting(id)
        jobs.finish(id, failure: "replacement interrupted")
        let reconnect = PointerCalibrationJobs.Identity(screenID: id.screenID, host: id.host, session: UUID())
        XCTAssertTrue(jobs.hasRejectedCalibration(reconnect))
        XCTAssertTrue(jobs.begin(reconnect, retry: false))
        jobs.finish(reconnect, failure: nil, saved: true)
        XCTAssertFalse(jobs.hasRejectedCalibration(reconnect))
    }

    func testTwoPhonesCanAdaptIndependently() {
        var jobs = PointerCalibrationJobs()
        let a = PointerCalibrationJobs.Identity(screenID: "a", host: UUID(), session: UUID())
        let b = PointerCalibrationJobs.Identity(screenID: "b", host: UUID(), session: UUID())
        XCTAssertTrue(jobs.begin(a, retry: false))
        XCTAssertTrue(jobs.begin(b, retry: false))
        jobs.finish(a, failure: nil)
        XCTAssertFalse(jobs.isRunning(screenID: "a"))
        XCTAssertTrue(jobs.isRunning(screenID: "b"))
        jobs.rejectExisting(b)
        jobs.finish(b, failure: "interrupted")
        XCTAssertTrue(jobs.hasRejectedCalibration(b))
        XCTAssertFalse(jobs.hasRejectedCalibration(a))
        XCTAssertTrue(jobs.begin(b, retry: true))
        XCTAssertTrue(jobs.hasRejectedCalibration(b))
        jobs.finish(b, failure: nil, saved: true)
        XCTAssertFalse(jobs.hasRejectedCalibration(b))
    }
}
