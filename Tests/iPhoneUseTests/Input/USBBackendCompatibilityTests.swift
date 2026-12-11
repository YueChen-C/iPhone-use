import XCTest
@testable import iPhoneUse

final class USBBackendCompatibilityTests: XCTestCase {
    func testRejectsVersionsBefore17WithoutImplyingAnImageOrHostFailure() {
        for version in ["1", "14.8.1", "15.4", "16", "16.7.12"] {
            XCTAssertThrowsError(try USBBackendCompatibility.validate(version: version)) {
                guard case USBBackendCompatibility.Failure.unsupported(let reported) = $0 else {
                    return XCTFail("Expected an exact unsupported-version reason, got \($0)")
                }
                XCTAssertEqual(reported, version)
            }
        }
    }
    func test17AndLaterAreEligibleNotProofOfUSBReadiness() {
        for version in ["17", "17.0", "17.7.1", "18.2", "26.5"] {
            XCTAssertNoThrow(try USBBackendCompatibility.validate(version: version))
        }
    }
    func testUnknownOrMalformedVersionFailsClosed() {
        for version in ["", "unknown", " 17.0", "17.0 ", "17.", ".17", "17..1", "17-beta", "-17", "17.0.1.2",
                        "１７.0", String(repeating: "9", count: 80)] {
            XCTAssertThrowsError(try USBBackendCompatibility.validate(version: version)) {
                guard case USBBackendCompatibility.Failure.unavailable = $0 else {
                    return XCTFail("Malformed metadata must not be admitted: \($0)")
                }
            }
        }
    }
    func testInspectionPreservesNativeErrorAndExactRequestedIdentity() throws {
        let id = "00008101-0018242C3400001E"
        var requested: [String] = []
        XCTAssertEqual(try USBBackendCompatibility.version(physicalID: id, inspect: { value in
            requested.append(value)
            return "{\"productVersion\":\"26.5\"}"
        }), "26.5")
        XCTAssertEqual(requested, [id])
        struct NativeFailure: Error, CustomStringConvertible {
            var description: String { "DDI start existing session: 0xe8000084" }
        }
        XCTAssertThrowsError(try USBBackendCompatibility.version(physicalID: id, inspect: { _ in
            throw NativeFailure()
        })) { error in
            guard case USBBackendCompatibility.Failure.inspection(let detail) = error else {
                return XCTFail("Expected the original native diagnostic, got \(error)")
            }
            XCTAssertEqual(detail, "DDI start existing session: 0xe8000084")
            XCTAssertTrue(String(describing: error).contains(detail))
        }
        XCTAssertThrowsError(try USBBackendCompatibility.version(physicalID: id, inspect: { _ in "{}" })) {
            guard case USBBackendCompatibility.Failure.unavailable = $0 else {
                return XCTFail("Missing version must remain unavailable")
            }
        }
    }

    func testCaptureIdentityIsResolvedBeforeAnyNativeVersionCall() throws {
        let captureUUID = "55CF8322-ED1A-4F7F-994E-BFB58571C45E"
        let udid = "00008101-0018242C3400001E"
        var inspected: [String] = []
        XCTAssertEqual(
            try USBBackendCompatibility.version(
                physicalID: captureUUID,
                inspect: { value in inspected.append(value); return "{\"productVersion\":\"26.5\"}" },
                resolve: { identity in
                    XCTAssertEqual(identity, captureUUID)
                    return udid
                }),
            "26.5")
        XCTAssertEqual(inspected, [udid], "Native inspection only ever sees the full USB UDID")
        XCTAssertThrowsError(
            try USBBackendCompatibility.version(
                physicalID: captureUUID, inspect: { _ in "{}" },
                resolve: { _ in throw USBPhysicalIdentity.Failure.unresolved(attachedDeviceCount: 2) }))
        { error in
            guard case USBBackendCompatibility.Failure.identity(let detail) = error else {
                return XCTFail("Expected an identity failure, got \(error)")
            }
            XCTAssertTrue(detail.contains("unresolved(") || detail.contains("unconfirmed"))
            XCTAssertTrue(String(describing: error).contains(StringsUSBControl.current.identityUnavailable))
        }
    }

    func testIdentityFailureNeverFallsBackToAnotherDevice() {
        let controller = USBInputController(requireUSB: { _ in
            throw USBBackendCompatibility.Failure.identity("two devices attached")
        })
        XCTAssertThrowsError(try controller.selectAtLaunch(physicalID: "55CF8322-ED1A-4F7F-994E-BFB58571C45E")) {
            guard let failure = $0 as? USBInputFailure else { return XCTFail("Expected typed API failure") }
            XCTAssertEqual(failure.code, .notReady)
            XCTAssertTrue(failure.description.contains("two devices attached"))
        }
        XCTAssertEqual(controller.selected("55CF8322-ED1A-4F7F-994E-BFB58571C45E"), .ble)
        XCTAssertTrue(controller.stop(waitTimeout: 1))
    }

    func testLocalizedPromptNamesMinimumActualVersionAndBluetooth() {
        for texts in [StringsUSBControl.en, .zh] {
            let value = texts.requiresiOS17("15.4")
            XCTAssertTrue(value.contains("17")); XCTAssertTrue(value.contains("15.4"))
            XCTAssertFalse(texts.versionUnavailable.isEmpty)
            XCTAssertFalse(texts.identityUnavailable.isEmpty)
        }
        XCTAssertTrue(StringsUSBControl.en.requiresiOS17("16.7").contains("Bluetooth"))
        XCTAssertTrue(StringsUSBControl.zh.requiresiOS17("16.7").contains("蓝牙"))
    }
    func testWindowRequestCancellationIsIdempotentAndThreadSafe() {
        let request = USBBackendSelectionRequest()
        XCTAssertFalse(request.isCancelled)
        DispatchQueue.concurrentPerform(iterations: 64) { _ in request.cancel() }
        XCTAssertTrue(request.isCancelled)
        request.cancel(); XCTAssertTrue(request.isCancelled)
    }
    func testRejectedSelectionPreservesBLERouteAndGeneration() {
        for version in ["15.4", "16.7.12", "unknown"] {
            var inspected: [String] = []
            let controller = USBInputController(requireUSB: { id in
                inspected.append(id)
                try USBBackendCompatibility.validate(version: version)
            })
            let generation = controller.generation("exact-device")
            XCTAssertThrowsError(try controller.selectAtLaunch(physicalID: "exact-device")) {
                guard let failure = $0 as? USBInputFailure else { return XCTFail("Expected typed API failure") }
                XCTAssertEqual(failure.httpStatus, version == "unknown" ? 503 : 400)
            }
            XCTAssertEqual(inspected, ["exact-device"])
            XCTAssertEqual(controller.selected("exact-device"), .ble)
            XCTAssertEqual(controller.generation("exact-device"), generation)
            XCTAssertTrue(controller.permitsBLE("exact-device", generation: generation))
            XCTAssertEqual(controller.selected("peer"), .ble)
            XCTAssertTrue(controller.stop(waitTimeout: 1))
        }
    }
    func test17PassesSelectionGateButDoesNotPrepareWithoutCapture() throws {
        let controller = USBInputController(requireUSB: { _ in try USBBackendCompatibility.validate(version: "17.0") })
        try controller.selectAtLaunch(physicalID: "exact-device")
        XCTAssertEqual(controller.selected("exact-device"), .usb)
        XCTAssertTrue(controller.stop(waitTimeout: 1))
    }
}
