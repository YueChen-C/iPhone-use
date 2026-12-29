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
        case noText, readTooLarge, readFailed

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
            case .noText: return strings.usbClipboardNoText
            case .readTooLarge: return strings.usbClipboardTooLarge
            case .readFailed: return strings.usbClipboardFailed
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

    private static func snapshot(_ reply: Object, command: String) throws -> (count: Int64, items: [Object]) {
        guard reply["command"] as? String == command, reply["error"] == nil,
              let board = reply["pasteboard"] as? Object, let metadata = board["metadata"] as? Object,
              metadata["pasteboardName"] as? String == "general", let count = metadata["changeCount"] as? Int64,
              let items = board["items"] as? [Object] else { throw Failure.unconfirmed }
        return (count, items)
    }

    private static func pull(metadataOnly: Bool, request: (Request) throws -> Object) throws -> (count: Int64, items: [Object]) {
        let policy = metadataOnly ? "allPromised" : "allResolved"
        return try snapshot(request([
            "command": .text("PULL"), "pasteboardName": .text("general"),
            "dataPolicy": .dictionary([policy: .dictionary([:])])
        ]), command: "PULL_REPLY")
    }

    // Inspect the types before resolving data so an image-only clipboard never
    // needs to cross the USB connection. Rich text can include a plain fallback.
    static func readText(request: (Request) throws -> Object) throws -> String {
        let offered = try pull(metadataOnly: true, request: request)
        let plainTypes = [textType, "public.utf16-external-plain-text", "public.utf16-plain-text", "public.plain-text"]
        guard offered.items.count == 1, let types = offered.items[0]["types"] as? [String],
              let type = plainTypes.first(where: types.contains) else { throw Failure.noText }
        let resolved = try pull(metadataOnly: false, request: request)
        guard resolved.count == offered.count, resolved.items.count == 1,
              let resolvedTypes = resolved.items[0]["types"] as? [String], resolvedTypes.contains(type),
              let data = resolved.items[0]["data"] as? [String: Object],
              let bytes = data[type]?["data"] as? Data else { throw Failure.readFailed }
        let encoding: String.Encoding
        switch type {
        case "public.utf16-external-plain-text": encoding = .utf16
        case "public.utf16-plain-text":
            encoding = bytes.starts(with: [0xfe, 0xff]) || bytes.starts(with: [0xff, 0xfe]) ? .utf16 : .utf16LittleEndian
        default: encoding = .utf8
        }
        guard let text = String(data: bytes, encoding: encoding) else { throw Failure.readFailed }
        guard !text.isEmpty else { throw Failure.noText }
        guard text.utf8.count <= USBRemoteXPC.maximumFrameBytes else { throw Failure.readTooLarge }
        return text
    }

    static func writeAndVerify(_ bytes: Data, request: (Request) throws -> Object) throws {
        let written = try snapshot(request(setRequest(bytes)), command: "SET_REPLY")
        guard written.items.count == 1, written.items[0]["types"] as? [String] == [textType] else { throw Failure.unconfirmed }
        let read = try pull(metadataOnly: false, request: request)
        guard written.count == read.count, read.items.count == 1, read.items[0]["types"] as? [String] == [textType],
              let data = read.items[0]["data"] as? [String: Object],
              let actual = data[textType]?["data"] as? Data, actual == bytes else { throw Failure.unconfirmed }
    }
}

/// The child discovers the device before asking for text. A cancelled window
/// can abandon discovery without ever giving the child a payload to write.
enum USBPasteboardWorker {
    static let argument = "--usb-pasteboard-write"
    static let readArgument = "--usb-pasteboard-read"
    private static let ready = Data([1])
    private static let identityFailure: Int32 = 65
    private static let unavailable: Int32 = 69
    private static let unconfirmed: Int32 = 70
    private static let noText: Int32 = 71
    private static let tooLarge: Int32 = 72

    static func run(device: String, length: Int?, lease: DDIProcessLease) -> Int32 {
        guard NativeDDIInspection.canonicalUDID(device) == device else { return 64 }
        if let length, !(1...USBRemoteXPC.maximumFrameBytes).contains(length) { return 64 }
        signal(SIGPIPE, SIG_IGN)
        alarm(15)
        do {
            let serviceLease = try lease.deviceService(physicalID: device, exclusive: false)
            return try withExtendedLifetime(serviceLease) {
                let client = try USBPasteboard.connect(device: device)
                guard let length else {
                    do {
                        let text = try USBPasteboard.readText(request: client.request)
                        try FileHandle.standardOutput.write(contentsOf: Data(text.utf8))
                        return 0
                    } catch USBPasteboard.Failure.noText { return noText }
                    catch USBPasteboard.Failure.readTooLarge { return tooLarge }
                    catch { return unconfirmed }
                }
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

    static func read(device: String, isCurrent: @escaping () -> Bool) throws -> String {
        guard NativeDDIInspection.canonicalUDID(device) == device, isCurrent() else { throw USBPasteboard.Failure.invalidIdentity }
        guard let executable = Bundle.main.executableURL else { throw USBPasteboard.Failure.unavailable }
        let process = Process(), output = Pipe()
        let reader = output.fileHandleForReading
        defer { try? reader.close() }
        process.executableURL = executable
        process.arguments = [readArgument, device]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Drain during the wait, even on hosts with a small pipe buffer. The
        // child emits only the bounded UTF-8 payload, never a diagnostic line.
        var bytes = Data()
        let completed = try process.run(timeout: 10) {
            guard isCurrent() else {
                if process.isRunning { process.terminate() }
                return
            }
            var status = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            if poll(&status, 1, 0) > 0, status.revents & Int16(POLLIN) != 0,
               let chunk = try? reader.read(upToCount: USBRemoteXPC.maximumFrameBytes) {
                bytes.append(chunk)
            }
        }
        guard isCurrent() else { throw USBPasteboard.Failure.invalidIdentity }
        guard completed, process.terminationReason == .exit else { throw USBPasteboard.Failure.unavailable }
        switch process.terminationStatus {
        case identityFailure: throw USBPasteboard.Failure.invalidIdentity
        case noText: throw USBPasteboard.Failure.noText
        case tooLarge: throw USBPasteboard.Failure.readTooLarge
        case unconfirmed: throw USBPasteboard.Failure.readFailed
        case 0: break
        default: throw USBPasteboard.Failure.unavailable
        }
        if let tail = try reader.readToEnd() { bytes.append(tail) }
        guard !bytes.isEmpty, bytes.count <= USBRemoteXPC.maximumFrameBytes,
              let text = String(data: bytes, encoding: .utf8) else { throw USBPasteboard.Failure.readFailed }
        return text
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
    // Reserve the same physical phone across Workbench and HTTP reads, writes,
    // and the optional paste shortcut, even when there is no keyboard queue.
    private static let lock = NSLock()
    private static var transferring: Set<String> = []

    static func withExclusiveTransfer<T>(on udid: String, perform: () throws -> T) throws -> T {
        guard lock.withLock({ transferring.insert(udid).inserted }) else { throw Failure.busy }
        defer { lock.withLock { _ = transferring.remove(udid) } }
        return try perform()
    }

    private static func withPhone<T>(_ device: Device, current: @escaping () -> Bool,
                                     perform: (String, @escaping () -> Bool) throws -> T) throws -> T {
        let identities = USBPhysicalIdentity.shared
        let manager = ScreenCaptureManager.shared
        guard let udid = try? identities.udid(for: device.id), manager.profileIdentity(for: device.screen) == udid else {
            throw Failure.invalidIdentity
        }
        let samePhone = {
            current() && manager.profileIdentity(for: device.screen) == udid && identities.knownUDID(for: device.id) == udid
        }
        return try withExclusiveTransfer(on: udid) { try perform(udid, samePhone) }
    }

    static func read(from device: Device, current: @escaping () -> Bool) throws -> String {
        try withPhone(device, current: current) { udid, samePhone in
            try USBPasteboardWorker.read(device: udid, isCurrent: samePhone)
        }
    }

    static func transfer(_ text: String, to device: Device, copyOnly: Bool, backend: InputBackendKind,
                         usbInput: USBDeviceInput?, input: DeviceInput?, current: @escaping () -> Bool) throws {
        try withPhone(device, current: current) { udid, samePhone in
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
