import XCTest
@testable import iPhoneUse

final class USBPasteboardTests: XCTestCase {
    private let device = "00008101-0000000000000001"
    private let type = "public.utf8-plain-text"
    private let sample = Data("中文，测试！USB 123？🙂\n第二行：你好。👩🏽‍💻e\u{301}".utf8)

    func testDiscoveryRequiresTheSelectedPhoneAndAdvertisedServiceVersion() throws {
        func peer(port: String = "52882", version: NSNumber = 1, remote: Bool = true,
                  features: [String] = [USBPasteboard.feature]) -> [String: Any] {
            let attributes: [String: Any] = ["UsesRemoteXPC": remote, "Features": features, "ServiceVersion": version]
            return ["Properties": ["UniqueDeviceID": device],
                    "Services": [USBPasteboard.service: ["Port": port, "Properties": attributes]]]
        }
        XCTAssertEqual(try USBPasteboard.port(peer: peer(), device: device), 52882)
        XCTAssertThrowsError(try USBPasteboard.port(peer: peer(), device: "00008101-0000000000000002"))
        XCTAssertThrowsError(try USBPasteboard.port(peer: peer(), device: "00008101"))
        for unsupported in [peer(port: "0"), peer(port: "65536"), peer(version: 2), peer(version: 1.5),
                            peer(remote: false), peer(features: []), [:]] {
            XCTAssertThrowsError(try USBPasteboard.port(peer: unsupported, device: device))
        }
    }

    private func reply(_ command: String, count: Int64 = 9, name: String = "general", bytes: Data? = nil) -> [String: Any] {
        var item: [String: Any] = ["types": [type]]
        if let bytes { item["data"] = [type: ["data": bytes]] }
        let metadata: [String: Any] = ["pasteboardName": name, "changeCount": count]
        return ["command": command, "pasteboard": ["metadata": metadata, "items": [item]]]
    }

    func testExactUnicodeUsesInlineBytesAndVerifiesTheResolvedRepresentation() throws {
        var commands: [String] = []
        try USBPasteboard.writeAndVerify(sample) { request in
            guard case .text(let command) = request["command"],
                  case .text("general") = request["pasteboardName"] else { throw USBPasteboard.Failure.unconfirmed }
            commands.append(command)
            switch command {
            case "SET":
                guard case .array(let items) = request["items"], items.count == 1,
                      case .dictionary(let item) = items[0], case .array(let types) = item["types"],
                      types.count == 1, case .text(let uti) = types[0],
                      case .dictionary(let representations) = item["data"],
                      case .dictionary(let representation) = representations[type],
                      case .data(let actual) = representation["data"] else { throw USBPasteboard.Failure.unconfirmed }
                XCTAssertEqual(uti, type)
                XCTAssertEqual(actual, sample)
                return reply("SET_REPLY")
            case "PULL":
                guard case .dictionary(let policy) = request["dataPolicy"],
                      case .dictionary = policy["allResolved"] else { throw USBPasteboard.Failure.unconfirmed }
                return reply("PULL_REPLY", bytes: sample)
            default: throw USBPasteboard.Failure.unconfirmed
            }
        }
        XCTAssertEqual(commands, ["SET", "PULL"])
    }

    func testChangeOfBoardRevisionOrBytesPreventsPasteWithoutRetry() {
        let normalized = String(decoding: sample, as: UTF8.self).precomposedStringWithCanonicalMapping
        for read in [reply("PULL_REPLY", count: 10, bytes: sample), reply("PULL_REPLY", name: "another", bytes: sample),
                     reply("PULL_REPLY", bytes: Data(normalized.utf8)), reply("PULL_REPLY"), reply("RESOLVE", bytes: sample)] {
            var calls = 0
            XCTAssertThrowsError(try USBPasteboard.writeAndVerify(sample) { _ in
                calls += 1
                return calls == 1 ? reply("SET_REPLY") : read
            })
            XCTAssertEqual(calls, 2)
        }
        var attempts = 0
        XCTAssertThrowsError(try USBPasteboard.writeAndVerify(sample) { _ in
            attempts += 1
            return ["error": "unavailable"]
        })
        XCTAssertEqual(attempts, 1)
    }

    func testPreflightIncludesFrameOverheadAndRefusesEmptyWrites() throws {
        _ = try USBPasteboard.setRequest(Data(String(repeating: "字", count: 4096).utf8))
        for bytes in [Data(), Data(repeating: 65, count: USBRemoteXPC.maximumFrameBytes),
                      Data(String(repeating: "字", count: 6000).utf8)] {
            XCTAssertThrowsError(try USBPasteboard.writeAndVerify(bytes) { _ in
                XCTFail("Invalid input touched the phone clipboard")
                return [:]
            })
        }
    }

    func testCopyCannotOverlapPasteOnTheSamePhoneAndFailureReleasesIt() throws {
        XCTAssertThrowsError(try USBPasteboard.withExclusiveTransfer(on: device) {
            XCTAssertThrowsError(try USBPasteboard.withExclusiveTransfer(on: device) {
                XCTFail("Concurrent copy reached the clipboard")
            }) { XCTAssertEqual($0 as? USBPasteboard.Failure, .busy) }
            try USBPasteboard.withExclusiveTransfer(on: "00008101-0000000000000002") {}
            throw USBPasteboard.Failure.unconfirmed
        }) { XCTAssertEqual($0 as? USBPasteboard.Failure, .unconfirmed) }
        try USBPasteboard.withExclusiveTransfer(on: device) {}
    }

    func testBluetoothPasteOnlySendsOneCommandVAfterVerifiedWrite() throws {
        var reports: [[UInt8]] = []
        var allowed = true
        let keyboard = DeviceInput(host: UUID(), session: UUID(), inputIsAllowed: { allowed }, sleep: { _ in },
                                   reportSender: { report, payload in
                                       XCTAssertEqual(report, .keyboard)
                                       reports.append(payload)
                                   }, reportReadiness: { _, _, _ in true })
        XCTAssertThrowsError(try keyboard.paste { _ in throw USBPasteboard.Failure.unconfirmed })
        XCTAssertThrowsError(try keyboard.paste { ready in
            XCTAssertTrue(ready())
            allowed = false
            XCTAssertFalse(ready())
        })
        XCTAssertTrue(reports.isEmpty)
        allowed = true
        try keyboard.paste { ready in
            XCTAssertTrue(ready())
            XCTAssertTrue(reports.isEmpty)
        }
        XCTAssertEqual(reports, [HIDReportPayload.keyboard(modifiers: 8), HIDReportPayload.keyboard(modifiers: 8, code: 0x19),
                                 HIDReportPayload.keyboard(modifiers: 8), HIDReportPayload.keyboard()])
    }
}
