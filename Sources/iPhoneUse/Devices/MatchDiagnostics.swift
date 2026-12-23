import Foundation

enum MatchDiagnosticsPhase {
    static func classify(
        newMatches: Int, associationPermitted: Bool, screenCount: Int, screensWithFrames: Int,
        connectedHostCount: Int, pointerReadyHostCount: Int, unmatchedScreenCount: Int, unmatchedHostCount: Int,
        probeFailure: String? = nil, probeHitCount: Int = 0, commitRejected: Bool = false
    ) -> String {
        if newMatches > 0 { return "matched" }
        if !associationPermitted { return "waiting_for_display_identity" }
        if screenCount == 0 { return "no_capture_screens" }
        if screensWithFrames == 0 { return "waiting_for_capture_frames" }
        if connectedHostCount == 0 { return "no_connected_bluetooth_hosts" }
        if pointerReadyHostCount == 0 { return "waiting_for_pointer_subscription" }
        if unmatchedScreenCount == 0 || unmatchedHostCount == 0 { return "no_unmatched_pair" }
        if commitRejected || probeHitCount > 0 { return "association_commit_rejected" }
        switch probeFailure {
        case "waiting_for_pointer_subscription": return "waiting_for_pointer_subscription"
        case "waiting_for_fresh_capture_frame": return "waiting_for_fresh_capture_frame"
        case "bluetooth_backpressure": return "waiting_for_bluetooth_drain"
        case "probe_cancelled": return "probe_cancelled"
        case "session_changed": return "bluetooth_session_changed"
        case "probe_unavailable": return "probe_unavailable"
        case "no_unique_trajectory": return "no_unique_motion_trajectory"
        default: return "association_not_added"
        }
    }
}
