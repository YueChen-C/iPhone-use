import Foundation

/// `iphone-use mcp`: an MCP server over stdio that forwards to the running app's HTTP API.
/// Screenshots are scaled so the long edge is at most `longEdge`; tap and swipe
/// coordinates are read in that scaled image's pixels.
enum MCPServer {
    static let longEdge = 1000
    static var base = URL(string: "http://127.0.0.1:7390")!

    /// This process's language, fetched from the app's /config because the stdio
    /// server is a separate process and cannot read the app's UserDefaults.
    /// Stays English until the app answers, including against older apps that
    /// predate the endpoint. Fetched once per process at initialize/tools/list.
    static var language: AppLanguage = .en
    private static var languageLoaded = false
    private static var devicesCache = DeviceListCache()

    struct DeviceListCache {
        private var data: Data?
        private var expires: TimeInterval = 0
        private var origin: String = ""

        mutating func invalidate() { data = nil }

        func isValid(origin: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
            data != nil && self.origin == origin && now < expires
        }

        mutating func load(
            origin: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
            fresh: Bool = false, fetch: () throws -> Data
        ) throws -> Data {
            if !fresh, self.origin == origin, now < expires, let data { return data }
            invalidate()
            let loaded = try fetch()
            data = loaded
            self.origin = origin
            expires = now + 2
            return loaded
        }
    }

    private static var client: MCPHTTPClient { MCPHTTPClient(base: base, language: language) }

    static func run() -> Never {
        if let port = ProcessInfo.processInfo.environment["IPHONE_USE_PORT"] {
            base = URL(string: "http://127.0.0.1:\(port)")!
        }
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            // Refresh before protocol handling so response(to:) stays free of I/O.
            if let method = message["method"] as? String,
                method == "initialize" || method == "tools/list"
            {
                refreshLanguage()
            }
            if let response = response(to: message, callTool: call) {
                write(response)
            }
        }
        exit(0)
    }

    /// Best-effort: any failure (app down, old app, bad JSON) keeps the previous
    /// language, so an unreachable app never stalls or breaks the handshake.
    private static func refreshLanguage() {
        guard !languageLoaded else { return }
        guard let (data, http) = try? client.get("/config", timeout: 2), http.statusCode == 200,
            let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let parsed = (raw["language"] as? String).flatMap(AppLanguage.init(rawValue:))
        else { return }
        language = parsed
        languageLoaded = true
    }

    /// Builds one JSON-RPC reply. Notifications and malformed envelopes are silent.
    /// Injecting tool execution keeps protocol handling independent of the HTTP bridge.
    static func response(
        to message: [String: Any], callTool: (String, [String: Any]) -> [String: Any]
    ) -> [String: Any]? {
        guard let id = message["id"], let method = message["method"] as? String else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        let result: [String: Any]
        switch method {
        case "initialize":
            result = [
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "iphone-use", "version": "0.2.0"],
                "instructions": StringsMCP(language: language).instructions,
            ]
        case "tools/list":
            // Rebuilt per request so a process that loaded one language at
            // initialize serves a fresher one if the app switched in between.
            result = ["tools": MCPToolCatalog.tools(for: language)]
        case "tools/call":
            result = callTool(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:])
        case "ping":
            result = [:]
        default:
            let error: [String: Any] = ["code": -32601, "message": "method not found: \(method)"]
            return ["jsonrpc": "2.0", "id": id, "error": error]
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    private static func call(_ name: String, _ arguments: [String: Any]) -> [String: Any] {
        let table = StringsMCP(language: language)
        do {
            let observe = arguments["observe"] as? String ?? "full"
            guard arguments["observe"] == nil || arguments["observe"] is String,
                ["full", "ocr_diff", "none"].contains(observe)
            else { throw MCPError("observe must be full, ocr_diff or none") }
            let includeImage: Bool
            if let raw = arguments["include_image"] {
                guard let value = raw as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                    throw MCPError(StringsAPI(language: language).ocrParameterInvalid("include_image"))
                }
                includeImage = value.boolValue
            } else {
                includeImage = true
            }
            let actions: [MCPKeyboardAction]
            if name == "keyboard_sequence" {
                actions = try MCPKeyboardSequence.actions(arguments: arguments, language: language)
            } else {
                let action = try MCPToolRequest.action(
                    named: name, arguments: arguments, longEdge: longEdge, language: language)
                guard name == "list_devices" || name == "screenshot" || action != nil else {
                    return failure(table.unknownTool(name))
                }
                actions = action.map { [.request($0)] } ?? []
            }
            return try MCPAccess.withService(port: base.port ?? 7390, language: language) {
                let fresh = ["list_devices", "rediscover_pointer", "usb_paste_text", "usb_get_clipboard"].contains(name)
                let usedCache = !fresh && devicesCache.isValid(origin: base.absoluteString)
                let data = try devicesCache.load(origin: base.absoluteString, fresh: fresh) {
                    try client.get("/devices").0
                }
                if name == "list_devices" {
                    return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
                }
                // Earlier apps silently ignore both the new flag and the target
                // on /match. Do not send a potentially global probe to them.
                if name == "rediscover_pointer" {
                    guard let capabilities = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          capabilities["supportsPointerRediscovery"] as? Bool == true else {
                        throw MCPError(language == .zh ? "请更新并重启 iPhone Use 以支持单机指针重测。"
                            : "Update and restart iPhone Use to support targeted pointer rediscovery.")
                    }
                }
                let query = (arguments["device"] as? String) ?? (arguments["device_id"] as? String)
                let device: String
                do {
                    device = try resolveDevice(query, data: data)
                } catch {
                    devicesCache.invalidate()
                    guard usedCache else { throw error }
                    let fresh = try devicesCache.load(origin: base.absoluteString) { try client.get("/devices").0 }
                    device = try resolveDevice(query, data: fresh)
                }
                return try MCPAccess.withDevice(port: base.port ?? 7390, id: device, language: language) {
                    if ["ocr_screen", "get_ax_tree", "rediscover_pointer", "usb_get_clipboard"].contains(name)
                        || NativeAppManagement.Operation(rawValue: name) != nil,
                       case .request(let action) = actions.first {
                        var body = action.body
                        body["device"] = device
                        let data = try client.post(action.path, body)
                        return ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
                    }
                    var priorInput = false
                    var receipt: [String: String]?
                    for (index, action) in actions.enumerated() {
                        do {
                            switch action {
                            case .delay(let seconds):
                                Thread.sleep(forTimeInterval: seconds)
                            case .request(let request):
                                var body = request.body
                                body["device"] = device
                                let response = try client.post(request.path, body)
                                if name == "usb_paste_text" {
                                    receipt = ["type": "text", "text": String(decoding: response, as: UTF8.self)]
                                }
                                priorInput = true
                            }
                        } catch {
                            guard name == "keyboard_sequence" else { throw error }
                            throw MCPAPIError.keyboardSequence(
                                error, step: index + 1, count: actions.count,
                                priorInput: priorInput, language: language)
                        }
                        if index < actions.count - 1 {
                            // Let focus changes settle without capturing every intermediate field.
                            Thread.sleep(forTimeInterval: 0.15)
                        }
                    }
                    if observe == "none"
                        || (name == "keyboard_sequence" && arguments["include_image"] as? Bool == false
                            && arguments["observe"] == nil)
                    {
                        return ["content": [receipt ?? ["type": "text", "text": "{\"ok\":true}"]]]
                    }
                    if !actions.isEmpty {
                        // Keep the device lock through settling and final observation.
                        waitForStableFrame { remaining in
                            let encoded =
                                device.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? device
                            guard
                                let data = try? client.get(
                                    "/screenshot?maxEdge=64&device=\(encoded)&stability=1", timeout: remaining
                                ).0
                            else { return nil }
                            let hash = ScreenOCR.stabilitySignature(data)
                            return hash.isEmpty ? nil : hash
                        }
                    }
                    do {
                        var result = try screenshot(device, includeImage: includeImage, diff: observe == "ocr_diff")
                        if let receipt, var content = result["content"] as? [[String: Any]] {
                            content.insert(receipt, at: 0)
                            result["content"] = content
                        }
                        return result
                    } catch {
                        // The clipboard action has already completed. Keep its
                        // delivery evidence even when final observation fails.
                        guard let receipt else { throw error }
                        return ["content": [receipt, ["type": "text", "text": String(describing: error)]], "isError": true]
                    }
                }
            }
        } catch {
            devicesCache.invalidate()
            return failure("\(error)")
        }
    }

    /// Bounded accumulated delays keep injected no-op sleep closures deterministic.
    static func waitForStableFrame(
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        frame: (TimeInterval) -> String?
    ) {
        let start = now()
        sleep(0.15)
        var elapsed = max(0.15, now() - start)
        guard elapsed < 0.6 else { return }
        var previous = frame(0.6 - elapsed)
        elapsed = max(elapsed, now() - start)
        if previous == nil {
            sleep(max(0, min(0.1, 0.6 - elapsed)))
            return
        }
        while elapsed < 0.6 {
            let interval = min(0.08, 0.6 - elapsed)
            sleep(interval)
            elapsed = max(elapsed + interval, now() - start)
            guard elapsed < 0.6 else { return }
            let current = frame(0.6 - elapsed)
            if let current, current == previous { return }
            previous = current
            elapsed = max(elapsed, now() - start)
        }
    }

    private static func resolveDevice(_ query: String?, data: Data) throws -> String {
        guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let devices = response["devices"] as? [[String: Any]]
        else { throw MCPError(StringsMCP(language: language).invalidDeviceList) }
        var matches = devices
        if let query, !query.isEmpty {
            let q = query.lowercased()
            let exact = devices.filter { ($0["id"] as? String)?.lowercased() == q }
            let named = devices.filter { ($0["name"] as? String)?.lowercased() == q }
            matches =
                !exact.isEmpty
                ? exact
                : !named.isEmpty
                    ? named
                    : devices.filter {
                        ($0["id"] as? String)?.lowercased().hasPrefix(q) == true
                    }
        }
        guard matches.count == 1, let id = matches.first?["id"] as? String, !id.isEmpty else {
            throw MCPError(StringsMCP(language: language).expectedOneMatch(matches.count))
        }
        return id
    }

    private static func screenshot(_ device: String?, includeImage: Bool, diff: Bool = false) throws -> [String: Any] {
        var path = "/screenshot?maxEdge=\(longEdge)"
        if let device, let encoded = device.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            path += "&device=\(encoded)"
        }
        path += "&ocr=1"
        let (image, response) = try client.get(path)
        let width = response.value(forHTTPHeaderField: "X-Image-Width") ?? "?"
        let height = response.value(forHTTPHeaderField: "X-Image-Height") ?? "?"
        let id = response.value(forHTTPHeaderField: "X-Device") ?? ""
        let serverOCR = response.value(forHTTPHeaderField: "X-Screen-OCR")
            .flatMap { Data(base64Encoded: $0) }.flatMap(ScreenOCR.decode)
        let ocr = serverOCR ?? ScreenOCR.recognize(image, device: id)
        if diff {
            guard !ocr.screenHash.isEmpty else { throw MCPError("OCR observation unavailable") }
            return ["content": [["type": "text", "text": ScreenOCR.summaryDiff(for: ocr, device: id)]]]
        }
        if !ocr.screenHash.isEmpty { _ = ScreenOCR.diff(device: id, current: ocr) }
        return screenshotContent(
            image: image, device: id, width: width, height: height,
            includeImage: includeImage, ocr: ocr,
            mimeType: response.value(forHTTPHeaderField: "Content-Type") ?? "image/jpeg")
    }

    /// Shared by image and text-only screenshots; OCR describes these exact bytes.
    static func screenshotContent(
        image: Data, device: String, width: String, height: String,
        includeImage: Bool, ocr: ScreenOCR.Result, mimeType: String = "image/jpeg"
    ) -> [String: Any] {
        var content: [[String: Any]] = []
        if includeImage {
            content.append(["type": "image", "data": image.base64EncodedString(), "mimeType": mimeType])
        }
        let caption = StringsMCP(language: language).screenshotCaption(device, width, height)
        content.append(["type": "text", "text": caption + (ocr.items.isEmpty ? "" : ocr.summary)])
        return ["content": content]
    }

    private static func write(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    private static func failure(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true]
    }

    struct MCPError: Error, CustomStringConvertible {
        let description: String
        let details: [String: Any]?
        init(_ description: String, details: [String: Any]? = nil) {
            self.description = description; self.details = details
        }
    }
}

/// The stdio server's synchronous bridge to the app's local HTTP API.
/// Keep the semaphore wait and URLSession callback together: each MCP tool completes
/// its HTTP action before the server reads and processes the next input line.
private struct MCPHTTPClient {
    let base: URL
    let language: AppLanguage

    func get(_ path: String, timeout: TimeInterval = 60) throws -> (Data, HTTPURLResponse) {
        try request(URLRequest(url: URL(string: path, relativeTo: base)!), timeout: timeout)
    }

    @discardableResult
    func post(_ path: String, _ body: [String: Any]) throws -> Data {
        var request = URLRequest(url: URL(string: path, relativeTo: base)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try self.request(request, timeout: 60).0
    }

    private static func check(_ data: Data, status: Int, language: AppLanguage) -> MCPServer.MCPError {
        MCPAPIError.error(data, status: status, language: language)
    }

    private func request(_ request: URLRequest, timeout: TimeInterval) throws -> (Data, HTTPURLResponse) {
        let table = StringsMCP(language: language)
        var result: Result<(Data, HTTPURLResponse), Error> = .failure(MCPServer.MCPError(table.noResponse))
        let done = DispatchSemaphore(value: 0)
        var request = request
        request.timeoutInterval = timeout
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error {
                result = .failure(MCPServer.MCPError(table.appNotRunning(error.localizedDescription)))
            } else if let data, let http = response as? HTTPURLResponse {
                if http.statusCode == 200 {
                    result = .success((data, http))
                } else {
                    result = .failure(Self.check(data, status: http.statusCode, language: language))
                }
            }
            done.signal()
        }.resume()
        done.wait()
        return try result.get()
    }
}

/// Preserve USB delivery evidence across the HTTP-to-stdio bridge. Ordinary
/// errors retain their existing text form; batch failures also keep progress.
enum MCPAPIError {
    /// Keep structured HTTP evidence separately from localized display text.
    /// A sequence must not parse error strings or lose earlier acknowledged input.
    static func error(_ data: Data, status: Int, language: AppLanguage) -> MCPServer.MCPError {
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = body?["error"] as? String ?? "HTTP \(status)"
        if let body, let code = body["code"] as? String,
           ["app_management_failed", "usb_paste_failed", "usb_clipboard_read_failed"].contains(code),
           let encoded = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) {
            return MCPServer.MCPError(String(decoding: encoded, as: UTF8.self), details: body)
        }
        let metadata = USBInputFailure.metadata(from: body ?? [:])
        var details = metadata
        details["error"] = message
        let isBatch = body?["failed_step"] != nil || body?["completed"] != nil
        var rendered = details
        rendered["failed_step"] = body?["failed_step"]
        rendered["completed"] = body?["completed"]
        let text: String
        if isBatch || !metadata.isEmpty,
           let encoded = try? JSONSerialization.data(withJSONObject: rendered, options: [.sortedKeys]) {
            text = String(decoding: encoded, as: UTF8.self) + (isBatch ? "\n" + StringsMCP(language: language).actStopped : "")
        } else { text = message }
        return MCPServer.MCPError(text, details: metadata.isEmpty ? nil : details)
    }

    static func keyboardSequence(
        _ error: Error, step: Int, count: Int, priorInput: Bool, language: AppLanguage
    ) -> MCPServer.MCPError {
        let summary = StringsMCP(language: language).keyboardStopped(step, count, "\(error)")
        guard let original = (error as? MCPServer.MCPError)?.details,
              original["backend"] as? String == "usb" else { return MCPServer.MCPError(summary) }
        var details = USBInputFailure.metadata(from: original, priorInput: priorInput)
        details["error"] = original["error"]
        details["failed_step"] = step
        details["completed"] = step - 1
        let encoded = try? JSONSerialization.data(withJSONObject: details, options: [.sortedKeys])
        let text = encoded.map { String(decoding: $0, as: UTF8.self) }
        return MCPServer.MCPError(text.map { $0 + "\n" + summary } ?? summary, details: details)
    }

    static func message(_ data: Data, status: Int, language: AppLanguage) -> String {
        error(data, status: status, language: language).description
    }
}
