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

    func testVerifiedHostVersionsSelectTheMatchingDialect() throws {
        XCTAssertEqual(try CoreDeviceTouchBroker.dialect(forInstalledVersion: "397.24"), .legacy)
        XCTAssertEqual(try CoreDeviceTouchBroker.dialect(forInstalledVersion: "651.13.5"), .actionIdentifier)
        XCTAssertEqual(try CoreDeviceTouchBroker.dialect(forInstalledVersion: "651.2"), .actionIdentifier)
    }

    func testUnverifiedHostVersionsStillFailClosed() {
        for version in ["", "1860.2.5.100.2", "397.25", "651", "650.1", "unknown"] {
            XCTAssertThrowsError(try CoreDeviceTouchBroker.dialect(forInstalledVersion: version)) { error in
                guard let failure = error as? USBPreparationFailure,
                      failure.reason == .hostUnsupported else {
                    return XCTFail("Expected hostUnsupported for \(version), got \(error)")
                }
            }
        }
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
        let input = CoreDeviceTouchBroker.assertionInput(endpoint: minter.endpoint(), dialect: .legacy)
        XCTAssertNotNil(string(input, "reason"))
        XCTAssertNil(dictionary(input, "requirements"))
        guard let options = dictionary(input, "options") else { return XCTFail("Expected legacy options") }
        XCTAssertEqual(xpc_dictionary_get_int64(options, "requiredPreparedness"), 15)
        guard let endpoint = xpc_dictionary_get_value(input, "endpoint") else { return XCTFail("Expected endpoint") }
        XCTAssertEqual(xpc_get_type(endpoint), XPC_TYPE_ENDPOINT)
    }

    func testActionAssertionCarriesFullyQualifiedDeviceStates() {
        let minter = EndpointMinter()
        let input = CoreDeviceTouchBroker.assertionInput(endpoint: minter.endpoint(), dialect: .actionIdentifier)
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

    func testFulfilmentAcceptsBothMangledTypeNamesButRequiresTheExactDevice() {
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

    func testDeviceUDIDReadsTheDescriptorValuesUsedByCoreDevice651() {
        let udid = "00008101-0018242C3400001E"
        // Top-level form (CoreDevice 397.24).
        let legacy = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(legacy, "udid", udid)
        XCTAssertEqual(CoreDeviceTouchBroker.deviceUDID(legacy), udid)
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
        XCTAssertEqual(CoreDeviceTouchBroker.deviceUDID(modern), udid)
        // Names and CoreDevice identifiers are never accepted as a UDID.
        let nameOnly = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(nameOnly, "name", "chenpeijie yue")
        XCTAssertNil(CoreDeviceTouchBroker.deviceUDID(nameOnly))
    }
}
