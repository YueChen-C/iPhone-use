import Foundation

// Offline UI export never starts DDI ownership, Bluetooth, capture, or HTTP.
if CommandLine.arguments.dropFirst().first == "--workbench-preview" {
    exit(WorkbenchPreview.run(arguments: Array(CommandLine.arguments.dropFirst(2))))
}

// Held for the full lifetime of every non-management entry, including MCP,
// AX and screenshot helpers. Acquire before any entry can start device work:
// legacy-process discovery alone cannot stop an owner starting after its scan.
var ddiInputLease: DDIProcessLease?

// DDI management is explicit and local; it never starts GUI or input.
if CommandLine.arguments.dropFirst().first == "ddi" {
    exit(DDIManagementCLI.run(arguments: Array(CommandLine.arguments.dropFirst(2))))
}

do { ddiInputLease = try DDIInputAdmission.acquire(arguments: Array(CommandLine.arguments.dropFirst())) }
catch {
    if CommandLine.arguments.dropFirst().first == USBTouchWorker.argument {
        USBTouchWorker.emit(["event": "failed", "error": "\(error)", "replayAllowed": false])
    } else {
        FileHandle.standardError.write(Data("\(error)\n".utf8))
    }
    exit(78)
}

// The desktop setup button starts the pinned DDI installer. This
// bounded child has no AppKit, HTTP, capture or input entry points.
if CommandLine.arguments.dropFirst().first == DDIFirstMount.argument {
    guard let ddiInputLease else { exit(78) }
    exit(DDIFirstMount.run(arguments: Array(CommandLine.arguments.dropFirst(2)), inputLease: ddiInputLease))
}

if CommandLine.arguments.dropFirst().first == USBPasteboardWorker.readArgument {
    guard let ddiInputLease, CommandLine.arguments.count == 3 else { exit(64) }
    exit(USBPasteboardWorker.run(device: CommandLine.arguments[2], length: nil, lease: ddiInputLease))
}

if CommandLine.arguments.dropFirst().first == USBPasteboardWorker.argument {
    guard let ddiInputLease, CommandLine.arguments.count == 4,
          let length = Int(CommandLine.arguments[3]) else { exit(64) }
    exit(USBPasteboardWorker.run(device: CommandLine.arguments[2], length: length, lease: ddiInputLease))
}

// Native USB control runs in this executable, isolated from AppKit/BLE/capture.
if CommandLine.arguments.dropFirst().first == USBTouchWorker.argument {
    guard CommandLine.arguments.count == 3 else { exit(64) }
    let physicalID = CommandLine.arguments[2]
    do {
        guard let ddiInputLease else { exit(78) }
        let lease = try ddiInputLease.deviceService(physicalID: physicalID, exclusive: false)
        exit(withExtendedLifetime(lease) { USBTouchWorker.run(physicalID: physicalID) })
    } catch {
        USBTouchWorker.emit(["event": "unprepared", "physicalID": physicalID, "inputSent": false])
        USBTouchWorker.emit(USBPreparationFailure(.unknown, String(describing: error)).workerEvent)
        exit(78)
    }
}

// An opt-in, read-only listener for validating AX without a second BLE/capture owner.
if CommandLine.arguments.dropFirst().first == "--ax-server" {
    guard CommandLine.arguments.count == 4, let port = UInt16(CommandLine.arguments[3]), port > 0 else { exit(64) }
    do { try AXTreeEndpoint.serve(device: CommandLine.arguments[2], port: port) }
    catch { FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(70) }
    exit(0)
}

if CommandLine.arguments.dropFirst().first == NativeAXTree.workerArgument {
    guard CommandLine.arguments.count == 5, ["0", "1", "foreground"].contains(CommandLine.arguments[4]) else { exit(64) }
    let device = CommandLine.arguments[2]
    let foregroundOnly = CommandLine.arguments[4] == "foreground"
    let output = URL(fileURLWithPath: CommandLine.arguments[3])
    if foregroundOnly {
        do {
            guard let ddiInputLease else { exit(78) }
            let lease = try ddiInputLease.deviceService(physicalID: device, exclusive: false)
            exit(withExtendedLifetime(lease) { NativeAXTree.write(device: device, output: output, includeOffscreen: false, foregroundOnly: true) })
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(78)
        }
    }
    exit(NativeAXTree.write(device: device, output: output, includeOffscreen: CommandLine.arguments[4] == "1"))
}

// App management runs on an isolated, exact-device Apple service.
if CommandLine.arguments.dropFirst().first == NativeAppManagement.workerArgument {
    guard let ddiInputLease else { exit(78) }
    exit(NativeAppManagement.worker(Array(CommandLine.arguments.dropFirst(2)), lease: ddiInputLease))
}

// Keep potentially blocking system device calls outside the GUI/capture process.
// This worker starts neither AppKit, Bluetooth nor the HTTP server.
if CommandLine.arguments.dropFirst().first == USBIdentityScreenshot.workerArgument {
    guard CommandLine.arguments.count == 4 else { exit(USBIdentityScreenshot.failedExitCode) }
    exit(
        USBIdentityScreenshot.write(
            physicalID: CommandLine.arguments[2], output: URL(fileURLWithPath: CommandLine.arguments[3])))
}

if CommandLine.arguments.dropFirst().first == "mcp" {
    MCPServer.run()
}

Application.run()
