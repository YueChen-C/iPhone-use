import Darwin
import Foundation

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == USBTouchWorker.argument {
    exit(USBTouchWorker.run(physicalID: CommandLine.arguments[2]))
}
func require(_ condition: Bool, _ message: String) throws {
    guard condition else { throw AXDTX.Failure(message) }
}
func wait(_ message: String, _ predicate: () -> Bool) throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 7
    while !predicate(), ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.002) }
    try require(predicate(), message)
}
func state(_ controller: USBInputController, _ device: Device) -> String {
    controller.status(device)["state"] as? String ?? "ble"
}
let mode = CommandLine.arguments.dropFirst().first ?? "normal"
try require(["normal", "backpressure", "held-pointer", "queued-key", "usb-release-failure", "buttons", "without-buttons", "button-release-failure", "version-gate", "launch-usb", "late-binding"].contains(mode), "unknown mode")
let controller = USBInputController(), hid = HIDPeripheral.shared
let pause = InputPause()
let a = Device(id: ["usb-release-failure", "without-buttons", "button-release-failure"].contains(mode) ? mode : "target", screen: ScreenCaptureSession())
let b = Device(id: "peer", screen: ScreenCaptureSession())
let hostA = UUID(), hostB = UUID()
func input(_ device: Device, _ host: UUID, controller: USBInputController = controller) -> DeviceInput {
    let session = hid.subscribe(host), generation = controller.generation(device.id)
    let input = DeviceInput(host: host, session: session,
                            inputIsAllowed: { controller.permitsBLE(device.id, generation: generation) },
                            sleep: { _ in if device.id == a.id { pause.pause() } })
    DeviceRegistry.shared.retain(input, for: device)
    return input
}
if mode == "late-binding" {
    let udid = "00008101-0018242C3400001E"
    let other = "00008101-0018242C3400001F"
    let third = "00008101-0018242C34000020"
    let target = Device(id: UUID().uuidString, screen: ScreenCaptureSession(pinnedUDID: udid))
    let explicit = Device(id: UUID().uuidString, screen: ScreenCaptureSession(pinnedUDID: other))
    let conflicting = Device(id: UUID().uuidString, screen: ScreenCaptureSession(pinnedUDID: third))
    let previous = input(target, hostA)
    _ = input(explicit, hostB)
    _ = input(conflicting, UUID())
    USBPhysicalIdentity.shared.bind(conflicting.id, to: other)
    try require(controller.pointerSystem(for: target.screen, udid: udid).pending,
                "published identity was treated as a failed version read before inspection")
    DDIReviewClient.metadataPause.arm()
    controller.captureDidChange()
    try require(DDIReviewClient.metadataPause.entered.wait(timeout: .now() + 3) == .success, "inspection missing")
    for _ in 0..<3 { controller.captureDidChange() }
    try require(controller.pointerSystem(for: target.screen, udid: udid).pending && DDIReviewClient.inspections(udid) == 1,
                "pending inspection was lost or repeated")
    DDIReviewClient.metadataPause.open()
    try wait("metadata reads did not finish") {
        [(target, udid), (explicit, other), (conflicting, third)].allSatisfy { device, phone in
            let inspection = controller.pointerSystem(for: device.screen, udid: phone)
            return !inspection.pending && inspection.version?.version == "26.5"
        }
    }
    try require(controller.selected(target.id) == .ble && controller.permitsBLE(target.id, generation: nil),
                "unbound capture switched to USB before identity publication")
    try controller.select(.ble, device: explicit)
    try wait("explicit BLE not active") { controller.permitsBLE(explicit.id, generation: nil) }
    let resolution = USBPhysicalIdentity.shared.resolutionPause
    resolution.arm()
    USBPhysicalIdentity.shared.bind(target.id, to: udid)
    USBPhysicalIdentity.shared.bind(explicit.id, to: other)
    for _ in 0..<3 { controller.captureDidChange() }
    try require(resolution.entered.wait(timeout: .now() + 3) == .success, "missing identity resolution")
    try require(!controller.permitsBluetoothReconnect(target.id) && controller.selected(target.id) == .ble,
                "BLE wake or USB default before identity resolution completed")
    resolution.open()
    try wait("late binding did not prepare the default USB route") { controller.input(target)?.isReady == true }
    try require(previous.isRetired && controller.permitsBLE(explicit.id, generation: nil),
                "default bypassed retirement or overrode the explicit choice")
    try require(controller.selected(conflicting.id) == .ble && DDIReviewClient.inspections(other) == 1,
                "conflicting capture binding reached USB preflight")
    try require(DDIReviewClient.inspections(udid) == 2, "expected one metadata read and one USB preflight")
    try require(controller.stop(), "late-binding USB stop")
    print("mode=late-binding deferred=true explicitBLEPreserved=true hardware=simulated")
    exit(0)
}
if mode == "launch-usb" {
    let targetUDID = "00008101-0018242C3400001E"
    let id = "55CF8322-ED1A-4F7F-994E-BFB58571C45E"
    let target = Device(id: id, screen: ScreenCaptureSession())
    let suite = "iphone-use-routing-launch-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let preferences = InputBackendPreferences(defaults: defaults)
    preferences.save(.ble, physicalID: id)
    preferences.save(.ble, physicalID: b.id)
    let launch = USBInputController(preferences: preferences)
    let old = input(target, hostA, controller: launch)
    let peer = input(b, hostB, controller: launch)
    let capture = ScreenCaptureManager.shared
    capture.setVerified(false, for: id)
    try launch.selectAtLaunch(physicalID: targetUDID.lowercased())
    launch.captureDidChange()
    try require(launch.selected(id) == .ble && launch.selected(targetUDID) == .ble,
                "launch choice must await an opaque capture binding")
    USBPhysicalIdentity.shared.bind(id, to: targetUDID)
    launch.captureDidChange()
    try require(launch.selected(id) == .ble && launch.input(target) == nil,
                "a provisional capture must not activate the launch choice")
    capture.setVerified(true, for: id)
    launch.captureDidChange()
    try wait("verified target did not reach USB ready") { launch.input(target)?.isReady == true }
    try require(old.isRetired && !peer.isRetired && launch.selected(b.id) == .ble && preferences.load()[id] == .ble,
                "launch should affect only the target and only this process")
    try launch.select(.ble, device: target)
    try wait("explicit BLE return") { launch.permitsBLE(id, generation: nil) }
    launch.captureDidChange()
    try require(launch.selected(id) == .ble, "capture refresh replayed the startup request")
    let pendingID = UUID().uuidString
    let pendingDevice = Device(id: pendingID, screen: ScreenCaptureSession())
    capture.setVerified(false, for: pendingID)
    try require(launch.applyDefault(physicalID: pendingID, version: "26.5"), "default USB route")
    launch.refresh(pendingDevice)
    try require(launch.status(pendingDevice)["state"] as? String == "identityUnverified",
                "unverified USB capture reported stuck preparing instead of identityUnverified")
    try require(launch.stop(), "launch USB stop")
    defaults.removePersistentDomain(forName: suite)
    print("mode=launch-usb opaqueCapture=true verifiedTargetOnly=true preferencePreserved=true hardware=simulated")
    exit(0)
}
if mode == "version-gate" {
    let id = "00008101-0018242C3400001E"
    let first = Device(id: id, screen: ScreenCaptureSession())
    _ = try controller.checkSelection(.ble, id: id)
    for _ in 0..<5 { controller.captureDidChange() }
    try wait("BLE inspection missing") { !controller.pointerSystem(for: first.screen, udid: id).pending }
    for _ in 0..<10 {
        try require(controller.pointerSystem(for: first.screen, udid: id).version?.version == "26.5"
            && controller.selected(id) == .ble, "version read changed explicit BLE route")
    }
    try require(DDIReviewClient.inspections(id) == 1, "unexpected repeat inspection")
    let second = Device(id: id, screen: ScreenCaptureSession())
    controller.captureDidChange()
    try wait("new attachment did not refresh") { !controller.pointerSystem(for: second.screen, udid: id).pending }
    try require(DDIReviewClient.inspections(id) == 2 && controller.pointerSystem(for: first.screen, udid: id).version == nil
        && controller.pointerSystem(for: second.screen, udid: "other").version == nil, "stale version survived replacement")
    let root = ProcessInfo.processInfo.environment["INPUT_ROUTING_FIXTURE_ROOT"]!
    for (id, status) in [("ios15", 400), ("ios16", 400), ("unknown-version", 503), ("inspection-failure", 503)] {
        let device = Device(id: id, screen: ScreenCaptureSession()), host = UUID()
        let ble = input(device, host), generation = controller.generation(id)
        try ble.key("a", modifiers: [])
        do {
            try controller.select(.usb, device: device)
            throw AXDTX.Failure("incompatible USB selection accepted")
        } catch let error as USBInputFailure {
            try require(error.httpStatus == status && !error.mayHaveExecuted, "version rejection evidence")
        }
        try require(controller.selected(id) == .ble && controller.generation(id) == generation
                    && controller.permitsBLE(id, generation: generation) && !ble.isRetired
                    && controller.input(device) == nil, "version rejection changed previous route")
        try ble.key("b", modifiers: [])
        try require(hid.reports(host).count == 4, "rejected selection interrupted BLE")
        try require(!FileManager.default.fileExists(atPath: root + "/" + id + ".transport"),
                    "rejected selection prepared native input")
    }
    let eligible = Device(id: "ios17", screen: ScreenCaptureSession()), host = UUID()
    let ble = input(eligible, host)
    try controller.select(.usb, device: eligible)
    try wait("iOS17 USB readiness") { controller.input(eligible)?.isReady == true }
    try require(ble.isRetired, "eligible USB did not retire BLE")
    try controller.select(.ble, device: eligible)
    try wait("iOS17 explicit BLE return") { controller.permitsBLE(eligible.id, generation: nil) }
    try require(controller.stop(waitTimeout: 6), "version gate stop")
    print("mode=version-gate rejected=4 blePreserved=true ios17Accepted=true hardware=simulated")
    exit(0)
}
let old = input(a, hostA), peer = input(b, hostB)
let captures = ScreenCaptureManager.shared
try require(captures.all.contains { $0.id == a.id && $0 === a.screen }
            && captures.all.contains { $0.id == b.id && $0 === b.screen }, "fixture capture identity table")
try require(DeviceRegistry.shared.all().contains { $0.id == a.id && $0.screen === a.screen }
            && DeviceRegistry.shared.all().contains { $0.id == b.id && $0.screen === b.screen }, "fixture registry table")
let unknownScreen = ScreenCaptureSession()
try require(!captures.isCurrent(unknownScreen) && !captures.permitsPointerAssociation(for: unknownScreen),
            "fixture must reject unregistered captures")
try old.key("a", modifiers: ["cmd"])
try peer.key("b", modifiers: [])
try require(hid.reports(hostA).count == 4 && hid.reports(hostB).count == 2, "initial BLE input")
if mode == "backpressure" { hid.block(hostA, true) }
var heldPoint: Data?
if mode == "held-pointer" {
    old.press(x: 0.2, y: 0.3)
    try wait("accepted BLE down") { hid.reports(hostA).last?.1.first == 1 }
    heldPoint = hid.reports(hostA).last!.1
    hid.block(hostA, true)
    old.drag(x: 0.8, y: 0.9)
    try wait("queued BLE motion") { hid.pending(hostA) > 0 }
}
let beforeQueuedKey = hid.reports(hostA).count
if mode == "queued-key" {
    pause.arm()
    try require(old.keyFromKeyboard("a"), "initial window key")
    try require(pause.entered.wait(timeout: .now() + 7) == .success, "key pacing boundary")
    try require(old.keyFromKeyboard("v", modifiers: ["cmd"]), "queued window shortcut")
}
try controller.select(.usb, device: a)
try require(!controller.permitsBLE(a.id, generation: nil), "BLE admission must close synchronously")
if mode == "queued-key" { pause.open() }
if mode == "backpressure" || mode == "held-pointer" {
    try wait("failed release gate") { state(controller, a) == "failed" }
    try require(controller.input(a) == nil && hid.pending(hostA) > 0, "USB activated before BLE drain")
    try peer.key("c", modifiers: [])
    try require(hid.reports(hostB).count == 4, "peer blocked by target backpressure")
    hid.block(hostA, false)
    try controller.select(.usb, device: a)
}
try wait("USB readiness") { controller.input(a)?.isReady == true }
try require(old.isRetired && controller.selected(b.id) == .ble, "old BLE retired/peer selection")
if let heldPoint {
    let pointers = hid.reports(hostA).filter { $0.0 == .absolutePointer }
    var releasedPoint = heldPoint; releasedPoint[0] = 0
    try require(pointers.count == 3 && pointers.last!.1 == releasedPoint,
                "stale motion accepted or BLE released at wrong position")
    print("heldPointer lastAcceptedRelease=true staleMotionDropped=true")
}
if mode == "queued-key" {
    let reports = Array(hid.reports(hostA).dropFirst(beforeQueuedKey))
    try require(!pause.timedOut && reports.count == 5 && reports[0].0 == .keyboard
                && reports[0].1 == Data(HIDReportPayload.keyboard(code: KeyboardMap.code(for: "a")!))
                && reports.dropFirst().allSatisfy { $0.1.allSatisfy { $0 == 0 } },
                "queued shortcut escaped invalidation")
    print("queuedKeyboard oldPressDropped=true neutralReleaseDrained=true")
}
let cutoff = hid.reports(hostA).count
try old.key("v", modifiers: ["cmd"])
old.consumer(0x0223)
try require(hid.reports(hostA).count == cutoff, "retired BLE sent new input")
let usb = controller.input(a)!
try require(usb.isKeyboardReady, "native USB keyboard discovery")
if mode == "usb-release-failure" {
    do { try usb.gesture("tap", points: [.init(x: 0.2, y: 0.3)], duration: 0.02); throw AXDTX.Failure("fault accepted") }
    catch let error as USBInputFailure { try require(error.mayHaveExecuted, "uncertain delivery lost") }
    try controller.select(.ble, device: a)
    try wait("USB missing release gate") { state(controller, a) == "failed" }
    try require(!controller.permitsBLE(a.id, generation: nil), "unconfirmed USB release enabled BLE")
    try require(controller.selected(b.id) == .ble && peer.isBluetoothReady
                && hid.reports(hostB).count == 2, "USB fault changed peer route or reports")
    try require(!controller.stop(waitTimeout: 6), "failed release was marked clean")
    print("mode=usb-release-failure uncertain=true bleAllowed=false stop=false peerUnchanged=true hardware=simulated")
    exit(0)
}
if mode == "without-buttons" {
    try require(!usb.isButtonsReady && usb.isKeyboardReady, "optional Indigo degraded keyboard")
    do { try usb.button(.home); throw AXDTX.Failure("unsupported button accepted") }
    catch let error as USBInputFailure { try require(!error.mayHaveExecuted, "missing service dispatched input") }
    try require(usb.isReady && !usb.buttonFromWindow(.home), "missing Indigo retired healthy worker")
    print("buttons absent=true touchKeyboardReady=true noFallback=true")
}
if mode == "buttons" || mode == "button-release-failure" {
    try require(usb.isButtonsReady, "Indigo capability missing")
    if mode == "button-release-failure" {
        do { try usb.button(.home); throw AXDTX.Failure("button release fault accepted") }
        catch let error as USBInputFailure { try require(error.mayHaveExecuted, "button uncertainty lost") }
        try controller.select(.ble, device: a)
        try wait("button release gate") { state(controller, a) == "failed" }
        try require(!controller.permitsBLE(a.id, generation: nil) && !controller.stop(waitTimeout: 6), "button release failed open")
        print("buttons uncertain=true releaseUnconfirmed=true bleAllowed=false hardware=simulated")
        exit(0)
    }
    try require(usb.down(.init(x: 0.4, y: 0.5)), "held pointer")
    try require(!usb.buttonFromWindow(.home), "button queued behind held pointer")
    do { try usb.button(.home); throw AXDTX.Failure("button accepted while held") }
    catch let error as USBInputFailure { try require(!error.mayHaveExecuted, "busy button sent") }
    usb.up(.init(x: 0.4, y: 0.5))
    // Queue serialization drains up/PING before the synchronous button.
    var admitted = false
    try wait("window release") {
        if !admitted { admitted = usb.buttonFromWindow(.home) }
        return admitted
    }
    // Next sync operation drains that one admitted window button.
    try usb.button(.volumeUp); try usb.button(.volumeDown); try usb.button(.power)
    let expired = DispatchSemaphore(value: 0)
    var expiredSafely = false
    try require(usb.buttonFromWindow(.home), "first window button refused")
    try require(usb.buttonFromWindow(.volumeUp) { result in
        if case .failure(let failure as USBInputFailure) = result {
            expiredSafely = !failure.mayHaveExecuted
        }
        expired.signal()
    }, "queued window button refused")
    try require(expired.wait(timeout: .now() + 7) == .success && expiredSafely, "expired window button replayed")
    print("buttons home=true power=true volume=true heldPointerRejected=true queuedExpired=true hardware=simulated")
}
try usb.gesture("tap", points: [.init(x: 0.2, y: 0.3)], duration: 0.02)
if mode == "normal" {
    do {
        try usb.paste { _, _ in throw DeviceError("clipboard verification failed") }
        throw AXDTX.Failure("failed clipboard unexpectedly pasted")
    } catch is DeviceError {}
    try require(usb.isKeyboardReady, "clipboard failure retired the keyboard")
    try usb.paste { keyboardID, current in
        try require(keyboardID == a.id && current(), "clipboard preparation lost the keyboard identity")
    }
} else {
    try usb.key("v", modifiers: ["cmd"])
}
let root = ProcessInfo.processInfo.environment["INPUT_ROUTING_FIXTURE_ROOT"]!
let transport = URL(fileURLWithPath: root).appendingPathComponent(a.id + ".transport")
let nativeReports = try String(contentsOf: transport, encoding: .utf8)
try require(nativeReports.contains("surface:7 report:") && nativeReports.contains("surface:8 report:"),
            "touch/keyboard did not share native worker")
if mode == "buttons" {
    let buttonReports = nativeReports.split(separator: "\n").filter { $0.hasPrefix("button:") }.map(String.init)
    let expected = [USBHardwareButton.home, .volumeUp, .volumeDown, .power, .home].flatMap { button in
        ["button:12:\(button.usage):1", "button:12:\(button.usage):2"]
    }
    try require(buttonReports == expected, "Indigo button sequence or mapping mismatch")
    try require(hid.reports(hostA).count == cutoff, "USB buttons escaped to BLE")
}
let keyboardReports = nativeReports.split(separator: "\n").filter { $0.hasPrefix("surface:8 report:") }
let stroke = try USBKeyboardRequest.key("v", modifiers: ["cmd"])
let expectedKeys = try [USBKeyboardReport.encode(modifiers: stroke.modifiers),
                        USBKeyboardReport.encode(code: stroke.code, modifiers: stroke.modifiers),
                        USBKeyboardReport.encode(modifiers: stroke.modifiers), USBKeyboardReport.encode()]
try require(keyboardReports.map(String.init) == expectedKeys.map { "surface:8 report:" + $0.base64EncodedString() },
            "native USB shortcut press/release bytes")
try controller.select(.ble, device: a)
try wait("explicit BLE return") { controller.permitsBLE(a.id, generation: nil) }
try require(!usb.isReady, "old USB revived")
let afterRetirement = try String(contentsOf: transport, encoding: .utf8)
do {
    try usb.key("enter", modifiers: [])
    throw AXDTX.Failure("retired USB key accepted")
} catch let error as USBInputFailure {
    try require(!error.mayHaveExecuted, "retired key dispatch evidence")
}
do {
    try usb.button(.home)
    throw AXDTX.Failure("retired USB button accepted")
} catch let error as USBInputFailure {
    try require(!error.mayHaveExecuted, "retired button dispatch evidence")
}
try require(try String(contentsOf: transport, encoding: .utf8) == afterRetirement, "retired USB sent input")
let fresh = input(a, hostA)
try fresh.key("enter", modifiers: [])
try require(hid.reports(hostA).count >= cutoff + 2, "BLE did not resume")
try peer.key("d", modifiers: [])
try require(hid.reports(hostB).count == (["backpressure", "held-pointer"].contains(mode) ? 6 : 4), "peer route changed")
try require(controller.stop(waitTimeout: 6), "clean stop")
try require(!controller.permitsBLE(a.id, generation: nil) && !controller.permitsBLE(b.id, generation: nil), "shutdown admission")
print("mode=\(mode) bleToUSB=true oldBLEBlocked=true usbKeyboard=true usbToBLE=true oldUSBBlocked=true peerIsolated=true stop=true hardware=simulated")
if mode == "normal" {
    // Exercise the production worker with a real pipe EOF, not a fake release.
    let child = Process(), stdin = Pipe(), stdout = Pipe()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = [USBTouchWorker.argument, "eof"]
    child.standardInput = stdin; child.standardOutput = stdout; child.standardError = FileHandle.nullDevice
    try child.run()
    try stdin.fileHandleForWriting.close()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    child.waitUntilExit()
    let events = try output.split(separator: 10).map {
        (try JSONSerialization.jsonObject(with: Data($0)) as? [String: Any])?["event"] as? String
    }
    try require(child.terminationReason == .exit && child.terminationStatus == 0
                && events == ["ready", "released"], "worker must confirm EOF release exactly once")
    print("workerEOF releaseEvents=1 exit=0 hardware=simulated")
}
