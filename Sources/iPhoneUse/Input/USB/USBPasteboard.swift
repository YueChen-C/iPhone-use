import Darwin
import Foundation

/// One operation on the general pasteboard of the exact, trusted USB phone.
/// The keyboard shortcut is a separate operation owned by the current input session.
enum USBPasteboard {
    static let service = "com.apple.coredevice.pasteboardservice"
    static let feature = "com.apple.coredevice.feature.pasteboard"
    static let textType = "public.utf8-plain-text"
    typealias Request = [String: USBXPCValue]
    typealias Object = [String: Any]

    enum Failure: Error, CustomStringConvertible {
        case unavailable, invalidIdentity, tooLarge, unconfirmed, busy, keyboardUnavailable, pasteUnconfirmed

        var description: String {
            let strings = StringsWorkbench.current
            switch self {
            case .unavailable: return strings.usbPasteUnavailable
            case .invalidIdentity: return strings.usbPasteIdentity
            case .tooLarge: return strings.usbPasteTooLarge
            case .unconfirmed: return strings.usbPasteUnconfirmed
            case .busy: return strings.usbPasteBusy
            case .keyboardUnavailable: return strings.waitingInput
            case .pasteUnconfirmed: return strings.usbPasteKeyUnconfirmed
            }
        }
    }

    static func port(peer: Object, device: String) throws -> UInt16 {
        guard let expected = NativeDDIInspection.canonicalUDID(device),
              let properties = peer["Properties"] as? Object,
              NativeDDIInspection.sameIdentity(properties["UniqueDeviceID"] as? String, expected) else {
            throw Failure.invalidIdentity
        }
        guard let services = peer["Services"] as? Object, let endpoint = services[service] as? Object,
              let rawPort = endpoint["Port"] as? String, let port = UInt16(rawPort), port > 0,
              let attributes = endpoint["Properties"] as? Object,
              attributes["UsesRemoteXPC"] as? Bool == true,
              let version = attributes["ServiceVersion"] as? NSNumber, version == 1,
              let features = attributes["Features"] as? [String], features.contains(feature) else {
            throw Failure.unavailable
        }
        return port
    }

    static func connect(device: String) throws -> USBRemoteXPC {
        let tunnel = try AXUSBProxy(device: device, requireCoreDevice: true)
        let discovery = try AXTunnelSocket(tunnel: tunnel, port: tunnel.rsdPort, local: 52201)
        let endpoint = try port(peer: AXRSD.discover(socket: discovery), device: device)
        let client = try USBRemoteXPC(socket: AXTunnelSocket(tunnel: tunnel, port: endpoint, local: 52202))
        try client.ping()
        return client
    }

    static func validatedBytes(_ text: String) throws -> Data {
        guard text.utf8.count <= USBRemoteXPC.maximumFrameBytes else { throw Failure.tooLarge }
        let bytes = Data(text.utf8)
        _ = try setRequest(bytes)
        return bytes
    }

    static func setRequest(_ bytes: Data) throws -> Request {
        guard !bytes.isEmpty else { throw DeviceError(StringsAPI.current.textRequired) }
        guard bytes.count <= USBRemoteXPC.maximumFrameBytes else { throw Failure.tooLarge }
        // Inline the resolved representation. A promised item would require a
        // later RESOLVE exchange after this short-lived worker has exited.
        let item: USBXPCValue = .dictionary([
            "types": .array([.text(textType)]),
            "data": .dictionary([textType: .dictionary(["data": .data(bytes)])])
        ])
        let request: Request = ["command": .text("SET"), "pasteboardName": .text("general"), "items": .array([item])]
        guard USBRemoteXPC.wrapper(.dictionary(request)).count <= USBRemoteXPC.maximumFrameBytes else {
            throw Failure.tooLarge
        }
        return request
    }

    private static func receipt(_ reply: Object, command: String) throws -> (count: Int64, item: Object) {
        guard reply["command"] as? String == command, reply["error"] == nil,
              let board = reply["pasteboard"] as? Object, let metadata = board["metadata"] as? Object,
              metadata["pasteboardName"] as? String == "general", let count = metadata["changeCount"] as? Int64,
              let items = board["items"] as? [Object], items.count == 1,
              items[0]["types"] as? [String] == [textType] else { throw Failure.unconfirmed }
        return (count, items[0])
    }

    static func writeAndVerify(_ bytes: Data, request: (Request) throws -> Object) throws {
        let written = try receipt(request(setRequest(bytes)), command: "SET_REPLY")
        let read = try receipt(request([
            "command": .text("PULL"), "pasteboardName": .text("general"),
            "dataPolicy": .dictionary(["allResolved": .dictionary([:])])
        ]), command: "PULL_REPLY")
        guard written.count == read.count, let data = read.item["data"] as? [String: Object],
              let actual = data[textType]?["data"] as? Data, actual == bytes else { throw Failure.unconfirmed }
    }
}

/// The child discovers the device before asking for text. A cancelled window
/// can abandon discovery without ever giving the child a payload to write.
enum USBPasteboardWorker {
    static let argument = "--usb-pasteboard-write"
    private static let ready = Data([1])
    private static let identityFailure: Int32 = 65
    private static let unavailable: Int32 = 69
    private static let unconfirmed: Int32 = 70

    static func run(device: String, length: Int, lease: DDIProcessLease) -> Int32 {
        guard NativeDDIInspection.canonicalUDID(device) == device,
              (1...USBRemoteXPC.maximumFrameBytes).contains(length) else { return 64 }
        signal(SIGPIPE, SIG_IGN)
        alarm(15)
        do {
            let serviceLease = try lease.deviceService(physicalID: device, exclusive: false)
            return try withExtendedLifetime(serviceLease) {
                let client = try USBPasteboard.connect(device: device)
                try FileHandle.standardOutput.write(contentsOf: ready)
                var bytes = Data()
                while bytes.count < length {
                    guard let chunk = try FileHandle.standardInput.read(upToCount: length - bytes.count),
                          !chunk.isEmpty else { return 64 }
                    bytes.append(chunk)
                }
                guard String(data: bytes, encoding: .utf8) != nil else { return 64 }
                do { try USBPasteboard.writeAndVerify(bytes, request: client.request) }
                catch { return unconfirmed }
                return 0
            }
        } catch USBPasteboard.Failure.invalidIdentity { return identityFailure }
        catch { return unavailable }
    }

    static func write(_ text: String, device: String, isCurrent: @escaping () -> Bool) throws {
        guard let executable = Bundle.main.executableURL else { throw USBPasteboard.Failure.unavailable }
        guard NativeDDIInspection.canonicalUDID(device) == device else { throw USBPasteboard.Failure.invalidIdentity }
        let bytes = try USBPasteboard.validatedBytes(text)
        guard isCurrent() else { throw DeviceError(StringsWorkbench.current.textCancelled) }

        let process = Process(), input = Pipe(), output = Pipe()
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        defer { try? writer.close(); try? reader.close() }
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw USBPasteboard.Failure.unavailable }
        process.executableURL = executable
        process.arguments = [argument, device, String(bytes.count)]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var dispatched = false
        var writeFailed = false
        var cancelled = false
        let completed = try process.run(timeout: 10) {
            guard !cancelled, !writeFailed else { return }
            guard isCurrent() else {
                cancelled = true
                if process.isRunning { process.terminate() }
                return
            }
            guard !dispatched else { return }
            var status = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&status, 1, 0) > 0, status.revents & Int16(POLLIN) != 0,
                  (try? reader.read(upToCount: 1)) == ready else { return }
            do {
                try writer.write(contentsOf: bytes)
                dispatched = true
            } catch {
                writeFailed = true
            }
            try? writer.close()
        }
        guard !cancelled, isCurrent() else {
            if dispatched || writeFailed { throw USBPasteboard.Failure.unconfirmed }
            throw DeviceError(StringsWorkbench.current.textCancelled)
        }
        guard completed, process.terminationReason == .exit, process.terminationStatus == 0, dispatched else {
            if dispatched || writeFailed { throw USBPasteboard.Failure.unconfirmed }
            if completed, process.terminationStatus == identityFailure { throw USBPasteboard.Failure.invalidIdentity }
            throw USBPasteboard.Failure.unavailable
        }
    }
}

extension USBPasteboard {
    // Copy-only requests have no keyboard queue. Reserve the physical phone for
    // the entire write, readback and shortcut across Workbench and HTTP callers.
    private static let lock = NSLock()
    private static var transferring: Set<String> = []

    static func withExclusiveTransfer<T>(on udid: String, perform: () throws -> T) throws -> T {
        guard lock.withLock({ transferring.insert(udid).inserted }) else { throw Failure.busy }
        defer { lock.withLock { _ = transferring.remove(udid) } }
        return try perform()
    }

    static func transfer(_ text: String, to device: Device, copyOnly: Bool, backend: InputBackendKind,
                         usbInput: USBDeviceInput?, input: DeviceInput?, current: @escaping () -> Bool) throws {
        let identities = USBPhysicalIdentity.shared
        let manager = ScreenCaptureManager.shared
        guard let udid = try? identities.udid(for: device.id), manager.profileIdentity(for: device.screen) == udid else {
            throw Failure.invalidIdentity
        }
        let samePhone = {
            current() && manager.profileIdentity(for: device.screen) == udid && identities.knownUDID(for: device.id) == udid
        }
        try withExclusiveTransfer(on: udid) {
            if copyOnly {
                try USBPasteboardWorker.write(text, device: udid, isCurrent: samePhone)
                return
            }

            // A failed keyboard session after a verified write still changed the clipboard.
            var verified = false
            do {
                switch backend {
                case .usb:
                    guard let usbInput else { throw Failure.keyboardUnavailable }
                    try usbInput.paste { keyboardID, ready in
                        guard keyboardID == udid else { throw Failure.invalidIdentity }
                        try USBPasteboardWorker.write(text, device: udid) {
                            samePhone() && ready() && USBInputController.shared.input(device) === usbInput
                        }
                        verified = true
                    }
                case .ble:
                    guard let input, input.host == device.host else { throw Failure.keyboardUnavailable }
                    try input.paste { ready in
                        try USBPasteboardWorker.write(text, device: udid) {
                            samePhone() && ready() && input.isCurrentSession && DeviceRegistry.shared.all().contains {
                                $0.screen === device.screen && $0.host == input.host
                            }
                        }
                        verified = true
                    }
                }
            } catch {
                if verified { throw Failure.pasteUnconfirmed }
                throw error
            }
        }
    }
}
