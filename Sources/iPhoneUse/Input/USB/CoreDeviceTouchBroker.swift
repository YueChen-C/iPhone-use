import Darwin
import Foundation
import XPC

// Read-only alternative to direct RSD service discovery: ask Apple's own host
// broker for service sockets; only the deviceinfo control performs an RPC.
// Public libxpc calls carry the request; two private registration symbols are
// resolved at runtime from the installed CoreDevice framework.
// Check-in/usage-assertion sequencing adapted from sunghyun-k/iphone-use
// CoreDeviceClient.swift at 63472c34c0891d836ef7607cc88a15df5c7d59be (MIT).
// Copyright (c) 2026 Sunghyun Kim.
enum CoreDeviceTouchBroker {
    final class ReplyBox {
        private let lock = NSLock()
        private var value: xpc_object_t?
        func put(_ object: xpc_object_t) { lock.lock(); value = object; lock.unlock() }
        func get() -> xpc_object_t? { lock.lock(); defer { lock.unlock() }; return value }
    }

    final class AssertionPeers {
        private let lock = NSLock()
        private var peers: [xpc_connection_t] = []
        private var closed = false
        func retain(_ peer: xpc_connection_t) {
            lock.lock(); defer { lock.unlock() }
            if closed { xpc_connection_cancel(peer) } else { peers.append(peer) }
        }
        func cancel() {
            lock.lock(); closed = true; let owned = peers; peers.removeAll(); lock.unlock()
            for peer in owned { xpc_connection_cancel(peer) }
        }
    }

    /// Request encodings for the two observed device snapshot layouts.
    enum Dialect: String, Equatable {
        case legacy
        case actionIdentifier
    }

    struct DeviceIdentity: Equatable {
        let udid: String
        let dialect: Dialect
    }

    static func featureRequest(_ feature: String, action: String?, input: xpc_object_t,
                              deviceIdentifier: String, version: String) -> xpc_object_t {
        let request = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(request, "CoreDevice.featureIdentifier", feature)
        if let action { xpc_dictionary_set_string(request, "CoreDevice.actionIdentifier", action) }
        xpc_dictionary_set_value(request, "CoreDevice.action", xpc_dictionary_create(nil, nil, 0))
        xpc_dictionary_set_string(request, "CoreDevice.deviceIdentifier", deviceIdentifier)
        xpc_dictionary_set_string(request, "CoreDevice.invocationIdentifier", UUID().uuidString)
        xpc_dictionary_set_int64(request, "CoreDevice.CoreDeviceDDIProtocolVersion", 2)
        let versionObject = xpc_dictionary_create(nil, nil, 0)
        let components = xpc_array_create(nil, 0)
        let numbers = version.split(separator: ".").compactMap { UInt64($0) }
        for index in 0..<5 {
            xpc_array_append_value(components, xpc_uint64_create(index < numbers.count ? numbers[index] : 0))
        }
        xpc_dictionary_set_value(versionObject, "components", components)
        xpc_dictionary_set_int64(versionObject, "originalComponentsCount", Int64(numbers.count))
        xpc_dictionary_set_string(versionObject, "stringValue", version)
        xpc_dictionary_set_value(request, "CoreDevice.coreDeviceVersion", versionObject)
        xpc_dictionary_set_value(request, "CoreDevice.input", input)
        return request
    }

    // Native397.24 RequiredPreparedness bits: developer mode1, DDI2, extended
    // device info4, power8. CoreDevice 651 expresses the same four requirements
    // as fully qualified device-state identifiers.
    static let actionIdentifierDeviceStates = [
        "com.apple.coredevice.developerModeEnabledIfRequired",
        "com.apple.coredevice.coreDeviceServicesLoaded",
        "com.apple.coredevice.extendedDeviceInfoLoaded",
        "com.apple.coredevice.powerAssertionTaken",
    ]

    // CoreDevice 699 can report a paired device as Available without a tunnel.
    // Keep the same connectivity requirements as devicectl for the assertion lifetime.
    static func assertionInput(endpoint: xpc_endpoint_t, dialect: Dialect, version: String) -> xpc_object_t {
        let input = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(input, "reason", "iphone-use native USB control session")
        switch dialect {
        case .legacy:
            let options = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_int64(options, "requiredPreparedness", 15)
            xpc_dictionary_set_value(input, "options", options)
        case .actionIdentifier:
            let requirements = xpc_dictionary_create(nil, nil, 0)
            let states = xpc_array_create(nil, 0)
            var required = actionIdentifierDeviceStates
            if let major = Int(version.prefix(while: { $0.isNumber })), major >= 699 {
                required += ["com.apple.coredevice.secureNetworkingAvailable",
                             "com.apple.coredevice.remoteServiceDiscoveryTrustedConnectivityAvailable"]
            }
            for identifier in required {
                let state = xpc_dictionary_create(nil, nil, 0)
                xpc_dictionary_set_string(state, "identifier", identifier)
                xpc_array_append_value(states, state)
            }
            xpc_dictionary_set_value(requirements, "deviceStates", states)
            xpc_dictionary_set_value(requirements, "capabilities", xpc_array_create(nil, 0))
            xpc_dictionary_set_value(input, "requirements", requirements)
        }
        xpc_dictionary_set_value(input, "endpoint", endpoint)
        return input
    }

    /// CoreDevice 397.24 names the fulfilment event after CoreDeviceService;
    /// CoreDevice 651.x moved it into the CoreDevice module. Both are accepted
    /// only with a matching updated `deviceInfo.identifier`.
    static let fulfilledTypeNames: Set<String> = [
        "CoreDeviceService.AssertionFulfilledMessage",
        "CoreDevice.AssertionFulfilledMessage",
    ]

    static func fulfilledValue(_ message: xpc_object_t) -> xpc_object_t? {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY,
              let type = xpc_dictionary_get_string(message, "mangledTypeName"),
              let value = xpc_dictionary_get_value(message, "value"), xpc_get_type(value) == XPC_TYPE_DICTIONARY else { return nil }
        if fulfilledTypeNames.contains(String(cString: type)) { return value }
        // 699 sends accepted first. Only the fulfilled case carries the snapshot.
        guard String(cString: type) == "CoreDevice.UsageAssertionSideChannelMessage",
              xpc_dictionary_get_count(value) == 1,
              let fulfilled = xpc_dictionary_get_value(value, "fulfilled"), xpc_get_type(fulfilled) == XPC_TYPE_DICTIONARY,
              let payload = xpc_dictionary_get_value(fulfilled, "_0"), xpc_get_type(payload) == XPC_TYPE_DICTIONARY else { return nil }
        return payload
    }

    static func fulfilledIdentifier(_ message: xpc_object_t, deviceIdentifier: String) -> String? {
        guard let value = fulfilledValue(message),
              let identifier = xpc_dictionary_get_value(value, "identifier"),
              xpc_get_type(identifier) == XPC_TYPE_UUID, let assertionBytes = xpc_uuid_get_bytes(identifier),
              let snapshot = xpc_dictionary_get_value(value, "updatedSnapshot"), xpc_get_type(snapshot) == XPC_TYPE_DICTIONARY,
              let info = xpc_dictionary_get_value(snapshot, "deviceInfo"), xpc_get_type(info) == XPC_TYPE_DICTIONARY,
              let device = xpc_dictionary_get_value(info, "identifier"),
              xpc_get_type(device) == XPC_TYPE_UUID, let deviceBytes = xpc_uuid_get_bytes(device),
              NSUUID(uuidBytes: deviceBytes).uuidString.caseInsensitiveCompare(deviceIdentifier) == .orderedSame else {
            return nil
        }
        return NSUUID(uuidBytes: assertionBytes).uuidString
    }

    /// The exact device's snapshot suggests which request encoding to try.
    /// A snapshot alone does not establish that the broker can prepare input.
    static func deviceIdentity(_ info: xpc_object_t?) -> DeviceIdentity? {
        guard let info, xpc_get_type(info) == XPC_TYPE_DICTIONARY else { return nil }
        let legacy = xpc_dictionary_get_value(info, "udid")
        let legacyUDID = legacy.flatMap(canonicalUDID)
        guard legacy == nil || legacyUDID != nil else { return nil }
        if let values = xpc_dictionary_get_value(info, "values") {
            guard xpc_get_type(values) == XPC_TYPE_ARRAY else { return nil }
            var descriptorUDID: String?
            let valid = xpc_array_apply(values) { _, entry in
                guard xpc_get_type(entry) == XPC_TYPE_DICTIONARY,
                      let descriptor = xpc_dictionary_get_value(entry, "descriptorIdentifier"),
                      xpc_get_type(descriptor) == XPC_TYPE_DICTIONARY,
                      let key = xpc_dictionary_get_string(descriptor, "key"),
                      String(cString: key) == "udid" else { return true }
                guard let value = xpc_dictionary_get_value(entry, "value"), let udid = canonicalUDID(value),
                      descriptorUDID == nil, legacyUDID == nil || legacyUDID == udid else { return false }
                descriptorUDID = udid
                return true
            }
            guard valid else { return nil }
            if let descriptorUDID { return DeviceIdentity(udid: descriptorUDID, dialect: .actionIdentifier) }
        }
        return legacyUDID.map { DeviceIdentity(udid: $0, dialect: .legacy) }
    }

    private static func canonicalUDID(_ object: xpc_object_t) -> String? {
        guard xpc_get_type(object) == XPC_TYPE_STRING,
              let raw = xpc_string_get_string_ptr(object) else { return nil }
        return NativeDDIInspection.canonicalUDID(String(cString: raw))
    }

    static func assertionFailure(_ error: xpc_object_t, depth: Int = 0) -> USBPreparationFailure? {
        guard depth < 5, xpc_get_type(error) == XPC_TYPE_DICTIONARY else { return nil }
        if let info = xpc_dictionary_get_value(error, "userInfo"), xpc_get_type(info) == XPC_TYPE_DICTIONARY,
           let nested = xpc_dictionary_get_value(info, "NSUnderlyingError"),
           let failure = assertionFailure(nested, depth: depth + 1), failure.reason == .deviceLocked { return failure }
        guard let domain = xpc_dictionary_get_string(error, "domain"),
              String(cString: domain) == "com.apple.dt.CoreDeviceError" else { return nil }
        let code = xpc_dictionary_get_int64(error, "code")
        switch code {
        case 10003: return USBPreparationFailure(.deviceLocked, "CoreDevice 10003: unlock this iPhone before preparing USB")
        // While Valeria starts, a device in the check-in snapshot can briefly
        // disappear (1000). A fresh acquisition resolves the same UDID again.
        case 1000, 1011, 4011:
            return USBPreparationFailure(.connectionUnavailable, "CoreDevice \(code): control connection unavailable")
        default: return nil
        }
    }

    static let acquisitionRetryDelays: [TimeInterval] = [0.35, 0.75, 1.5]

    // Retry only acquisition. Once a verified session has been handed to the
    // worker, even a matching error must never cause its commands to run again.
    static func acquire(delays: [TimeInterval] = acquisitionRetryDelays,
                        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                        _ attempt: (_ markStarted: () -> Void) throws -> Void) throws {
        var started = false
        var remaining = delays[...]
        while true {
            do {
                try attempt { started = true }
                return
            } catch let failure as USBPreparationFailure
                where !started && failure.reason == .connectionUnavailable && !remaining.isEmpty {
                let delay = remaining.removeFirst()
                if delay > 0 { sleep(delay) }
            }
        }
    }

    private static func snapshotMentionsUDID(_ info: xpc_object_t, targetUDID: String) -> Bool {
        let raw = xpc_copy_description(info)
        defer { free(raw) }
        let text = String(cString: raw)
        if text.range(of: targetUDID, options: .caseInsensitive) != nil { return true }
        let compact = targetUDID.replacingOccurrences(of: "-", with: "")
        return !compact.isEmpty && text.range(of: compact, options: .caseInsensitive) != nil
    }

    static func matchDeviceSnapshot(_ devices: xpc_object_t,
                                    targetUDID: String) throws -> (identifier: String, dialect: Dialect) {
        guard xpc_get_type(devices) == XPC_TYPE_ARRAY else {
            throw USBPreparationFailure(.identityUnavailable, "USB broker snapshot list is invalid")
        }
        var matches: [(identifier: String, dialect: Dialect)] = []
        var sawMalformedTarget = false
        xpc_array_apply(devices) { _, device in
            guard xpc_get_type(device) == XPC_TYPE_DICTIONARY,
                  let info = xpc_dictionary_get_value(device, "deviceInfo") else { return true }
            if let identity = deviceIdentity(info) {
                guard identity.udid == targetUDID else { return true }
                if let key = xpc_dictionary_get_value(info, "identifier"),
                   xpc_get_type(key) == XPC_TYPE_UUID, let bytes = xpc_uuid_get_bytes(key) {
                    matches.append((NSUUID(uuidBytes: bytes).uuidString, identity.dialect))
                } else {
                    sawMalformedTarget = true
                }
            } else if snapshotMentionsUDID(info, targetUDID: targetUDID) {
                sawMalformedTarget = true
            }
            return true
        }
        if sawMalformedTarget || matches.count > 1 {
            throw USBPreparationFailure(.identityUnavailable, "USB broker snapshot has no unique match in a supported layout")
        }
        guard let match = matches.first else {
            throw USBPreparationFailure(.connectionUnavailable, "CoreDevice broker has not published the connected USB device yet")
        }
        return match
    }

    typealias SessionBody = (xpc_connection_t, DispatchQueue, String, String, Dialect) throws -> Void

    static func withSession(physicalID: String, body: SessionBody) throws {
        try acquire { markStarted in
            try openSession(physicalID: physicalID) { service, queue, identifier, version, dialect in
                markStarted()
                try body(service, queue, identifier, version, dialect)
            }
        }
    }

    private static func openSession(physicalID: String, body: SessionBody) throws {
        guard let targetUDID = NativeDDIInspection.canonicalUDID(physicalID) else {
            throw USBPreparationFailure(.identityUnavailable, "USB control requires a full USB UDID")
        }
        let path = "/Library/Developer/PrivateFrameworks/CoreDevice.framework"
        guard let bundle = Bundle(path: path),
              let version = bundle.infoDictionary?["CFBundleVersion"] as? String,
              let library = dlopen(path + "/CoreDevice", RTLD_NOW | RTLD_LOCAL),
              let add = dlsym(library, "_coredevice_xpc_add_bundle"),
              let initialize = dlsym(library, "_coredevice_xpc_init_services") else {
            throw USBPreparationFailure(.hostUnavailable, "Installed CoreDevice broker registration symbols are unavailable")
        }
        // These private signatures are assumptions made only inside the isolated
        // USB worker. Symbols alone cannot establish ABI compatibility. Keep the
        // framework loaded for the lifetime of the worker and its callbacks.
        typealias AddBundle = @convention(c) (AnyObject) -> Void
        typealias Initialize = @convention(c) () -> Void
        unsafeBitCast(add, to: AddBundle.self)(bundle)
        unsafeBitCast(initialize, to: Initialize.self)()

        let queue = DispatchQueue(label: "iphone-use.native-usb-touch.broker")
        let service = xpc_connection_create("com.apple.CoreDevice.CoreDeviceService", queue)
        let checkedIn = DispatchSemaphore(value: 0)
        let snapshotBox = ReplyBox()
        xpc_connection_set_event_handler(service) { event in
            guard xpc_get_type(event) == XPC_TYPE_DICTIONARY else {
                snapshotBox.put(event); checkedIn.signal(); return
            }
            var message = event
            if let value = xpc_dictionary_get_value(event, "value"), xpc_get_type(value) == XPC_TYPE_DICTIONARY,
               let request = xpc_dictionary_get_value(value, "request"), xpc_get_type(request) == XPC_TYPE_DICTIONARY {
                message = request
            }
            if let type = xpc_dictionary_get_string(message, "mangledTypeName"),
               String(cString: type) == "CoreDevice.DeviceManagerCheckInCompleteEvent" {
                snapshotBox.put(message); checkedIn.signal()
            }
        }
        xpc_connection_resume(service)
        defer { xpc_connection_cancel(service) }
        let checkIn = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(checkIn, "mangledTypeName", "CoreDevice.DeviceManagerCheckInRequest")
        let checkInValue = xpc_dictionary_create(nil, nil, 0)
        var identifier = UUID().uuid
        withUnsafeBytes(of: &identifier) { bytes in
            xpc_dictionary_set_uuid(checkInValue, "identifier", bytes.bindMemory(to: UInt8.self).baseAddress!)
        }
        xpc_dictionary_set_value(checkIn, "value", checkInValue)
        xpc_connection_send_message_with_reply(service, checkIn, queue) { reply in
            if xpc_get_type(reply) == XPC_TYPE_ERROR { snapshotBox.put(reply); checkedIn.signal() }
        }
        guard checkedIn.wait(timeout: .now() + 7) == .success, let snapshot = snapshotBox.get() else {
            throw AXDTX.Failure("Broker check-in timed out; capability result inconclusive; no touch sent")
        }
        guard xpc_get_type(snapshot) == XPC_TYPE_DICTIONARY,
              let value = xpc_dictionary_get_value(snapshot, "value"), xpc_get_type(value) == XPC_TYPE_DICTIONARY,
              let devices = xpc_dictionary_get_value(value, "initialDeviceSnapshots"),
              xpc_get_type(devices) == XPC_TYPE_ARRAY else {
            let description = xpc_copy_description(snapshot)
            defer { free(description) }
            throw AXDTX.Failure("Broker check-in unavailable: \(String(cString: description)); no touch sent")
        }
        let (deviceIdentifier, dialect) = try matchDeviceSnapshot(devices, targetUDID: targetUDID)
        // Fulfilment arrives on an endpoint, not as the action reply (which is
        // delayed until release). Keep our listener/peers alive for the sockets.
        let fulfilled = DispatchSemaphore(value: 0)
        let assertionReply = ReplyBox()
        let peers = AssertionPeers()
        let listener = xpc_connection_create(nil, queue)
        xpc_connection_set_event_handler(listener) { peer in
            guard xpc_get_type(peer) == XPC_TYPE_CONNECTION else { return }
            xpc_connection_set_event_handler(peer) { message in
                guard fulfilledIdentifier(message, deviceIdentifier: deviceIdentifier) != nil else { return }
                assertionReply.put(message); fulfilled.signal()
            }
            peers.retain(peer)
            xpc_connection_activate(peer)
        }
        xpc_connection_activate(listener)
        defer {
            xpc_connection_cancel(listener); peers.cancel()
        }
        let assertion = featureRequest(
            "com.apple.coredevice.feature.acquireusageassertion",
            action: dialect == .actionIdentifier ? "com.apple.coredevice.action.acquireusageassertion" : nil,
            input: assertionInput(endpoint: xpc_endpoint_create(listener), dialect: dialect, version: version),
            deviceIdentifier: deviceIdentifier, version: version)
        xpc_connection_send_message_with_reply(service, assertion, queue) { reply in
            assertionReply.put(reply); fulfilled.signal()
        }
        guard fulfilled.wait(timeout: .now() + 12) == .success, let reply = assertionReply.get() else {
            throw USBPreparationFailure(.timedOut, "Broker usage assertion timed out; no touch sent")
        }
        guard fulfilledIdentifier(reply, deviceIdentifier: deviceIdentifier) != nil else {
            if xpc_get_type(reply) == XPC_TYPE_DICTIONARY,
               let error = xpc_dictionary_get_value(reply, "CoreDevice.error"),
               let failure = assertionFailure(error) { throw failure }
            let description = xpc_copy_description(reply); defer { free(description) }
            throw AXDTX.Failure("Broker usage assertion was not fulfilled: \(String(cString: description)); no touch sent")
        }
        guard let value = fulfilledValue(reply),
              let updated = xpc_dictionary_get_value(value, "updatedSnapshot"),
              let info = xpc_dictionary_get_value(updated, "deviceInfo"),
              let identity = deviceIdentity(info), identity.udid == targetUDID else {
            throw USBPreparationFailure(.identityMismatch, "USB assertion physical identity mismatch")
        }
        try body(service, queue, deviceIdentifier, version, dialect)
    }

    static func connect(_ name: String, service: xpc_connection_t, queue: DispatchQueue,
                        deviceIdentifier: String, version: String, dialect: Dialect) throws -> USBRemoteXPC {
        let input = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(input, "serviceName", name)
        let request = featureRequest(
            "com.apple.dt.servicesocket.create",
            action: dialect == .actionIdentifier ? "com.apple.coredevice.action.createservicesocket" : nil,
            input: input, deviceIdentifier: deviceIdentifier, version: version)
        let completed = DispatchSemaphore(value: 0), box = ReplyBox()
        xpc_connection_send_message_with_reply(service, request, queue) { box.put($0); completed.signal() }
        guard completed.wait(timeout: .now() + 7) == .success, let response = box.get(),
              xpc_get_type(response) == XPC_TYPE_DICTIONARY,
              xpc_dictionary_get_value(response, "CoreDevice.error") == nil,
              let output = xpc_dictionary_get_value(response, "CoreDevice.output"),
              xpc_get_type(output) == XPC_TYPE_DICTIONARY else {
            throw USBPreparationFailure(.serviceUnavailable, "USB service unavailable; check DDI capability: \(name)")
        }
        let descriptor = xpc_dictionary_dup_fd(output, "fileDescriptor")
        guard descriptor >= 0 else {
            throw USBPreparationFailure(.serviceUnavailable, "USB broker returned no valid service socket for \(name)")
        }
        return try USBRemoteXPC(socket: AXSocket(taking: descriptor))
    }
}
