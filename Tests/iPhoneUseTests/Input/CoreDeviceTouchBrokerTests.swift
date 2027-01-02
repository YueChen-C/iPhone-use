import XCTest
import XPC
@testable import iPhoneUse

final class CoreDeviceTouchBrokerTests: XCTestCase {
    private func string(_ object: xpc_object_t?, _ key: String) -> String? {
        guard let object, xpc_get_type(object) == XPC_TYPE_DICTIONARY,
              let value = xpc_dictionary_get_value(object, key),
              xpc_get_type(value) == XPC_TYPE_STRING,
              let pointer = xpc_string_get_string_ptr(value) else { return nil }
        return String(cString: pointer)
    }

    private func dictionary(_ object: xpc_object_t?, _ key: String) -> xpc_object_t? {
        guard let object, xpc_get_type(object) == XPC_TYPE_DICTIONARY,
              let value = xpc_dictionary_get_value(object, key),
              xpc_get_type(value) == XPC_TYPE_DICTIONARY else { return nil }
        return value
    }

    /// Anonymous listener connections mint endpoint values exactly like the
    /// production assertion request. No message is sent by these builder tests.
    private final class EndpointMinter {
        let connection: xpc_connection_t
        init() {
            connection = xpc_connection_create(nil, DispatchQueue(label: "broker-test-endpoint"))
            xpc_connection_set_event_handler(connection) { _ in }
            xpc_connection_activate(connection)
        }
        func endpoint() -> xpc_endpoint_t { xpc_endpoint_create(connection) }
        deinit { xpc_connection_cancel(connection) }
    }

    private func uuidObject(_ uuid: UUID) -> xpc_object_t {
        var value = uuid.uuid
        return withUnsafeBytes(of: &value) { bytes in
            xpc_uuid_create(bytes.bindMemory(to: UInt8.self).baseAddress!)
        }
    }

    func testModernConnectivityRequirements() throws {
        let minter = EndpointMinter()
        let input = CoreDeviceTouchBroker.assertionInput(endpoint: minter.endpoint(), dialect: .actionIdentifier, version: "699.4")
        let requirements = try XCTUnwrap(dictionary(input, "requirements"))
        let states = try XCTUnwrap(xpc_dictionary_get_value(requirements, "deviceStates"))
        var names = Set<String>()
        xpc_array_apply(states) { _, state in
            if let name = self.string(state, "identifier") { names.insert(name) }
            return true
        }
        XCTAssertEqual(names, Set(CoreDeviceTouchBroker.actionIdentifierDeviceStates + [
            "com.apple.coredevice.secureNetworkingAvailable",
            "com.apple.coredevice.remoteServiceDiscoveryTrustedConnectivityAvailable"]))
    }

    func testConnectionRetryStopsBeforeAnyReplay() throws {
        let transient = USBPreparationFailure(.connectionUnavailable, "1011")
        var tries = 0
        var sleeps: [TimeInterval] = []
        XCTAssertThrowsError(try CoreDeviceTouchBroker.acquire(sleep: { sleeps.append($0) }) { _ in
            tries += 1
            throw transient
        })
        XCTAssertEqual(tries, 1 + CoreDeviceTouchBroker.acquisitionRetryDelays.count)
        XCTAssertEqual(sleeps, CoreDeviceTouchBroker.acquisitionRetryDelays)
        tries = 0
        sleeps.removeAll()
        XCTAssertThrowsError(try CoreDeviceTouchBroker.acquire(sleep: { sleeps.append($0) }) { started in
            started()
            tries += 1
            throw transient
        })
        XCTAssertEqual(tries, 1)
        XCTAssertTrue(sleeps.isEmpty)
    }

    func testTransientAcquisitionCanRecoverAcrossMultiStepBackoffButLockedDeviceDoesNotRetry() throws {
        var attempts = 0
        var sleeps: [TimeInterval] = []
        try CoreDeviceTouchBroker.acquire(sleep: { sleeps.append($0) }) { started in
            attempts += 1
            if attempts < 4 { throw USBPreparationFailure(.connectionUnavailable, "4011") }
            started()
        }
        XCTAssertEqual(attempts, 4)
        XCTAssertEqual(sleeps, [0.35, 0.75, 1.5])
        attempts = 0
        sleeps.removeAll()
        XCTAssertThrowsError(try CoreDeviceTouchBroker.acquire(sleep: { sleeps.append($0) }) { _ in
            attempts += 1
            throw USBPreparationFailure(.deviceLocked, "10003")
        })
        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(sleeps.isEmpty)
    }

    func testSnapshotMatchingRetriesMissingDeviceDuringEnumerationButFailsClosedOnAmbiguousOrMalformedTarget() throws {
        let targetUDID = "00008130-000539300288001C"
        let peerUDID = "00008101-0018242C3400001E"
        let targetUUID = UUID()
        func snapshotEntry(udid: String, uuid: UUID? = UUID(), conflictingUDID: String? = nil) -> xpc_object_t {
            let info = xpc_dictionary_create(nil, nil, 0)
            if let uuid { xpc_dictionary_set_value(info, "identifier", uuidObject(uuid)) }
            let descriptor = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_string(descriptor, "key", "udid")
            let item = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_value(item, "descriptorIdentifier", descriptor)
            xpc_dictionary_set_string(item, "value", udid)
            let values = xpc_array_create(nil, 0)
            xpc_array_append_value(values, item)
            xpc_dictionary_set_value(info, "values", values)
            if let conflictingUDID { xpc_dictionary_set_string(info, "udid", conflictingUDID) }
            let device = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_value(device, "deviceInfo", info)
            return device
        }

        let onlyPeer = xpc_array_create(nil, 0)
        xpc_array_append_value(onlyPeer, snapshotEntry(udid: peerUDID))
        XCTAssertThrowsError(try CoreDeviceTouchBroker.matchDeviceSnapshot(onlyPeer, targetUDID: targetUDID)) { error in
            XCTAssertEqual((error as? USBPreparationFailure)?.reason, .connectionUnavailable)
        }

        var attempts = 0
        try CoreDeviceTouchBroker.acquire(sleep: { _ in }) { markStarted in
            attempts += 1
            let list = xpc_array_create(nil, 0)
            xpc_array_append_value(list, snapshotEntry(udid: peerUDID))
            if attempts >= 3 {
                xpc_array_append_value(list, snapshotEntry(udid: targetUDID, uuid: targetUUID))
            }
            let match = try CoreDeviceTouchBroker.matchDeviceSnapshot(list, targetUDID: targetUDID)
            XCTAssertEqual(match.identifier, targetUUID.uuidString)
            XCTAssertEqual(match.dialect, .actionIdentifier)
            markStarted()
        }
        XCTAssertEqual(attempts, 3)

        // Duplicate entries for the target UDID must fail closed without retrying.
        let duplicate = xpc_array_create(nil, 0)
        xpc_array_append_value(duplicate, snapshotEntry(udid: targetUDID, uuid: UUID()))
        xpc_array_append_value(duplicate, snapshotEntry(udid: targetUDID, uuid: UUID()))
        var duplicateAttempts = 0
        XCTAssertThrowsError(try CoreDeviceTouchBroker.acquire(sleep: { _ in }) { _ in
            duplicateAttempts += 1
            _ = try CoreDeviceTouchBroker.matchDeviceSnapshot(duplicate, targetUDID: targetUDID)
        }) { error in
            XCTAssertEqual((error as? USBPreparationFailure)?.reason, .identityUnavailable)
        }
        XCTAssertEqual(duplicateAttempts, 1)

        // Conflicting/malformed target metadata (including compact serial) must fail closed without retrying.
        let malformed = xpc_array_create(nil, 0)
        xpc_array_append_value(malformed, snapshotEntry(udid: "00008130000539300288001c", uuid: nil))
        var malformedAttempts = 0
        XCTAssertThrowsError(try CoreDeviceTouchBroker.acquire(sleep: { _ in }) { _ in
            malformedAttempts += 1
            _ = try CoreDeviceTouchBroker.matchDeviceSnapshot(malformed, targetUDID: targetUDID)
        }) { error in
            XCTAssertEqual((error as? USBPreparationFailure)?.reason, .identityUnavailable)
        }
        XCTAssertEqual(malformedAttempts, 1)
    }

    func testCoreDeviceErrorEvidence() {
        let error = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_int64(error, "code", 1011)
        XCTAssertNil(CoreDeviceTouchBroker.assertionFailure(error))
        xpc_dictionary_set_string(error, "domain", "com.apple.dt.CoreDeviceError")
        XCTAssertEqual(CoreDeviceTouchBroker.assertionFailure(error)?.reason, .connectionUnavailable)
        xpc_dictionary_set_int64(error, "code", 4011)
        XCTAssertEqual(CoreDeviceTouchBroker.assertionFailure(error)?.reason, .connectionUnavailable)
        xpc_dictionary_set_int64(error, "code", 10003)
        let outer = xpc_dictionary_create(nil, nil, 0), info = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_value(info, "NSUnderlyingError", error)
        xpc_dictionary_set_value(outer, "userInfo", info)
        XCTAssertEqual(CoreDeviceTouchBroker.assertionFailure(outer)?.reason, .deviceLocked)
    }

    func testDeviceTemporarilyMissingDuringAssertionRetriesOnlyAcquisition() throws {
        let error = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_int64(error, "code", 1000)
        xpc_dictionary_set_string(error, "domain", "other.domain")
        XCTAssertNil(CoreDeviceTouchBroker.assertionFailure(error))
        xpc_dictionary_set_string(error, "domain", "com.apple.dt.CoreDeviceError")
        let failure = try XCTUnwrap(CoreDeviceTouchBroker.assertionFailure(error))
        XCTAssertEqual(failure.reason, .connectionUnavailable)

        var attempts = 0
        var starts = 0
        try CoreDeviceTouchBroker.acquire { markStarted in
            attempts += 1
            if attempts == 1 { throw failure }
            markStarted()
            starts += 1
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(starts, 1)
    }

    func testLegacyRequestUsesFeatureOnlyAndKeepsTheVersionClaim() {
        let input = xpc_dictionary_create(nil, nil, 0)
        let request = CoreDeviceTouchBroker.featureRequest(
            "com.apple.dt.servicesocket.create", action: nil, input: input,
            deviceIdentifier: "8D3E624E-5D7F-5790-A33D-F70158319417", version: "397.24")
        XCTAssertEqual(string(request, "CoreDevice.featureIdentifier"), "com.apple.dt.servicesocket.create")
        XCTAssertNil(string(request, "CoreDevice.actionIdentifier"))
        XCTAssertNotNil(dictionary(request, "CoreDevice.action"))
        XCTAssertEqual(xpc_dictionary_get_int64(request, "CoreDevice.CoreDeviceDDIProtocolVersion"), 2)
        XCTAssertEqual(string(dictionary(request, "CoreDevice.coreDeviceVersion"), "stringValue"), "397.24")
        XCTAssertEqual(string(request, "CoreDevice.deviceIdentifier"), "8D3E624E-5D7F-5790-A33D-F70158319417")
        XCTAssertNotNil(string(request, "CoreDevice.invocationIdentifier"))
    }

    func testActionDialectAddsTheActionIdentifierAndKeepsTheFeature() {
        let input = xpc_dictionary_create(nil, nil, 0)
        let request = CoreDeviceTouchBroker.featureRequest(
            "com.apple.dt.servicesocket.create", action: "com.apple.coredevice.action.createservicesocket",
            input: input, deviceIdentifier: "8D3E624E-5D7F-5790-A33D-F70158319417", version: "651.13.5")
        XCTAssertEqual(string(request, "CoreDevice.featureIdentifier"), "com.apple.dt.servicesocket.create")
        XCTAssertEqual(string(request, "CoreDevice.actionIdentifier"), "com.apple.coredevice.action.createservicesocket")
        XCTAssertEqual(xpc_dictionary_get_int64(request, "CoreDevice.CoreDeviceDDIProtocolVersion"), 2)
        XCTAssertEqual(string(dictionary(request, "CoreDevice.coreDeviceVersion"), "stringValue"), "651.13.5")
    }

    func testLegacyAssertionUsesRequiredPreparednessBits() {
        let minter = EndpointMinter()
        let input = CoreDeviceTouchBroker.assertionInput(endpoint: minter.endpoint(), dialect: .legacy, version: "397.24")
        XCTAssertNotNil(string(input, "reason"))
        XCTAssertNil(dictionary(input, "requirements"))
        guard let options = dictionary(input, "options") else { return XCTFail("Expected legacy options") }
        XCTAssertEqual(xpc_dictionary_get_int64(options, "requiredPreparedness"), 15)
        guard let endpoint = xpc_dictionary_get_value(input, "endpoint") else { return XCTFail("Expected endpoint") }
        XCTAssertEqual(xpc_get_type(endpoint), XPC_TYPE_ENDPOINT)
    }

    func testActionAssertionCarriesFullyQualifiedDeviceStates() {
        let minter = EndpointMinter()
        let input = CoreDeviceTouchBroker.assertionInput(endpoint: minter.endpoint(), dialect: .actionIdentifier, version: "651")
        XCTAssertNotNil(string(input, "reason"))
        XCTAssertNil(dictionary(input, "options"))
        let requirements = dictionary(input, "requirements")
        XCTAssertNotNil(requirements)
        guard let states = requirements.flatMap({ xpc_dictionary_get_value($0, "deviceStates") }),
              xpc_get_type(states) == XPC_TYPE_ARRAY else {
            return XCTFail("Expected a deviceStates array")
        }
        var identifiers: [String] = []
        xpc_array_apply(states) { _, entry in
            if let identifier = self.string(entry, "identifier") { identifiers.append(identifier) }
            return true
        }
        XCTAssertEqual(identifiers, CoreDeviceTouchBroker.actionIdentifierDeviceStates)
        XCTAssertEqual(Set(identifiers), [
            "com.apple.coredevice.developerModeEnabledIfRequired",
            "com.apple.coredevice.coreDeviceServicesLoaded",
            "com.apple.coredevice.extendedDeviceInfoLoaded",
            "com.apple.coredevice.powerAssertionTaken",
        ])
        guard let capabilities = requirements.flatMap({ xpc_dictionary_get_value($0, "capabilities") }) else {
            return XCTFail("Expected a capabilities array")
        }
        XCTAssertEqual(xpc_get_type(capabilities), XPC_TYPE_ARRAY)
        XCTAssertEqual(xpc_array_get_count(capabilities), 0)
        guard let endpoint = xpc_dictionary_get_value(input, "endpoint") else { return XCTFail("Expected endpoint") }
        XCTAssertEqual(xpc_get_type(endpoint), XPC_TYPE_ENDPOINT)
    }

    func testFulfilmentAcceptsLegacyAndSideChannelMessagesOnlyForExactDevice() {
        let deviceIdentifier = "8D3E624E-5D7F-5790-A33D-F70158319417"
        let assertion = UUID()
        func message(typeName: String, device: String) -> xpc_object_t {
            let deviceInfo = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_value(deviceInfo, "identifier", uuidObject(UUID(uuidString: device)!))
            let snapshot = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_value(snapshot, "deviceInfo", deviceInfo)
            let value = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_value(value, "identifier", uuidObject(assertion))
            xpc_dictionary_set_value(value, "updatedSnapshot", snapshot)
            let message = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_string(message, "mangledTypeName", typeName)
            xpc_dictionary_set_value(message, "value", value)
            return message
        }
        let modern = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(modern, "mangledTypeName", "CoreDevice.UsageAssertionSideChannelMessage")
        let cases = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_value(modern, "value", cases)
        let payload = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_value(cases, "accepted", payload)
        XCTAssertNil(CoreDeviceTouchBroker.fulfilledIdentifier(modern, deviceIdentifier: deviceIdentifier))
        xpc_dictionary_set_value(cases, "accepted", nil)
        xpc_dictionary_set_value(cases, "fulfilled", payload)
        XCTAssertNil(CoreDeviceTouchBroker.fulfilledIdentifier(modern, deviceIdentifier: deviceIdentifier))
        let inner = message(typeName: "", device: deviceIdentifier)
        xpc_dictionary_set_value(payload, "_0", xpc_dictionary_get_value(inner, "value"))
        XCTAssertEqual(CoreDeviceTouchBroker.fulfilledIdentifier(modern, deviceIdentifier: deviceIdentifier), assertion.uuidString)
        XCTAssertNil(CoreDeviceTouchBroker.fulfilledIdentifier(modern, deviceIdentifier: UUID().uuidString))
        for typeName in CoreDeviceTouchBroker.fulfilledTypeNames {
            XCTAssertEqual(
                CoreDeviceTouchBroker.fulfilledIdentifier(
                    message(typeName: typeName, device: deviceIdentifier), deviceIdentifier: deviceIdentifier),
                assertion.uuidString)
            XCTAssertNil(
                CoreDeviceTouchBroker.fulfilledIdentifier(
                    message(typeName: typeName, device: UUID().uuidString), deviceIdentifier: deviceIdentifier),
                "A different device must never satisfy the assertion")
        }
    }

    func testDeviceIdentitySelectsRequestDialectFromTheSnapshot() {
        let udid = "00008101-0018242C3400001E"
        // Top-level form (CoreDevice 397.24).
        let legacy = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(legacy, "udid", udid)
        XCTAssertEqual(CoreDeviceTouchBroker.deviceIdentity(legacy), .init(udid: udid, dialect: .legacy))
        // Descriptor values form (CoreDevice 651.x).
        let descriptor = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(descriptor, "key", "udid")
        let entry = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_value(entry, "descriptorIdentifier", descriptor)
        xpc_dictionary_set_string(entry, "value", udid)
        let values = xpc_array_create(nil, 0)
        xpc_array_append_value(values, entry)
        let modern = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_value(modern, "values", values)
        XCTAssertEqual(CoreDeviceTouchBroker.deviceIdentity(modern), .init(udid: udid, dialect: .actionIdentifier))
        xpc_dictionary_set_string(modern, "udid", "00008101-0018242C34000000")
        XCTAssertNil(CoreDeviceTouchBroker.deviceIdentity(modern), "Conflicting identity fields must fail closed")
        xpc_dictionary_set_string(modern, "udid", udid.lowercased())
        XCTAssertEqual(CoreDeviceTouchBroker.deviceIdentity(modern), .init(udid: udid, dialect: .actionIdentifier))
        xpc_array_append_value(values, entry)
        XCTAssertNil(CoreDeviceTouchBroker.deviceIdentity(modern), "Duplicate descriptors are ambiguous")
        // Names and CoreDevice identifiers are never accepted as a UDID.
        let nameOnly = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(nameOnly, "name", "chenpeijie yue")
        XCTAssertNil(CoreDeviceTouchBroker.deviceIdentity(nameOnly))
        xpc_dictionary_set_string(nameOnly, "udid", UUID().uuidString)
        XCTAssertNil(CoreDeviceTouchBroker.deviceIdentity(nameOnly))
    }
}
