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
                let admission = PointerCalibrationMode.automatic.cachedAdmission(input: input, size: size)
                XCTAssertNil(PointerCalibrationMode.recalibrate.cachedAdmission(input: input, size: size))
                XCTAssertNil(PointerCalibrationMode.verifyOnly.cachedAdmission(input: input, size: size))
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
