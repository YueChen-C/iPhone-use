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

    func testReadUsesOnlyPullPreservesBytesAndAcceptsRichTextWithPlainFallback() throws {
        let original = "  中文，测试！🙂\r\n\n👩🏽‍💻e\u{301}\t "
        let variants: [(String, String.Encoding)] = [
            (type, .utf8), ("public.plain-text", .utf8), ("public.utf16-plain-text", .utf16LittleEndian),
            ("public.utf16-external-plain-text", .utf16),
        ]
        for (uti, encoding) in variants {
            let bytes = try XCTUnwrap(original.data(using: encoding))
            var calls = 0
            let result = try USBPasteboard.readText { request in
                guard case .text("PULL") = request["command"], case .text("general") = request["pasteboardName"],
                      case .dictionary(let policy) = request["dataPolicy"] else { throw USBPasteboard.Failure.readFailed }
                XCTAssertEqual(Array(policy.keys), [calls == 0 ? "allPromised" : "allResolved"])
                calls += 1
                var item: [String: Any] = ["types": ["public.html", uti]]
                if calls == 2 { item["data"] = [uti: ["data": bytes], "public.html": ["data": Data("<b>x</b>".utf8)]] }
                return ["command": "PULL_REPLY", "pasteboard": ["items": [item],
                    "metadata": ["pasteboardName": "general", "changeCount": Int64(33)]]]
            }
            XCTAssertEqual(calls, 2)
            XCTAssertEqual(Data(result.utf8), Data(original.utf8))
        }
    }

    func testReadRejectsEmptyNonTextAndMultipleItemsBeforeResolvingData() {
        let items: [[[String: Any]]] = [[], [["types": ["public.png"]]], [["types": [type]], ["types": [type]]]]
        for entries in items {
            var calls = 0
            XCTAssertThrowsError(try USBPasteboard.readText { _ in
                calls += 1
                return ["command": "PULL_REPLY", "pasteboard": ["items": entries,
                    "metadata": ["pasteboardName": "general", "changeCount": Int64(33)]]]
            }) { XCTAssertEqual($0 as? USBPasteboard.Failure, .noText) }
            XCTAssertEqual(calls, 1)
        }
    }

    func testReadRejectsStaleInvalidAndOversizedContentsWithoutRetryOrTruncation() throws {
        func read(_ last: [String: Any]) throws -> String {
            var calls = 0
            defer { XCTAssertEqual(calls, 2) }
            return try USBPasteboard.readText { _ in
                calls += 1
                return calls == 1 ? reply("PULL_REPLY") : last
            }
        }
        for invalid in [reply("PULL_REPLY", count: 10, bytes: sample), reply("PULL_REPLY", name: "other", bytes: sample),
                        reply("SET_REPLY", bytes: sample), reply("PULL_REPLY"), reply("PULL_REPLY", bytes: Data([0xff])),
                        reply("PULL_REPLY", bytes: Data())] {
            XCTAssertThrowsError(try read(invalid))
        }
        let limit = Data(repeating: 65, count: USBRemoteXPC.maximumFrameBytes)
        XCTAssertEqual(try read(reply("PULL_REPLY", bytes: limit)).utf8.count, limit.count)
        XCTAssertThrowsError(try read(reply("PULL_REPLY", bytes: limit + Data([65])))) {
            XCTAssertEqual($0 as? USBPasteboard.Failure, .readTooLarge)
        }
        XCTAssertThrowsError(try USBPasteboardWorker.read(device: device, isCurrent: { false })) {
            XCTAssertEqual($0 as? USBPasteboard.Failure, .invalidIdentity)
        }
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
