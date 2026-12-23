import XCTest

@testable import iPhoneUse

final class MatchDiagnosticsTests: XCTestCase {
    private func phase(
        newMatches: Int = 0, permitted: Bool = true, screens: Int = 1, framed: Int = 1,
        hosts: Int = 1, pointerReady: Int = 1, unmatchedScreens: Int = 1, unmatchedHosts: Int = 1,
        probeFailure: String? = nil, probeHits: Int = 0, commitRejected: Bool = false
    ) -> String {
        MatchDiagnosticsPhase.classify(
            newMatches: newMatches, associationPermitted: permitted, screenCount: screens,
            screensWithFrames: framed, connectedHostCount: hosts, pointerReadyHostCount: pointerReady,
            unmatchedScreenCount: unmatchedScreens, unmatchedHostCount: unmatchedHosts,
            probeFailure: probeFailure, probeHitCount: probeHits, commitRejected: commitRejected)
    }

    func testMatchPhasesSeparateCaptureReadinessFromAssociationResult() {
        XCTAssertEqual(phase(permitted: false), "waiting_for_display_identity")
        XCTAssertEqual(phase(screens: 0, framed: 0), "no_capture_screens")
        XCTAssertEqual(phase(framed: 0), "waiting_for_capture_frames")
        XCTAssertEqual(phase(hosts: 0, pointerReady: 0), "no_connected_bluetooth_hosts")
        XCTAssertEqual(phase(pointerReady: 0), "waiting_for_pointer_subscription")
        XCTAssertEqual(phase(probeFailure: "waiting_for_pointer_subscription"), "waiting_for_pointer_subscription")
        XCTAssertEqual(phase(unmatchedScreens: 0), "no_unmatched_pair")
        XCTAssertEqual(phase(unmatchedHosts: 0), "no_unmatched_pair")
        XCTAssertEqual(phase(), "association_not_added")
        XCTAssertEqual(phase(screens: 2, framed: 1), "association_not_added",
            "one healthy screen can be probed while a peer waits for its first frame")
        XCTAssertEqual(phase(probeFailure: "waiting_for_fresh_capture_frame"), "waiting_for_fresh_capture_frame")
        XCTAssertEqual(phase(probeFailure: "bluetooth_backpressure"), "waiting_for_bluetooth_drain")
        XCTAssertEqual(phase(probeFailure: "probe_cancelled"), "probe_cancelled")
        XCTAssertEqual(phase(probeFailure: "session_changed"), "bluetooth_session_changed")
        XCTAssertEqual(phase(probeFailure: "no_unique_trajectory"), "no_unique_motion_trajectory")
        XCTAssertEqual(phase(probeHits: 1), "association_commit_rejected")
        XCTAssertEqual(phase(commitRejected: true), "association_commit_rejected")
        XCTAssertEqual(phase(newMatches: 1), "matched")
    }

    func testFreshFrameAndSessionDiagnosticsHaveLocalizedDistinctReasons() {
        let waiting = phase(probeFailure: "waiting_for_fresh_capture_frame")
        let changed = phase(probeFailure: "session_changed")
        for phase in [waiting, changed] {
            XCTAssertNotEqual(StringsAPI.zh.matchReason(phase), StringsAPI.en.matchReason(phase))
            XCTAssertNotEqual(StringsAPI.zh.matchReason(phase), StringsAPI.zh.matchReason("association_not_added"))
            XCTAssertNotEqual(StringsAPI.en.matchReason(phase), StringsAPI.en.matchReason("association_not_added"))
        }
    }
}
