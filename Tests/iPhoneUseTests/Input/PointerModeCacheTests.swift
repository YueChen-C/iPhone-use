import XCTest
@testable import iPhoneUse

final class PointerModeCacheTests: XCTestCase {
    private let phone = "00008101-0018242C3400001E"
    private let other = "00008101-0018242C3400001F"
    private let original = IOSSystemVersion(version: "15.4", build: "19E241")
    private let updated = IOSSystemVersion(version: "15.4.1", build: "19E258")
    private let size = CGSize(width: 750, height: 1334)
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    private func curve(host: UUID = UUID(), gain: Double = 20) -> RelativePointerCalibration {
        .init(host: host, screenWidth: 750, screenHeight: 1334, reportInterval: 0.03,
              distances: [0, 1, 3, 8, gain], screenID: phone)
    }

    func testLegacyRelativeSurvivesNewHostUntilExplicitAbsoluteSuccess() throws {
        let template = RelativePointerCalibration.screenFileURL(screenID: phone, directory: directory)
        try FileManager.default.createDirectory(at: template.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = try JSONEncoder().encode(curve())
        try bytes.write(to: template)
        let newHost = UUID()
        let profile = try XCTUnwrap(RelativePointerCalibration.loadMatchingScreen(
            host: newHost, screenSize: size, screenID: phone, directory: directory))
        XCTAssertEqual(profile.host, newHost)
        XCTAssertEqual(PointerModeCache.decision(record: nil, system: original, usableCurve: profile.matches(size)), .relative)
        try PointerModeCache.adoptRelative(udid: phone, system: original, directory: directory)
        XCTAssertEqual(PointerModeCache.load(udid: phone, directory: directory)?.mode, .relative)
        try PointerModeCache.save(.absolute, udid: phone.lowercased(), system: original, directory: directory)
        try PointerModeCache.adoptRelative(udid: phone, system: original, directory: directory)
        let loaded = PointerModeCache.load(udid: phone.replacingOccurrences(of: "-", with: ""), directory: directory)
        XCTAssertEqual(PointerModeCache.decision(record: loaded, system: original, usableCurve: true), .absolute)
        XCTAssertEqual(try Data(contentsOf: template), bytes)
        try profile.saveVerified(directory: directory, system: original)
        XCTAssertEqual(PointerModeCache.load(udid: phone, directory: directory)?.mode, .relative)
    }

    private var systemChanges: [IOSSystemVersion] {
        [updated, .init(version: original.version, build: "19E242"), .init(version: "26.0", build: nil)]
    }

    func testAbsoluteModeSurvivesSystemChangesEvenWithAnOldRelativeCurve() throws {
        try PointerModeCache.save(.absolute, udid: phone, system: original, directory: directory)
        for system in systemChanges {
            for usableCurve in [false, true] {
                let decision = PointerModeCache.decision(record: .load(udid: phone, directory: directory),
                    system: system, usableCurve: usableCurve)
                XCTAssertEqual(decision, .absolute)
                XCTAssertFalse(decision.probes(reports: [.absolutePointer, .relativeMouse]).relative)
                XCTAssertFalse(decision.probes(reports: [.relativeMouse]).relative)
            }
        }
    }

    func testRelativeModeNeedsOneSuccessfulVerificationAfterSystemChange() throws {
        for system in systemChanges {
            try PointerModeCache.save(.relative, udid: phone, system: original, directory: directory)
            func decision() -> PointerModeCache.Decision {
                PointerModeCache.decision(record: .load(udid: phone, directory: directory), system: system, usableCurve: true)
            }
            XCTAssertEqual(decision(), .systemChanged)
            XCTAssertTrue(decision().probes(reports: [.absolutePointer, .relativeMouse]).absolute)
            try PointerModeCache.adoptRelative(udid: phone, system: system, directory: directory)
            XCTAssertEqual(decision(), .systemChanged, "Matching alone did not check gain")
            try PointerModeCache.save(.relative, udid: phone, system: system, directory: directory)
            XCTAssertEqual(decision(), .relative)
            XCTAssertFalse(decision().probes(reports: [.absolutePointer, .relativeMouse]).absolute)
        }
    }

    func testRelativePhoneThatGainsAbsoluteSupportSkipsLaterUpgradeChecks() throws {
        try curve().saveVerified(directory: directory, system: original)
        let previous = PointerModeCache.load(udid: phone, directory: directory)
        XCTAssertEqual(PointerModeCache.decision(record: previous, system: updated, usableCurve: true), .systemChanged)
        try PointerModeCache.save(.absolute, udid: phone, system: updated, directory: directory)
        let next = IOSSystemVersion(version: "26.0", build: nil)
        try PointerModeCache.adoptRelative(udid: phone, system: next, directory: directory)
        let promoted = PointerModeCache.load(udid: phone, directory: directory)
        XCTAssertEqual(PointerModeCache.decision(record: promoted, system: next, usableCurve: true), .absolute)
    }

    func testAbsoluteSuccessDoesNotVerifyBackupCurveOnNewOS() throws {
        let host = UUID()
        for system in systemChanges {
            try curve(host: host).saveVerified(directory: directory, system: original)
            try PointerModeCache.save(.absolute, udid: phone, system: system, directory: directory)
            try PointerModeCache.adoptRelative(udid: phone, system: system, directory: directory)
            let record = PointerModeCache.load(udid: phone, directory: directory)
            XCTAssertEqual(PointerModeCache.decision(record: record, system: system, usableCurve: true), .absolute)
            func fallback() -> DeviceInput {
                let profile = DeviceRegistry.PointerProfile(host: host, udid: phone, size: size,
                    liveAbsoluteSize: nil, returningToBLE: false, inspection: .finished(system), directory: directory)
                return DeviceInput(host: host, session: UUID(), calibration: profile.calibration,
                    requiresSystemVerification: profile.requiresSystemVerification, screenSize: { self.size },
                    sleep: { _ in }, reportSender: { _, _ in }, reportReadiness: { id, _, _ in id == .relativeMouse })
            }
            let before = fallback()
            XCTAssertNotNil(before.calibration, "Retain the old curve for landing checks")
            XCTAssertFalse(before.isPointerReady)
            XCTAssertThrowsError(try before.tap(x: 0.5, y: 0.5))
            XCTAssertNil(PointerCalibrationMode.automatic.cachedAdmission(input: before, size: size, provenAbsoluteSize: nil))
            try PointerModeCache.save(.relative, udid: phone, system: system, directory: directory)
            let after = fallback()
            XCTAssertTrue(after.isPointerReady)
            XCTAssertEqual(PointerCalibrationMode.automatic.cachedAdmission(input: after, size: size,
                provenAbsoluteSize: nil)?.response(screenID: phone)["state"], "reused")
        }
    }

    func testPendingInspectionBlocksRelativeInputAndAdmissionUntilItFinishes() throws {
        let host = UUID(), session = UUID()
        try curve(host: host).saveVerified(directory: directory, system: original)
        var reports: [ReportID] = []
        var presses = 0
        func snapshot(_ inspection: USBInputController.PointerSystem) -> (DeviceRegistry.PointerProfile, DeviceInput) {
            let profile = DeviceRegistry.PointerProfile(host: host, udid: phone, size: size,
                liveAbsoluteSize: nil, returningToBLE: false, inspection: inspection, directory: directory)
            let input = DeviceInput(host: host, session: session, calibration: profile.calibration,
                calibrationRequired: profile.calibrationRequired, requiresSystemVerification: profile.requiresSystemVerification,
                screenSize: { self.size }, sleep: { _ in }, reportSender: { id, bytes in
                    reports.append(id)
                    if id == .relativeMouse && bytes.first == 1 { presses += 1 }
                },
                reportReadiness: { _, _, _ in true })
            return (profile, input)
        }
        let (checking, blocked) = snapshot(.checking)
        XCTAssertFalse(blocked.isPointerReady)
        XCTAssertThrowsError(try blocked.tap(x: 0.3, y: 0.5))
        for mode in [PointerCalibrationMode.automatic, .verifyOnly, .recalibrate] {
            let response = checking.admission(mode, input: blocked, size: size)?.response(screenID: phone)
            XCTAssertEqual(response?["state"], "not_started")
            XCTAssertEqual(response?["reason"], StringsAPI.current.calibrationCheckingSystem)
        }
        let capture = NSObject(), now = Date()
        func connection(_ profile: DeviceRegistry.PointerProfile) -> ControlDeviceBinding.Connection {
            .init(deviceID: phone, captureID: ObjectIdentifier(capture), host: host, session: session,
                profileID: phone, inspection: profile.inspection)
        }
        for version in [original, updated, nil] {
            var window = ControlDeviceBinding(deviceID: phone)
            window.start()
            XCTAssertTrue(window.observe(connection(checking)))
            let initial = try XCTUnwrap(window.beginInputRequest(at: now))
            XCTAssertTrue(window.finishInputRequest(initial, host: host, session: session, isCurrentSession: true))
            XCTAssertThrowsError(try blocked.tap(x: 0.3, y: 0.5))
            let (finished, input) = snapshot(.finished(version))
            XCTAssertFalse(blocked.isRetired)
            XCTAssertTrue(window.observe(connection(finished)))
            let refresh = try XCTUnwrap(window.beginInputRequest(at: now))
            XCTAssertTrue(window.finishInputRequest(refresh, host: host, session: session, isCurrentSession: true))
            XCTAssertFalse(window.observe(connection(finished)))
            XCTAssertNotEqual(finished.inspection, checking.inspection)
            XCTAssertEqual(input.isPointerReady, version != updated)
            let response = finished.admission(.automatic, input: input, size: size)?.response(screenID: phone)
            XCTAssertEqual(response?["state"], version == updated ? nil : "reused")
            XCTAssertFalse(blocked.isPointerReady, "An old window reference must not become ready")
            XCTAssertTrue(reports.isEmpty, "No input may be replayed when the inspection finishes")
            if version == updated {
                XCTAssertThrowsError(try input.tap(x: 0.5, y: 0.5))
                XCTAssertTrue(reports.isEmpty)
            } else {
                try input.tap(x: 0.5, y: 0.5)
                XCTAssertEqual(presses, 1, "Only the fresh click may be sent")
            }
            reports.removeAll()
            presses = 0
        }
    }

    func testLegacyAbsoluteRecordCannotVouchForAnUndatedBackupCurve() throws {
        let host = UUID()
        try curve(host: host).saveVerified(directory: directory, system: original)
        let url = PointerModeCache.fileURL(udid: phone, directory: directory)
        let legacy: [String: Any] = ["schema": 1, "udid": phone, "mode": "absolute",
            "system": ["version": updated.version, "build": updated.build!]]
        try JSONSerialization.data(withJSONObject: legacy).write(to: url)
        let record = try XCTUnwrap(PointerModeCache.load(udid: phone, directory: directory))
        XCTAssertEqual(PointerModeCache.decision(record: record, system: updated, usableCurve: true), .absolute)
        let backup = DeviceRegistry.PointerProfile(host: host, udid: phone, size: size,
            liveAbsoluteSize: nil, returningToBLE: false, inspection: .finished(updated), directory: directory)
        XCTAssertTrue(backup.requiresSystemVerification)
        for inspection in [USBInputController.PointerSystem.checking, .finished(updated)] {
            let absolute = DeviceRegistry.PointerProfile(host: host, udid: phone, size: size,
                liveAbsoluteSize: size, returningToBLE: false, inspection: inspection, directory: directory)
            let input = DeviceInput(host: host, session: UUID(), reportReadiness: { _, _, _ in true })
            XCTAssertFalse(absolute.requiresSystemVerification)
            XCTAssertNil(absolute.calibration)
            XCTAssertEqual(absolute.admission(.automatic, input: input, size: size)?.response(screenID: phone)["state"],
                "already_absolute")
        }
    }

    func testUnknownVersionDoesNotEraseLastKnownSystemOrInventAnUpgrade() throws {
        try PointerModeCache.save(.absolute, udid: phone, system: original, directory: directory)
        for system in [nil, IOSSystemVersion(version: original.version, build: nil)] {
            try PointerModeCache.save(.absolute, udid: phone, system: system, directory: directory)
            let record = PointerModeCache.load(udid: phone, directory: directory)
            XCTAssertEqual(record?.system, original)
            XCTAssertEqual(PointerModeCache.decision(record: record, system: system, usableCurve: true), .absolute)
        }
    }

    func testNoCrossPhoneReuseOrTrustInMalformedCacheOrMissingCurve() throws {
        XCTAssertThrowsError(try PointerModeCache.save(.absolute, udid: UUID().uuidString, system: original, directory: directory))
        try PointerModeCache.save(.absolute, udid: phone, system: original, directory: directory)
        let source = PointerModeCache.fileURL(udid: phone, directory: directory)
        let destination = PointerModeCache.fileURL(udid: other, directory: directory)
        try FileManager.default.copyItem(at: source, to: destination)
        XCTAssertNil(PointerModeCache.load(udid: other, directory: directory))
        try Data("{".utf8).write(to: destination)
        XCTAssertNil(PointerModeCache.load(udid: other, directory: directory))
        try PointerModeCache.save(.relative, udid: other, system: original, directory: directory)
        let otherRecord = PointerModeCache.load(udid: other, directory: directory)
        XCTAssertEqual(PointerModeCache.decision(record: otherRecord, system: original, usableCurve: false), .discover)
        XCTAssertEqual(PointerModeCache.load(udid: phone, directory: directory)?.mode, .absolute)
    }

    func testModeChangeInvalidatesMeasurementAndModeWriteFailureRollsBackCurve() throws {
        let profile = curve()
        try profile.saveVerified(directory: directory, system: original)
        let snapshot = try RelativePointerCalibration.storageSnapshot(host: profile.host, screenID: phone, directory: directory)
        try PointerModeCache.save(.absolute, udid: phone, system: original, directory: directory)
        let replacement = curve(host: profile.host, gain: 25)
        XCTAssertThrowsError(try replacement.saveVerified(directory: directory, ifUnchanged: snapshot, system: updated))
        let url = PointerModeCache.fileURL(udid: phone, directory: directory)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        XCTAssertThrowsError(try replacement.saveVerified(directory: directory, system: updated))
        XCTAssertEqual(RelativePointerCalibration.loadMatchingScreen(host: profile.host, screenSize: size,
            screenID: phone, directory: directory), profile)
        let copy = directory.appendingPathComponent(profile.host.uuidString + ".json")
        XCTAssertEqual(try JSONDecoder().decode(RelativePointerCalibration.self, from: Data(contentsOf: copy)), profile)
    }

    func testCacheHitsBypassJobsAndOldOSCurveCannotSendCoordinates() throws {
        var reports: [ReportID] = []
        let profile = curve()
        for curve in [profile, nil] {
            for changed in [false, true] {
                let input = DeviceInput(host: profile.host, session: UUID(), calibration: curve,
                    requiresSystemVerification: changed, screenSize: { self.size }, sleep: { _ in },
                    reportSender: { id, _ in reports.append(id) }, reportReadiness: { _, _, _ in true })
                let admission = PointerCalibrationMode.automatic.cachedAdmission(
                    input: input, size: size, provenAbsoluteSize: curve == nil ? size : nil)
                XCTAssertNil(PointerCalibrationMode.recalibrate.cachedAdmission(
                    input: input, size: size, provenAbsoluteSize: curve == nil ? size : nil))
                XCTAssertNil(PointerCalibrationMode.verifyOnly.cachedAdmission(
                    input: input, size: size, provenAbsoluteSize: curve == nil ? size : nil))
                if changed {
                    XCTAssertNil(admission)
                    XCTAssertFalse(input.isPointerReady)
                    XCTAssertThrowsError(try input.move(x: 0.3, y: 0.7))
                } else {
                    XCTAssertEqual(admission?.response(screenID: phone)["state"], curve == nil ? "already_absolute" : "reused")
                    XCTAssertTrue(input.isPointerReady)
                }
            }
        }
        XCTAssertTrue(reports.isEmpty)
    }

    func testRelativeMatchSurvivesLateUSBIdentityWithoutARequirementFile() throws {
        let host = UUID(), session = UUID()
        let id = PointerCalibrationJobs.Identity(screenID: UUID().uuidString, host: host, session: session)
        let binding = PointerCalibrationJobs.MotionBinding(identity: id, capture: UUID(), routeGeneration: UUID(), size: size)
        var jobs = PointerCalibrationJobs()
        jobs.recordRelative(binding)
        func profile(_ udid: String?) -> DeviceRegistry.PointerProfile {
            .init(host: host, udid: udid, size: size, liveAbsoluteSize: jobs.usesAbsolute(binding) ? size : nil,
                returningToBLE: false, inspection: .finished(original), directory: directory)
        }
        XCTAssertTrue(profile(nil).physicalIdentityUnresolved)
        XCTAssertFalse(RelativePointerCalibration.requiresCalibration(host: host, screenID: phone, directory: directory))
        for hasCurve in [false, true] {
            if hasCurve { try curve(host: host).saveVerified(directory: directory, system: original) }
            let resolved = profile(phone)
            XCTAssertFalse(resolved.physicalIdentityUnresolved)
            XCTAssertNil(resolved.provenAbsoluteSize)
            let input = DeviceInput(host: host, session: session, calibration: resolved.calibration,
                calibrationRequired: resolved.calibrationRequired, screenSize: { self.size },
                reportSender: { _, _ in XCTFail("Uncalibrated input must not send coordinates") },
                reportReadiness: { _, _, _ in true })
            let admission = PointerCalibrationMode.automatic.cachedAdmission(
                input: input, size: size, provenAbsoluteSize: resolved.provenAbsoluteSize)
            XCTAssertEqual(input.isPointerReady, hasCurve)
            if hasCurve {
                XCTAssertEqual(admission?.response(screenID: id.screenID)["state"], "reused")
            } else {
                XCTAssertNil(admission)
                let status = try XCTUnwrap(input.pointerStatus["calibration"] as? [String: Any])
                XCTAssertEqual(status["sessionVerified"] as? Bool, false)
                XCTAssertThrowsError(try input.tap(x: 0.5, y: 0.5))
                XCTAssertTrue(jobs.begin(id, retry: false))
                let result = try PointerCalibrationMode.automatic.measure(
                    relativeMatched: jobs.matchedRelative(binding),
                    verifyAbsolute: { XCTFail("Should not repeat discovery"); return true },
                    measureRelative: { "measured" })
                guard case .measuredRelative("measured") = result else { return XCTFail("Expected relative calibration") }
                jobs.finish(id, failure: nil, saved: true)
            }
        }
    }

    func testAbsoluteAdmissionRequiresProofForCurrentSizeOrVerifiedReturnToBLE() throws {
        let host = UUID()
        try PointerModeCache.save(.absolute, udid: phone, system: original, directory: directory)
        let input = DeviceInput(host: host, session: UUID(), reportReadiness: { _, _, _ in true })
        func admission(_ proof: CGSize?) -> String? {
            PointerCalibrationMode.automatic.cachedAdmission(input: input, size: size, provenAbsoluteSize: proof)?
                .response(screenID: phone)["state"]
        }
        XCTAssertNil(admission(nil))
        XCTAssertNil(admission(CGSize(width: 1334, height: 750)))
        for returning in [false, true] {
            let profile = DeviceRegistry.PointerProfile(host: host, udid: phone, size: size, liveAbsoluteSize: nil,
                returningToBLE: returning, inspection: .finished(updated), directory: directory)
            XCTAssertEqual(profile.calibrationRequired, !returning)
            XCTAssertEqual(admission(profile.provenAbsoluteSize), returning ? "already_absolute" : nil)
        }
    }

    func testExplicitRediscoveryCanRecoverFromAbsoluteWithBothReportsSubscribed() throws {
        let intent = BluetoothMatchRetry.Intent.rediscover
        XCTAssertFalse(intent.acceptsExistingAssociation)
        XCTAssertTrue(BluetoothMatchRetry.Intent.retry.acceptsExistingAssociation)
        let reports: Set<ReportID> = [.absolutePointer, .relativeMouse]
        let cached = PointerModeCache.Decision.absolute
        XCTAssertFalse(BluetoothMatchRetry.Intent.retry.probeDecision(cached: cached).probes(reports: reports, force: true).relative)
        func unexpectedCacheRead() -> PointerModeCache.Decision {
            XCTFail("Explicit rediscovery must not load a saved mode")
            return cached
        }
        let probes = intent.probeDecision(cached: unexpectedCacheRead()).probes(reports: reports)
        XCTAssertTrue(probes.absolute && probes.relative)
        let profile = curve()
        let input = DeviceInput(host: profile.host, session: UUID(), calibration: profile,
            screenSize: { self.size }, reportReadiness: { report, _, _ in reports.contains(report) })
        let mode = PointerCalibrationMode.rediscoveredRelative
        XCTAssertNil(mode.cachedAdmission(input: input, size: size, provenAbsoluteSize: nil))
        XCTAssertTrue(mode.reusesExisting && mode.savesProfile)
        XCTAssertTrue(mode.verifyExistingCurve(profile, size: size))
        XCTAssertFalse(mode.verifyExistingCurve(profile, size: CGSize(width: 1334, height: 750)))
        XCTAssertFalse(mode.verifyExistingCurve(nil, size: size))
        XCTAssertFalse(mode.allowsAutomaticRetry)
        let result = try mode.measure(relativeMatched: true, verifyAbsolute: {
            XCTFail("Discovery already checked absolute targets")
            return true
        }, measureRelative: { "verified" })
        guard case .measuredRelative("verified") = result else { return XCTFail("Expected landing verification") }
    }

    func testRediscoveredSameSystemBackupStaysBlockedAcrossInputRebuildAndInterruptedRetry() throws {
        let profile = curve()
        try profile.saveVerified(directory: directory, system: original)
        try PointerModeCache.save(.absolute, udid: phone, system: original, directory: directory)
        let backup = DeviceRegistry.PointerProfile(host: profile.host, udid: phone, size: size,
            liveAbsoluteSize: nil, returningToBLE: false, inspection: .finished(original), directory: directory)
        XCTAssertFalse(backup.requiresSystemVerification)
        let id = PointerCalibrationJobs.Identity(screenID: UUID().uuidString, host: profile.host, session: UUID())
        let binding = PointerCalibrationJobs.MotionBinding(identity: id, capture: UUID(), routeGeneration: UUID(), size: size)
        var jobs = PointerCalibrationJobs()
        var reports: [[UInt8]] = []
        func makeInput() -> DeviceInput {
            DeviceInput(host: id.host, session: id.session, calibration: backup.calibration,
                requiresSystemVerification: backup.requiresSystemVerification,
                curveVerification: jobs.curveVerification(for: phone), screenSize: { self.size },
                sleep: { _ in }, reportSender: { _, bytes in reports.append(bytes) }, reportReadiness: { _, _, _ in true })
        }
        func assertBlocked(_ input: DeviceInput) throws {
            XCTAssertFalse(input.isPointerReady)
            XCTAssertFalse(input.hasRejectedCalibration, "Waiting for proof is not a mismatch")
            XCTAssertThrowsError(try input.tap(x: 0.3, y: 0.5))
            XCTAssertNil(backup.admission(.automatic, input: input, size: size))
            let status = try XCTUnwrap(input.pointerStatus["calibration"] as? [String: Any])
            XCTAssertEqual(status["awaitingCurveVerification"] as? Bool, true)
            XCTAssertEqual(status["sessionVerified"] as? Bool, false)
            XCTAssertTrue(reports.isEmpty)
        }

        let existing = makeInput()
        XCTAssertTrue(existing.isPointerReady)
        jobs.recordRelative(binding, probedAbsolute: true, rediscoveredProfileID: phone)
        try assertBlocked(existing)
        XCTAssertFalse(jobs.curveVerification(for: other).isPending)
        XCTAssertTrue(jobs.begin(id, retry: true, mode: .rediscoveredRelative))
        let rebuilt = makeInput()
        try assertBlocked(rebuilt)
        jobs.finish(id, failure: "backend switched", userInterrupted: true)
        XCTAssertFalse(jobs.begin(id, retry: false))
        try assertBlocked(makeInput())
        XCTAssertEqual(PointerModeCache.load(udid: phone, directory: directory)?.mode, .absolute)

        XCTAssertTrue(jobs.begin(id, retry: true))
        jobs.completeCurveVerification(for: phone)
        jobs.finish(id, failure: nil, reused: true)
        try assertBlocked(rebuilt)
        let verified = makeInput()
        XCTAssertTrue(verified.isPointerReady)
        XCTAssertTrue(reports.isEmpty)
        try verified.tap(x: 0.3, y: 0.5)
        XCTAssertEqual(reports.filter { $0.first == 1 }.count, 1)
    }

    func testManualRelativeMatchDuringInspectionCannotSkipAbsoluteCheckAfterUpgrade() throws {
        let profile = curve()
        try profile.saveVerified(directory: directory, system: original)
        let record = try XCTUnwrap(PointerModeCache.load(udid: phone, directory: directory))
        let id = PointerCalibrationJobs.Identity(screenID: phone, host: profile.host, session: UUID())
        let binding = PointerCalibrationJobs.MotionBinding(identity: id, capture: UUID(), routeGeneration: UUID(), size: size)
        let reports: Set<ReportID> = [.absolutePointer, .relativeMouse]
        let upgraded = DeviceRegistry.PointerProfile(host: id.host, udid: phone, size: size,
            liveAbsoluteSize: nil, returningToBLE: false, inspection: .finished(updated), directory: directory)
        XCTAssertTrue(upgraded.requiresSystemVerification)

        for inspection in [USBInputController.PointerSystem.checking, .finished(updated)] {
            let decision = BluetoothMatchRetry.Intent.retry.probeDecision(cached:
                PointerModeCache.decision(record: record, system: inspection.version, usableCurve: true))
            let probes = decision.probes(reports: reports)
            XCTAssertTrue(probes.relative)
            XCTAssertEqual(probes.absolute, !inspection.pending)
            var jobs = PointerCalibrationJobs()
            jobs.recordRelative(binding, probedAbsolute: probes.absolute)
            XCTAssertTrue(jobs.matchedRelative(binding), "Motion still proves ownership")
            let matched = jobs.matchedRelative(binding, requiresSystemVerification: upgraded.requiresSystemVerification)
            var absoluteChecks = probes.absolute ? 1 : 0
            let result = try PointerCalibrationMode.automatic.measure(relativeMatched: matched,
                verifyAbsolute: { absoluteChecks += 1; return true }, measureRelative: { "verified" })
            XCTAssertEqual(absoluteChecks, 1)
            switch result {
            case .absolute: XCTAssertTrue(inspection.pending)
            case .measuredRelative: XCTAssertFalse(inspection.pending)
            }
        }
    }

    func testForceRematchesOnlyAvailableChannelWithoutChangingAutomaticPolicy() throws {
        let host = UUID()
        var hid = HIDConnectionState()
        hid.subscribe(.report(.absolutePointer), host: host)
        hid.subscribe(.report(.relativeMouse), host: host)
        let session = try XCTUnwrap(hid.sessions[host])
        let id = PointerCalibrationJobs.Identity(screenID: phone, host: host, session: session)
        let binding = PointerCalibrationJobs.MotionBinding(identity: id, capture: UUID(), routeGeneration: UUID(), size: size)
        var jobs = PointerCalibrationJobs()
        jobs.recordAbsolute(binding)
        try PointerModeCache.save(.absolute, udid: phone, system: original, directory: directory)
        func reports() -> Set<ReportID> {
            Set([ReportID.absolutePointer, .relativeMouse].filter { hid.isReady(report: $0, host: host, session: session) })
        }
        let absolute = PointerModeCache.Decision.absolute
        XCTAssertFalse(absolute.probes(reports: reports(), force: true).relative)
        XCTAssertFalse(PointerModeCache.Decision.relative.probes(reports: reports(), force: true).absolute)
        hid.unsubscribe(.report(.absolutePointer), host: host)
        XCTAssertEqual(hid.sessions[host], session)
        XCTAssertFalse(absolute.probes(reports: reports()).relative)
        let forced = absolute.probes(reports: reports(), force: true)
        XCTAssertFalse(forced.absolute)
        XCTAssertTrue(forced.relative)
        jobs.recordRelative(binding)
        XCTAssertFalse(jobs.usesAbsolute(binding))
        for hasCurve in [false, true] {
            if hasCurve {
                try curve(host: host).saveVerified(directory: directory, system: original)
                try PointerModeCache.save(.absolute, udid: phone, system: original, directory: directory)
            }
            let profile = DeviceRegistry.PointerProfile(host: host, udid: phone, size: size,
                liveAbsoluteSize: jobs.usesAbsolute(binding) ? size : nil, returningToBLE: false,
                inspection: .finished(original), directory: directory)
            XCTAssertEqual(profile.calibrationRequired, !hasCurve)
            let input = DeviceInput(host: host, session: session, calibration: profile.calibration,
                calibrationRequired: profile.calibrationRequired, screenSize: { self.size },
                reportReadiness: { hid.isReady(report: $0, host: $1, session: $2) })
            XCTAssertEqual(input.isPointerReady, hasCurve)
            let admission = PointerCalibrationMode.automatic.cachedAdmission(
                input: input, size: size, provenAbsoluteSize: profile.provenAbsoluteSize)
            XCTAssertEqual(admission?.response(screenID: phone)["state"], hasCurve ? "reused" : nil)
            XCTAssertEqual(PointerModeCache.load(udid: phone, directory: directory)?.mode, .absolute)
        }
        let none = absolute.probes(reports: [], force: true)
        XCTAssertFalse(none.absolute || none.relative)
        XCTAssertTrue(PointerModeCache.Decision.relative.probes(reports: [.absolutePointer], force: true).absolute)
        XCTAssertFalse(PointerModeCache.Decision.relative.probes(reports: [.absolutePointer]).absolute)
    }

    func testCacheHitNeedsItsOwnLiveReportEvenWhileKeyboardKeepsSessionAlive() throws {
        let profile = curve()
        let host = profile.host
        var hid = HIDConnectionState()
        hid.subscribe(.report(.keyboard), host: host)
        let session = try XCTUnwrap(hid.sessions[host])
        for relative in [false, true] {
            let required: ReportID = relative ? .relativeMouse : .absolutePointer
            let other: ReportID = relative ? .absolutePointer : .relativeMouse
            let input = DeviceInput(host: host, session: session, calibration: relative ? profile : nil,
                screenSize: { self.size }, reportReadiness: { hid.isReady(report: $0, host: $1, session: $2) })
            func admission() -> [String: String]? {
                PointerCalibrationMode.automatic.cachedAdmission(
                    input: input, size: size, provenAbsoluteSize: relative ? nil : size)?.response(screenID: phone)
            }
            hid.subscribe(.report(required), host: host)
            XCTAssertEqual(admission()?["state"], relative ? "reused" : "already_absolute")
            hid.unsubscribe(.report(required), host: host)
            XCTAssertEqual(hid.sessions[host], session)
            XCTAssertFalse(input.isPointerReady)
            XCTAssertEqual(admission()?["state"], "not_started")
            XCTAssertEqual(admission()?["reason"], StringsAPI.current.calibrationRequiresPointerSubscription)
            hid.subscribe(.report(other), host: host)
            XCTAssertEqual(admission()?["state"], "not_started")
            hid.unsubscribe(.report(other), host: host)
            hid.subscribe(.report(required), host: host)
            XCTAssertTrue(input.isPointerReady)
            XCTAssertEqual(admission()?["state"], relative ? "reused" : "already_absolute")
            hid.unsubscribe(.report(required), host: host)
        }
    }

    func testUSBMetadataIncludesBuildAndDoesNotApplyUSBMinimumVersionToBLE() throws {
        let system = try USBBackendCompatibility.systemVersion(physicalID: phone, inspect: { id in
            XCTAssertEqual(id, self.phone)
            return #"{"productVersion":"15.4","productBuild":"19E241"}"#
        })
        XCTAssertEqual(system, original)
        XCTAssertThrowsError(try USBBackendCompatibility.systemVersion(physicalID: phone,
            inspect: { _ in #"{"productVersion":"unknown"}"# }))
    }
}
