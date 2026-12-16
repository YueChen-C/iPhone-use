import XCTest
@testable import iPhoneUse

final class USBPhysicalIdentityTests: XCTestCase {
    private final class MemoryStore: USBPhysicalIdentityStore {
        var values: [String: String]
        private(set) var saves = 0
        init(_ values: [String: String] = [:]) { self.values = values }
        func load() -> [String: String] { values }
        func save(_ bindings: [String: String]) {
            values = bindings
            saves += 1
        }
    }

    private final class DeviceList {
        var result: Result<[String], Error>
        private(set) var calls = 0
        init(_ result: Result<[String], Error>) { self.result = result }
        func load() throws -> [String] {
            calls += 1
            return try result.get()
        }
    }

    private func makeResolver(
        devices: DeviceList, store: MemoryStore = MemoryStore(), now: @escaping () -> Date = Date.init
    ) -> USBPhysicalIdentity {
        USBPhysicalIdentity(loadAttachedUDIDs: devices.load, store: store, now: now, cacheLifetime: 2)
    }

    private let opaque = "55CF8322-ED1A-4F7F-994E-BFB58571C45E"
    private let udid = "00008101-0018242C3400001E"
    private let secondUDID = "00008101-0018242C34000099"

    func testDirectUSBIdentitiesNeverNeedAnAttachmentQuery() throws {
        let devices = DeviceList(.failure(USBPhysicalIdentity.Failure.listing("unused")))
        let resolver = makeResolver(devices: devices)
        XCTAssertEqual(try resolver.udid(for: udid), udid)
        XCTAssertEqual(try resolver.udid(for: udid.lowercased()), udid)
        XCTAssertEqual(try resolver.udid(for: "000081010018242C3400001E"), udid)
        XCTAssertEqual(try resolver.udid(for: "A1B2C3D4E5F60718293A4B5C6D7E8F9012345678"),
                       "A1B2C3D4E5F60718293A4B5C6D7E8F9012345678")
        XCTAssertEqual(devices.calls, 0, "A UDID-shaped identity is already physical")
    }

    func testLoneAttachedDeviceNeedsIndependentBinding() throws {
        let devices = DeviceList(.success([udid.lowercased()]))
        let store = MemoryStore()
        let resolver = makeResolver(devices: devices, store: store)
        XCTAssertThrowsError(try resolver.udid(for: opaque))
        XCTAssertEqual(store.saves, 0)
        XCTAssertTrue(resolver.learn(identity: opaque, udid: udid))
        XCTAssertEqual(try resolver.udid(for: opaque), udid)
        XCTAssertEqual(store.saves, 1)
        XCTAssertEqual(devices.calls, 1)
    }

    func testWorkbenchUsesOnlyFreshSnapshotsWhileEnumerationRunsInBackground() throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let detached = DispatchSemaphore(value: 0)
        let udid = self.udid
        let resolver = USBPhysicalIdentity(loadAttachedUDIDs: {
            XCTAssertFalse(Thread.isMainThread)
            if detached.wait(timeout: .now()) == .success { return [] }
            entered.signal()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            return [udid]
        }, store: MemoryStore([opaque: udid]))

        XCTAssertNil(resolver.presentationUDID(for: opaque))
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        XCTAssertNil(resolver.presentationUDID(for: opaque), "A slow child must not block another render")
        release.signal()
        XCTAssertEqual(try resolver.attachedUDIDs(), [udid])
        XCTAssertEqual(resolver.presentationUDID(for: opaque), udid)

        detached.signal()
        resolver.invalidate()
        XCTAssertNil(resolver.presentationUDID(for: opaque), "An invalidated snapshot cannot enable the button")
        XCTAssertEqual(try resolver.attachedUDIDs(), [])
        XCTAssertNil(resolver.presentationUDID(for: opaque))
    }

    func testBackgroundResolutionSkipsUnknownBindingsAndBacksOffAfterAnEnumerationFailure() {
        let queue = DispatchQueue(label: "usb-physical-identity-tests")
        var clock = Date(timeIntervalSince1970: 1_000)
        let devices = DeviceList(.failure(USBPhysicalIdentity.Failure.listing("unavailable")))
        let resolver = USBPhysicalIdentity(loadAttachedUDIDs: devices.load,
            store: MemoryStore([opaque: udid]), now: { clock }, queue: queue)

        XCTAssertNil(resolver.presentationUDID(for: UUID().uuidString))
        queue.sync {}
        XCTAssertEqual(devices.calls, 0, "Enumeration alone cannot bind a capture UUID")

        XCTAssertNil(resolver.presentationUDID(for: opaque))
        queue.sync {}
        XCTAssertEqual(devices.calls, 1)
        clock.addTimeInterval(2)
        XCTAssertNil(resolver.presentationUDID(for: opaque))
        queue.sync {}
        XCTAssertEqual(devices.calls, 1, "The two-second match tick must not repeat a failed listing")

        resolver.invalidate()
        devices.result = .success([udid])
        XCTAssertNil(resolver.presentationUDID(for: opaque))
        queue.sync {}
        XCTAssertEqual(devices.calls, 2, "A USB topology change allows an immediate background refresh")
        XCTAssertEqual(resolver.presentationUDID(for: opaque), udid)
    }

    func testPublishedCalibrationIdentitySurvivesAttachmentCacheExpiryWithoutRefreshing() throws {
        let queue = DispatchQueue(label: "usb-physical-identity-calibration-tests")
        var clock = Date(timeIntervalSince1970: 1_000)
        let devices = DeviceList(.success([udid]))
        let resolver = USBPhysicalIdentity(loadAttachedUDIDs: devices.load,
            store: MemoryStore([opaque: udid]), now: { clock }, queue: queue)
        let source = UUID()
        let proof = try XCTUnwrap(CaptureCalibrationIdentity(captureID: opaque,
            verifiedUDID: resolver.knownUDID(for: opaque), source: source, run: 1))
        XCTAssertEqual(try resolver.attachedUDIDs(), [udid])
        XCTAssertEqual(resolver.presentationUDID(for: opaque), udid)

        for _ in 0..<6 {
            clock.addTimeInterval(1)
            XCTAssertEqual(proof.resolved(source: source, run: 1), udid)
        }
        queue.sync {}
        XCTAssertEqual(devices.calls, 1, "Reading the published route must not refresh USB enumeration")

        // The native attachment UI still requires a fresh snapshot, independently of BLE calibration.
        XCTAssertNil(resolver.presentationUDID(for: opaque))
        queue.sync {}
        XCTAssertEqual(devices.calls, 2)
        XCTAssertNil(proof.resolved(source: source, run: 2), "Capture restart requires fresh confirmation")
        XCTAssertNil(proof.resolved(source: UUID(), run: 1), "A replacement source cannot inherit the proof")
    }

    func testMultipleAttachedDevicesStayUnresolvedAndAreNeverGuessed() throws {
        let devices = DeviceList(.success([udid, secondUDID]))
        let store = MemoryStore()
        let resolver = makeResolver(devices: devices, store: store)
        XCTAssertThrowsError(try resolver.udid(for: opaque)) { error in
            guard case USBPhysicalIdentity.Failure.unresolved(let count) = error else {
                return XCTFail("Expected unresolved identity, got \(error)")
            }
            XCTAssertEqual(count, 2)
        }
        XCTAssertTrue(store.values.isEmpty)
        XCTAssertEqual(store.saves, 0)
    }

    func testLearnedBindingSupportsMultiDeviceSessionsWhileAttached() throws {
        let store = MemoryStore([opaque: udid])
        let devices = DeviceList(.success([udid, secondUDID]))
        let resolver = makeResolver(devices: devices, store: store)
        XCTAssertEqual(try resolver.udid(for: opaque), udid)
        XCTAssertEqual(store.saves, 0)
        devices.result = .success([secondUDID])
        resolver.invalidate()
        XCTAssertThrowsError(try resolver.udid(for: opaque))
        XCTAssertFalse(resolver.learn(identity: opaque, udid: secondUDID))
        XCTAssertEqual(store.values[opaque], udid)
        XCTAssertEqual(store.saves, 0)
        let restarted = makeResolver(devices: devices, store: store)
        XCTAssertThrowsError(try restarted.udid(for: opaque))

        devices.result = .success([secondUDID, udid])
        restarted.invalidate()
        XCTAssertEqual(try restarted.udid(for: opaque), udid)
    }

    func testDeviceListingFailureFailsClosedForOpaqueIdentities() throws {
        let store = MemoryStore([opaque: udid])
        let devices = DeviceList(.failure(USBPhysicalIdentity.Failure.listing("unavailable")))
        let resolver = makeResolver(devices: devices, store: store)
        XCTAssertThrowsError(try resolver.udid(for: opaque)) { error in
            guard case USBPhysicalIdentity.Failure.listing = error else {
                return XCTFail("Expected listing failure, got \(error)")
            }
        }
        XCTAssertEqual(store.values[opaque], udid, "A failed listing must not erase an existing binding")
    }

    func testMalformedIdentitiesAreRejectedBeforeAnyDeviceWork() {
        let devices = DeviceList(.success([udid]))
        let resolver = makeResolver(devices: devices)
        for value in ["", "   ", "device\nname", String(repeating: "x", count: 257)] {
            XCTAssertThrowsError(try resolver.udid(for: value)) { error in
                guard case USBPhysicalIdentity.Failure.malformedIdentity = error else {
                    return XCTFail("Expected malformed identity, got \(error)")
                }
            }
        }
        XCTAssertEqual(devices.calls, 0)
    }

    func testAttachmentListingIsCachedUntilInvalidated() throws {
        var clock = Date(timeIntervalSince1970: 1_000)
        let devices = DeviceList(.success([udid]))
        let resolver = makeResolver(devices: devices, now: { clock })
        XCTAssertEqual(try resolver.attachedUDIDs(), [udid])
        XCTAssertEqual(try resolver.attachedUDIDs(), [udid])
        XCTAssertEqual(devices.calls, 1)
        clock = clock.addingTimeInterval(3)
        XCTAssertEqual(try resolver.attachedUDIDs(), [udid])
        XCTAssertEqual(devices.calls, 2)
        resolver.invalidate()
        XCTAssertEqual(try resolver.attachedUDIDs(), [udid])
        XCTAssertEqual(devices.calls, 3)
        XCTAssertEqual(try resolver.attachedUDIDs(forceRefresh: true), [udid])
        XCTAssertEqual(devices.calls, 4)
    }

    func testLearnRejectsNonCanonicalTargetsAndKeepsBindingsBounded() {
        let store = MemoryStore()
        let resolver = makeResolver(devices: DeviceList(.success([udid])), store: store)
        XCTAssertFalse(resolver.learn(identity: "", udid: udid))
        XCTAssertFalse(resolver.learn(identity: opaque, udid: "not-a-udid"))
        XCTAssertFalse(resolver.learn(identity: "bad\nidentity", udid: udid))
        XCTAssertTrue(resolver.learn(identity: opaque, udid: udid))
        XCTAssertEqual(store.values[opaque], udid)
        // Bounded store: adding beyond the cap never grows without limit.
        for index in 0..<(USBPhysicalIdentityFileStore.maximumBindings + 8) {
            _ = resolver.learn(identity: "capture-\(index)", udid: udid)
        }
        XCTAssertEqual(store.values.count, USBPhysicalIdentityFileStore.maximumBindings)
        XCTAssertEqual(store.values[opaque], udid, "Eviction must not reopen an existing binding")
    }
}

final class USBPhysicalIdentityFileStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("usb-physical-identity-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private var file: URL { directory.appendingPathComponent("bindings.json") }
    private let capture = "55CF8322-ED1A-4F7F-994E-BFB58571C45E"
    private let udid = "00008101-0018242C3400001E"

    func testRoundTripStoresCanonicalUDIDsAtRestrictedPermissions() throws {
        let store = USBPhysicalIdentityFileStore(file: file)
        store.save([capture: udid.lowercased()])
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(USBPhysicalIdentityFileStore(file: file).load(), [capture: udid])
    }

    func testCorruptOrOversizedFilesAreIgnored() throws {
        try Data("not json".utf8).write(to: file)
        XCTAssertTrue(USBPhysicalIdentityFileStore(file: file).load().isEmpty)
        let huge = String(repeating: "x", count: 300 * 1024)
        try Data(huge.utf8).write(to: file)
        XCTAssertTrue(USBPhysicalIdentityFileStore(file: file).load().isEmpty)
        XCTAssertTrue(USBPhysicalIdentityFileStore(file: file).load().isEmpty)
    }

    func testOldBindingsLearnedByDeviceCountAreIgnored() throws {
        let payload = """
            {"schemaVersion":1,"bindings":{"\(capture)":"\(udid)"}}
            """
        try Data(payload.utf8).write(to: file)
        XCTAssertTrue(USBPhysicalIdentityFileStore(file: file).load().isEmpty)
    }

    func testInvalidEntriesAreDroppedIndividually() throws {
        let invalidKey = capture.replacingOccurrences(of: "55", with: "66")
        let payload = """
            {"schemaVersion":2,"bindings":{
              "\(capture)":"\(udid)",
              "name":"\(udid)",
              "": "\(udid)",
              "bad\\nkey":"\(udid)",
              "\(invalidKey)":"not-a-udid"
            }}
            """
        try Data(payload.utf8).write(to: file)
        // Any bounded printable capture identity is a valid local key; only
        // malformed keys and non-canonical UDIDs are dropped individually.
        let loaded = USBPhysicalIdentityFileStore(file: file).load()
        XCTAssertEqual(loaded, [capture: udid, "name": udid])
    }
}
