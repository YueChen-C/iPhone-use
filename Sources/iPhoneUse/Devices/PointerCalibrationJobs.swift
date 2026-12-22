import Foundation

enum PointerCalibrationMode {
    case automatic, verifyOnly, recalibrate, rediscoveredRelative

    // After explicit rediscovery, an existing curve is a candidate for landing
    // verification, not an admission shortcut. Do not repeat the absolute probe.
    var reusesExisting: Bool { self == .automatic || self == .rediscoveredRelative }
    func verifyExistingCurve(_ curve: RelativePointerCalibration?, size: CGSize) -> Bool {
        if self == .rediscoveredRelative { return curve?.matches(size) == true }
        return reusesExisting
    }
    var savesProfile: Bool { self != .verifyOnly }
    var allowsAutomaticRetry: Bool { self != .recalibrate && self != .rediscoveredRelative }
    // verifyOnly measures the relative route without switching the active mode.
    func probesAbsolute(relativeMatched: Bool) -> Bool {
        self == .recalibrate || (self == .automatic && !relativeMatched)
    }

    /// Resolve cache hits before reserving a job or moving the pointer.
    func cachedAdmission(input: DeviceInput, size: CGSize, provenAbsoluteSize: CGSize?) -> PointerCalibrationAdmission? {
        guard self == .automatic, !input.needsCalibration else { return nil }
        let admission: PointerCalibrationAdmission
        if let curve = input.calibration {
            guard curve.matches(size) else { return nil }
            admission = .reused
        } else {
            guard provenAbsoluteSize == size else { return nil }
            admission = .alreadyAbsolute
        }
        guard input.hasPointerSubscription else {
            return .rejected(StringsAPI.current.calibrationRequiresPointerSubscription)
        }
        return admission
    }

    /// Matching already tested the transport. Only manual rechecks should
    /// repeat an absolute probe after relative motion identified the phone.
    func measure<Profile>(
        relativeMatched: Bool = false, verifyAbsolute: () throws -> Bool,
        measureRelative: () throws -> Profile
    ) throws -> PointerCalibrationMeasurement<Profile> {
        if probesAbsolute(relativeMatched: relativeMatched), try verifyAbsolute() { return .absolute }
        return .measuredRelative(try measureRelative())
    }
}

enum PointerCalibrationMeasurement<Profile> {
    case absolute
    case measuredRelative(Profile)
}

enum PointerRecalibrationResult {
    case absolute, relative
}

/// Publishing a verified profile can replace the screen wrapper without
/// changing the capture selected by the user. Snapshot the run at button press.
struct PointerRecalibrationTarget: Equatable {
    let screenID: String
    let source: UUID
    let run: UInt64
    let association: UUID
    let expectedSize: CGSize?
}

extension ScreenCaptureSession {
    var recalibrationTarget: PointerRecalibrationTarget {
        .init(screenID: id, source: sourceInstanceID, run: captureRun,
            association: associationIdentity, expectedSize: expectedSize)
    }
}

enum PointerRecalibrationPhase {
    case verifyingIdentity, matchingBluetooth, checkingPointer

    func message(_ strings: StringsWorkbench) -> String {
        switch self {
        case .verifyingIdentity: strings.verifyingCalibrationIdentity
        case .matchingBluetooth: strings.bluetoothMatching
        case .checkingPointer: strings.recalibrating
        }
    }
}

enum PointerCalibrationAdmission {
    case started, alreadyAbsolute, reused, rejected(String)

    func response(screenID: String) -> [String: String] {
        switch self {
        case .started: ["screen": screenID, "state": "started"]
        case .alreadyAbsolute: ["screen": screenID, "state": "already_absolute"]
        case .reused: ["screen": screenID, "state": "reused"]
        case .rejected(let reason): ["screen": screenID, "state": "not_started", "reason": reason]
        }
    }
}

/// Admission errors are separate from measurement results and belong only
/// to the capture, route and Bluetooth session that produced them.
struct PointerCalibrationStartFailures {
    struct Context: Equatable {
        let screenID: String
        let source: UUID
        let run: UInt64
        let route: UUID
        let host: UUID?
        let session: UUID?

        func withSession(host: UUID?, session: UUID?) -> Self {
            .init(screenID: screenID, source: source, run: run, route: route,
                host: session == nil ? nil : host, session: session)
        }
    }

    private var failures: [String: (context: Context, reason: String)] = [:]

    mutating func record(_ outcome: PointerCalibrationAdmission, for context: Context, measuring: Bool = false) {
        switch outcome {
        case .rejected(let reason):
            guard !measuring else { return }
            failures[context.screenID] = (context, reason)
        case .started, .alreadyAbsolute, .reused:
            if failures[context.screenID]?.context == context { clear(screenID: context.screenID) }
        }
    }

    func reason(for context: Context) -> String? {
        guard let failure = failures[context.screenID], failure.context == context else { return nil }
        return failure.reason
    }

    mutating func clear(screenID: String) {
        failures[screenID] = nil
    }

    mutating func retain(_ contexts: [String: Context]) {
        failures = failures.filter { contexts[$0.key] == $0.value.context }
    }
}

/// Registry-lock protected bookkeeping. Repeated status/matching refreshes must
/// not launch concurrent measurements or continuously move a failing phone.
struct PointerCalibrationJobs {
    struct Identity: Hashable {
        let screenID: String
        let host: UUID
        let session: UUID
    }

    struct MotionBinding: Equatable {
        let identity: Identity
        let capture: UUID
        let routeGeneration: UUID
        let size: CGSize
    }
    typealias AbsoluteProof = MotionBinding

    /// Inputs for the same physical phone share this gate across cache and route
    /// changes. A successful commit issues a fresh gate for the new profile so
    /// outstanding references to the old curve stay blocked.
    final class CurveVerification {
        private let lock = NSLock()
        private var pending = false

        var isPending: Bool { lock.withLock { pending } }
        fileprivate func require() { lock.withLock { pending = true } }
    }

    private struct RelativeMatch {
        let binding: MotionBinding
        let probedAbsolute: Bool
    }

    private struct Job {
        let identity: Identity
        let allowsAutomaticRetry: Bool
        var running = true
        var measuredCounts = 0
        var failure: String?
        var profile: RelativePointerCalibration?
        var saved = false
        var reused = false
        var rejectedExisting = false
        var attempts = 1
        var nextAttemptAt: TimeInterval = 0
        var userInterrupted = false
    }

    private var jobs: [String: Job] = [:]
    private var attempted: Set<Identity> = []
    private var verified: Set<Identity> = []
    private var absoluteProofs: [String: AbsoluteProof] = [:]
    private var relativeMatches: [String: RelativeMatch] = [:]
    private var curveVerifications: [String: CurveVerification] = [:]

    mutating func curveVerification(for udid: String) -> CurveVerification {
        if let current = curveVerifications[udid] { return current }
        let gate = CurveVerification()
        curveVerifications[udid] = gate
        return gate
    }

    mutating func completeCurveVerification(for udid: String) {
        curveVerifications[udid] = nil
    }

    func usesAbsolute(_ proof: AbsoluteProof) -> Bool {
        absoluteProofs[proof.identity.screenID] == proof
    }

    /// A backend switch can retire the input without replacing the BLE session.
    /// The caller must also check live ownership and the persisted OS/mode.
    func absoluteBeforeRouteChange(_ binding: MotionBinding) -> Bool {
        guard let last = absoluteProofs[binding.identity.screenID] else { return false }
        return last.identity == binding.identity && last.capture == binding.capture
            && last.size == binding.size && last.routeGeneration != binding.routeGeneration
    }

    mutating func recordAbsolute(_ proof: AbsoluteProof) {
        relativeMatches[proof.identity.screenID] = nil
        absoluteProofs[proof.identity.screenID] = proof
    }

    func matchedRelative(_ binding: MotionBinding, requiresSystemVerification: Bool = false) -> Bool {
        guard let match = relativeMatches[binding.identity.screenID], match.binding == binding else { return false }
        // A cached relative-only probe can start before the version read finishes.
        // It proves ownership but cannot stand in for an upgrade's absolute test.
        return !requiresSystemVerification || match.probedAbsolute
    }

    mutating func recordRelative(
        _ binding: MotionBinding, probedAbsolute: Bool = false, rediscoveredProfileID: String? = nil
    ) {
        let id = binding.identity
        // A completed absolute check must not consume the first relative
        // measurement for the same connection. Never reset an active worker
        // or replenish retries on repeated relative matches.
        if absoluteProofs[id.screenID]?.identity == id,
            let previous = jobs[id.screenID], previous.identity == id, !previous.running,
            previous.failure == nil, !previous.rejectedExisting
        {
            jobs[id.screenID] = nil
            attempted.remove(id)
        }
        clearAbsolute(screenID: id.screenID)
        relativeMatches[id.screenID] = RelativeMatch(binding: binding, probedAbsolute: probedAbsolute)
        if let rediscoveredProfileID { curveVerification(for: rediscoveredProfileID).require() }
    }

    mutating func clearAbsolute(screenID: String) {
        absoluteProofs[screenID] = nil
    }

    mutating func begin(
        _ identity: Identity, retry: Bool, mode: PointerCalibrationMode = .automatic,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard jobs[identity.screenID]?.running != true else { return false }
        let previous = jobs[identity.screenID]
        let sameSession = previous?.identity == identity
        if !retry, sameSession {
            guard previous?.allowsAutomaticRetry == true, previous?.failure != nil,
                previous?.userInterrupted != true, (previous?.attempts ?? 0) < 3,
                now >= (previous?.nextAttemptAt ?? 0)
            else { return false }
        } else if !retry, attempted.contains(identity) {
            return false
        }
        attempted.insert(identity)
        let rejected = hasRejectedCalibration(identity)
        jobs[identity.screenID] = Job(
            identity: identity, allowsAutomaticRetry: mode.allowsAutomaticRetry,
            rejectedExisting: rejected,
            attempts: !retry && sameSession ? (previous?.attempts ?? 0) + 1 : 1)
        return true
    }

    mutating func progress(_ identity: Identity, count: Int) {
        guard jobs[identity.screenID]?.identity == identity else { return }
        jobs[identity.screenID]?.measuredCounts = count
    }

    mutating func rejectExisting(_ identity: Identity) {
        guard jobs[identity.screenID]?.identity == identity else { return }
        jobs[identity.screenID]?.rejectedExisting = true
    }

    func hasRejectedCalibration(_ identity: Identity) -> Bool {
        jobs[identity.screenID]?.rejectedExisting == true
    }

    mutating func clearRejection(screenID: String) {
        jobs[screenID]?.rejectedExisting = false
    }

    mutating func finish(
        _ identity: Identity, failure: String?, profile: RelativePointerCalibration? = nil,
        saved: Bool = false, reused: Bool = false, userInterrupted: Bool = false,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard jobs[identity.screenID]?.identity == identity else { return }
        jobs[identity.screenID]?.running = false
        jobs[identity.screenID]?.failure = failure
        jobs[identity.screenID]?.userInterrupted = userInterrupted
        let attempts = jobs[identity.screenID]?.attempts ?? 1
        jobs[identity.screenID]?.nextAttemptAt = now + (attempts == 1 ? 3 : 12)
        jobs[identity.screenID]?.profile = profile
        jobs[identity.screenID]?.saved = saved
        jobs[identity.screenID]?.reused = reused
        if failure == nil, saved || reused {
            absoluteProofs[identity.screenID] = nil
            jobs[identity.screenID]?.rejectedExisting = false
            verified = verified.filter { $0.screenID != identity.screenID }
            verified.insert(identity)
        }
    }

    mutating func invalidate(screenID: String) {
        // Explicit profile reload must not inherit proof for different file contents.
        jobs[screenID] = nil
        absoluteProofs[screenID] = nil
        relativeMatches[screenID] = nil
        attempted = attempted.filter { $0.screenID != screenID }
        verified = verified.filter { $0.screenID != screenID }
    }

    func isVerified(_ identity: Identity) -> Bool {
        verified.contains(identity) && !hasRejectedCalibration(identity)
    }

    func isRunning(screenID: String) -> Bool { jobs[screenID]?.running == true }

    func shouldRetryOnUsableFrame(screenID: String) -> Bool {
        guard let job = jobs[screenID] else { return false }
        return !job.running && job.failure != nil && job.allowsAutomaticRetry
    }

    func status(screenID: String, identity: Identity? = nil) -> [String: Any]? {
        guard let job = jobs[screenID], identity == nil || job.identity == identity else { return nil }
        var result: [String: Any] = [
            "state": job.running ? "measuring" : (job.failure == nil ? "complete" : "unavailable"),
            "measuredCounts": job.measuredCounts,
            "totalCounts": 32,
            "attempts": job.attempts,
            "automaticRetryPending": job.allowsAutomaticRetry && !job.running && job.failure != nil
                && !job.userInterrupted && job.attempts < 3,
            "rejectedExisting": job.rejectedExisting,
        ]
        if let failure = job.failure { result["reason"] = failure }
        if let profile = job.profile {
            result["verified"] = true
            result["saved"] = job.saved
            result["reused"] = job.reused
            result["distances"] = profile.distances
        }
        return result
    }
}
