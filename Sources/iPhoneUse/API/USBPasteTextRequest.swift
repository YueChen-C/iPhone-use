import Foundation

/// A standalone action because iOS may require confirmation before pasting.
/// An older server must reject this route instead of interpreting it as /type.
struct USBPasteTextRequest {
    let text: String
    let copyOnly: Bool

    init(_ body: [String: Any], language: AppLanguage) throws {
        guard Set(body.keys).isSubset(of: ["text", "copy_only", "device", "device_id"]),
              ["device", "device_id"].allSatisfy({ key in
                  body[key] == nil || (body[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
              }) else {
            throw DeviceError(language == .zh ? "请检查 USB 原文输入参数和设备 ID。" : "Check USB paste options and device ID.")
        }
        guard let text = body["text"] as? String, !text.isEmpty else { throw DeviceError(StringsAPI(language: language).textRequired) }
        guard body["copy_only"] == nil || TextEntry.isBoolean(body["copy_only"]) else {
            throw DeviceError(language == .zh ? "copy_only 必须是布尔值" : "copy_only must be a boolean")
        }
        do { _ = try USBPasteboard.validatedBytes(text) }
        catch { throw DeviceError(StringsWorkbench(language: language).usbPasteTooLarge) }
        self.text = text
        copyOnly = body["copy_only"] as? Bool ?? false
    }

    static func response(_ request: HTTPRequest, perform: (Self, String?) throws -> (id: String, backend: InputBackendKind)) -> HTTPResponse {
        let action: Self
        do {
            guard Set(request.query.keys).isSubset(of: ["device", "device_id"]) else {
                return .error("Send text and copy_only in the POST body")
            }
            action = try Self(request.body, language: AppLanguageStore.shared.language)
        } catch { return .error(String(describing: error)) }

        do {
            let selector = ControlAPI.deviceSelector(body: request.body, query: request.query)
            let target = try perform(action, selector)
            var receipt: [String: Any] = [
                "ok": true, "device": target.id, "clipboardVerified": true, "pasteRequested": !action.copyOnly,
                "uiVerified": false, "replayAllowed": false,
            ]
            if !action.copyOnly { receipt["keyboardBackend"] = target.backend.rawValue }
            return .json(receipt)
        } catch {
            let failure = error as? USBPasteboard.Failure
            let verified = failure == .pasteUnconfirmed
            let busy = failure == .busy || (error as? DeviceInput.InputError) == .pointerBusy
            let status = (error as? USBInputFailure)?.httpStatus ?? (busy ? 409 : 503)
            return .json([
                "error": String(describing: error), "code": "usb_paste_failed", "clipboardVerified": verified,
                "mayHaveExecuted": verified || failure == .unconfirmed, "replayAllowed": false, "uiVerified": false,
            ], status: status)
        }
    }

    static func selectedDevice(_ selector: String?) throws -> Device {
        let device = try DeviceRegistry.shared.find(selector)
        // MCP has already resolved aliases under the device lock. A stale ID
        // must not fall through to a name or prefix match on another phone.
        if let selector, device.id.caseInsensitiveCompare(selector) != .orderedSame {
            throw USBPasteboard.Failure.invalidIdentity
        }
        return device
    }

    static func perform(_ action: Self, selector: String?) throws -> (id: String, backend: InputBackendKind) {
        let registry = DeviceRegistry.shared
        let device = try selectedDevice(selector)
        let controller = USBInputController.shared
        let route = controller.generation(device.id)
        let backend = controller.selected(device.id)
        var bluetooth: DeviceInput?
        var usb: USBDeviceInput?
        if !action.copyOnly {
            switch backend {
            case .ble:
                bluetooth = try registry.input(for: device)
                registry.cancelBackgroundMotion(for: device)
            case .usb:
                usb = controller.input(device)
            }
        }
        try USBPasteboard.transfer(action.text, to: device, copyOnly: action.copyOnly, backend: backend,
                                   usbInput: usb, input: bluetooth) {
            ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen)
                && controller.generation(device.id) == route && controller.selected(device.id) == backend
        }
        return (device.id, backend)
    }
}

enum USBClipboardReadRequest {
    static func validate(_ options: [String: Any]) throws {
        guard options.allSatisfy({ key, value in
            (key == "device" || key == "device_id") && (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }) else { throw DeviceError("usb_get_clipboard accepts only a non-empty device or device_id") }
    }

    static func response(_ request: HTTPRequest, perform: (String?) throws -> (id: String, text: String)) -> HTTPResponse {
        guard request.validObjectBody else { return .error("Expected a JSON object") }
        do {
            try validate(request.body)
            try validate(request.query)
        } catch { return .error(String(describing: error)) }

        do {
            let selector = ControlAPI.deviceSelector(body: request.body, query: request.query)
            let result = try perform(selector)
            var response = HTTPResponse.json(["ok": true, "device": result.id, "text": result.text])
            response.headers["Cache-Control"] = "no-store"
            return response
        } catch {
            let failure = error as? USBPasteboard.Failure
            let status = switch failure {
            case .busy: 409
            case .noText, .readTooLarge: 400
            default: 503
            }
            return .json(["error": String(describing: error), "code": "usb_clipboard_read_failed"], status: status)
        }
    }

    static func perform(_ selector: String?) throws -> (id: String, text: String) {
        let device = try USBPasteTextRequest.selectedDevice(selector)
        let text = try USBPasteboard.read(from: device) {
            ScreenCaptureManager.shared.permitsPointerAssociation(for: device.screen)
        }
        return (device.id, text)
    }
}
