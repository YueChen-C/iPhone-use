import Foundation

/// Error strings the app returns over HTTP, localized at their source so the MCP
/// bridge passes the app's language through unchanged.
struct StringsAPI: LocalizedTable {
    // ControlAPI endpoint validation
    let pairHostRequired: String
    let noFrameFromDevice: (String) -> String
    let captureFailedFromDevice: (String, String) -> String
    let pointerNotReady: String
    let textRequired: String
    let keyRequired: String
    let ocrParameterInvalid: (String) -> String
    let ocrTextNotFound: String

    // SwipeRequest validation (ControlAPI.swift)
    let swipePointsMin: String
    let swipePointFinite: (Int) -> String
    let swipeDurationInvalid: String
    let swipeSizeKeyInvalid: (String) -> String
    let swipeMaxEdgeRange: String
    let swipeInvalidDimensions: String

    // RequestCoordinates (ControlAPI.swift)
    let coordinatesRequired: (String, String) -> String
    let noFrameFromScreen: (String) -> String

    // DeviceRegistry device matching
    let noPhoneMatches: (String, String) -> String
    let noScreen: String
    let multiplePhones: (Int, String) -> String
    let noBluetoothConnection: (String, String) -> String
    let ambiguousBluetooth: (String) -> String
    let screenIdentityUnverified: (String) -> String
    let describeEmpty: String
    let describePrefix: String
    let matchReason: (String) -> String
    let matchProbePolicy: String

    // Pointer calibration admission
    let calibrationRequiresBluetooth: String
    let calibrationRequiresUnlockedScreen: String
    let calibrationRequiresDisplayIdentity: String
    let calibrationRequiresMatchedHost: String
    let calibrationRequiresFrame: String
    let calibrationSessionNotEstablished: String
    let calibrationSessionChanged: String
    let calibrationRequiresPointerSubscription: String
    let calibrationCheckingSystem: String
    let calibrationRequiresVerifiedProfileIdentity: String
    let calibrationPairingChanged: String
    let calibrationRetryUnavailable: String
    let calibrationStartFailed: String

    // DeviceInput.InputError
    let untypeable: (String) -> String
    let unknownKey: (String) -> String
    let pointerBusy: String
    let calibrationMismatch: String
    let physicalIdentityUnresolved: String
    let invalidSwipePrefix: (String) -> String
    let pairingProbeUnavailable: String
    let pairingProbeBackpressure: String
    let swipeReasonPoints: String
    let swipeReasonDuration: String
    let swipeReasonReportCount: String

    static var current: StringsAPI { StringsAPI(language: AppLanguageStore.shared.language) }

    static let zh = StringsAPI(
        pairHostRequired: "缺少 host（应为 unmatchedHosts 中的 UUID）",
        noFrameFromDevice: { "尚未收到来自 \($0) 的画面：采集流尚未就绪，锁屏状态未确认" },
        captureFailedFromDevice: { "来自 \($0) 的 USB 画面捕获失败：\($1)" },
        pointerNotReady: "指针未就绪：请等待蓝牙鼠标订阅与有效校准",
        textRequired: "缺少 text",
        keyRequired: "缺少 key",
        ocrParameterInvalid: { "无效的 OCR 参数：\($0)" },
        ocrTextNotFound: "未找到指定序号的匹配文字",
        swipePointsMin: "points 必须包含至少两个带数值 x、y 的对象",
        swipePointFinite: { "points[\($0)].x 与 points[\($0)].y 必须是有限数值" },
        swipeDurationInvalid: "duration 必须是大于零的有限数值",
        swipeSizeKeyInvalid: { "\($0) 必须是大于零的有限数值" },
        swipeMaxEdgeRange: "maxEdge 必须大于等于 1 且小于 \(Int.max)",
        swipeInvalidDimensions: "滑动坐标需要有效且非零的画面尺寸",
        coordinatesRequired: { "缺少 \($0) 与 \($1)" },
        noFrameFromScreen: { "尚未收到来自 \($0) 的画面" },
        noPhoneMatches: { "没有匹配 \"\($0)\" 的手机。\($1)" },
        noScreen: "未发现 iPhone 画面：USB 采集流尚未就绪，请检查信任状态与采集服务",
        multiplePhones: { "已连接 \($0) 台手机，请传入 device。\($1)" },
        noBluetoothConnection: { name, peripheral in
            "\(name) 没有蓝牙连接：请开启辅助触控，然后在「设置 > 辅助功能 > 触控 > 辅助触控 > 设备 > 蓝牙设备」中配对 \"\(peripheral)\""
        },
        ambiguousBluetooth: { "无法确定哪条蓝牙连接对应 \($0)：请解锁手机、确认辅助触控已开启，然后 POST /match" },
        screenIdentityUnverified: { "\($0) 的蓝牙已连接，画面身份尚未确认：请等待画面校验完成后重试" },
        describeEmpty: "当前没有连接手机。",
        describePrefix: "手机：",
        matchReason: { phase in
            switch phase {
            case "matched": "已匹配一台或多台设备。"
            case "waiting_for_display_identity": "画面身份尚未确认。请查看 capture.identityState。"
            case "no_capture_screens": "当前没有可用于匹配的 USB 采集画面。"
            case "waiting_for_capture_frames": "正在等待 USB 采集画面。"
            case "no_connected_bluetooth_hosts": "当前没有已连接的蓝牙设备。"
            case "waiting_for_pointer_subscription": "已连接的蓝牙设备尚未订阅指针报告。"
            case "no_unmatched_pair": "没有可新增的匹配。已有匹配可在 devices 中查看。"
            case "waiting_for_fresh_capture_frame": "探针尚未收到蓝牙输入发送完毕后的新画面。"
            case "waiting_for_bluetooth_drain": "蓝牙输入报告仍在排队，探针已停止。"
            case "probe_cancelled": "用户输入或采集设备变化已中止探针。"
            case "bluetooth_session_changed": "探针完成前蓝牙会话已变化。"
            case "probe_unavailable": "指针探针未能完成。请检查手机锁定状态和探针日志。"
            case "no_unique_motion_trajectory": "未能在单个画面上确认唯一的指针往返轨迹。"
            case "association_commit_rejected": "探针检测到移动，但会话、设备身份或配对的复查未通过。"
            default: "本轮没有新增匹配，可能尚未执行画面探针。"
            }
        },
        matchProbePolicy: "新增匹配需要验证指针轨迹。普通匹配保留有效关联，force:true 重新匹配，rediscover:true 绕过模式缓存重测指定手机。",
        calibrationRequiresBluetooth: "指针校准需要该设备当前使用蓝牙输入。",
        calibrationRequiresUnlockedScreen: "iPhone 已锁定或屏幕状态未确认。请解锁后重试校准。",
        calibrationRequiresDisplayIdentity: "USB 画面身份尚未确认，未启动指针校准。",
        calibrationRequiresMatchedHost: "未找到已匹配的蓝牙连接，未启动指针校准。",
        calibrationRequiresFrame: "指针校准需要当前可用且尺寸受支持的 USB 画面。",
        calibrationSessionNotEstablished: "蓝牙输入会话尚未建立。请等待蓝牙连接与辅助触控就绪后重试。",
        calibrationSessionChanged: "校准启动前蓝牙会话已变化。请在连接稳定后重试。",
        calibrationRequiresPointerSubscription: "蓝牙尚未订阅指针报告。请重新连接辅助触控后重试。",
        calibrationCheckingSystem: "正在检查 iOS 版本，请在检查完成后重试指针校准。",
        calibrationRequiresVerifiedProfileIdentity: "画面与 USB 设备的对应关系尚未独立验证，无法写入校准配置。",
        calibrationPairingChanged: "校准启动前蓝牙配对已变化。",
        calibrationRetryUnavailable: "指针校准正在运行，或当前暂不可自动重试。",
        calibrationStartFailed: "未能启动指针校准。",
        untypeable: { "美式键盘无法输入字符 \($0)" },
        unknownKey: { "未知按键 \($0)" },
        pointerBusy: "鼠标拖动进行中：请先松开窗口中的鼠标再执行坐标手势",
        calibrationMismatch: "指针校准缺失、无效或与当前屏幕不匹配；请先重新校准再进行坐标控制",
        physicalIdentityUnresolved: "USB 设备身份尚未确认。请解锁 iPhone、确认已信任此 Mac，并在单独连接该手机后重试匹配。",
        invalidSwipePrefix: { "无效的滑动：\($0)" },
        pairingProbeUnavailable: "蓝牙指针探测不可用",
        pairingProbeBackpressure: "蓝牙指针报告在发送队列中超时",
        swipeReasonPoints: "points 必须包含至少两个 0...1 内的有限坐标",
        swipeReasonDuration: "duration 必须是有限的正数",
        swipeReasonReportCount: "duration 与上报间隔产生了无效的上报次数")

    static let en = StringsAPI(
        pairHostRequired: "host is required (a UUID from unmatchedHosts)",
        noFrameFromDevice: { "no frame yet from \($0): the capture stream is not ready; lock state is unconfirmed" },
        captureFailedFromDevice: { "USB screen capture failed for \($0): \($1)" },
        pointerNotReady: "pointer is not ready: wait for Bluetooth mouse subscription and a valid calibration",
        textRequired: "text is required",
        keyRequired: "key is required",
        ocrParameterInvalid: { "invalid OCR parameter: \($0)" },
        ocrTextNotFound: "no matching text at the requested index",
        swipePointsMin: "points must contain at least two objects with numeric x and y",
        swipePointFinite: { "points[\($0)].x and points[\($0)].y must be finite numbers" },
        swipeDurationInvalid: "duration must be a finite number greater than zero",
        swipeSizeKeyInvalid: { "\($0) must be a finite number greater than zero" },
        swipeMaxEdgeRange: "maxEdge must be at least 1 and smaller than \(Int.max)",
        swipeInvalidDimensions: "swipe coordinates require valid, nonzero image dimensions",
        coordinatesRequired: { "\($0) and \($1) are required" },
        noFrameFromScreen: { "no frame yet from \($0)" },
        noPhoneMatches: { "no phone matches \"\($0)\". \($1)" },
        noScreen: "no iPhone screen: the USB capture stream is not ready; check trust and capture services",
        multiplePhones: { "\($0) phones are connected, pass device. \($1)" },
        noBluetoothConnection: { name, peripheral in
            "\(name) has no Bluetooth connection: enable AssistiveTouch, then pair \"\(peripheral)\" in Settings > Accessibility > Touch > AssistiveTouch > Devices > Bluetooth Devices"
        },
        ambiguousBluetooth: {
            "could not tell which Bluetooth connection is \($0): unlock it, check AssistiveTouch is on, then POST /match"
        },
        screenIdentityUnverified: {
            "Bluetooth is connected for \($0), but its screen identity is unconfirmed; retry after verification"
        },
        describeEmpty: "No phones are plugged in.",
        describePrefix: "Phones: ",
        matchReason: { phase in
            switch phase {
            case "matched": "One or more new associations were committed."
            case "waiting_for_display_identity": "Capture identity is not ready for Bluetooth association. See capture.identityState."
            case "no_capture_screens": "No eligible USB capture screen is currently available."
            case "waiting_for_capture_frames": "Waiting for a current frame from an eligible screen."
            case "no_connected_bluetooth_hosts": "No Bluetooth host is currently connected."
            case "waiting_for_pointer_subscription": "Connected hosts have no subscribed pointer report channel yet."
            case "no_unmatched_pair": "There is no unmatched screen and host to pair. See devices for existing associations."
            case "waiting_for_fresh_capture_frame": "The probe did not receive a new frame after the Bluetooth input queue drained."
            case "waiting_for_bluetooth_drain": "Bluetooth input reports remained queued, so the probe stopped."
            case "probe_cancelled": "The probe was cancelled by foreground input or a capture topology change."
            case "bluetooth_session_changed": "The Bluetooth connection session changed before the probe completed."
            case "probe_unavailable": "The pointer probe could not complete. Check the device's lock state and probe logs."
            case "no_unique_motion_trajectory": "No unique reversible pointer trajectory was observed on one eligible screen."
            case "association_commit_rejected": "The probe observed motion, but the session, identity, or pairing failed revalidation."
            default: "No new association was committed. A visual probe may not have run in this round."
            }
        },
        matchProbePolicy: "New associations require motion proof. Normal matching preserves verified associations. Use force:true to rematch or rediscover:true to bypass one phone's pointer mode cache.",
        calibrationRequiresBluetooth: "Pointer calibration requires this device to use Bluetooth input.",
        calibrationRequiresUnlockedScreen: "The iPhone is locked or its screen state is uncertain. Unlock it and retry calibration.",
        calibrationRequiresDisplayIdentity: "USB display identity is not confirmed, so pointer calibration did not start.",
        calibrationRequiresMatchedHost: "No matched Bluetooth host is available for pointer calibration.",
        calibrationRequiresFrame: "Pointer calibration requires a current USB capture frame with supported dimensions.",
        calibrationSessionNotEstablished: "The Bluetooth input session is not established yet. Wait for Bluetooth and AssistiveTouch, then retry.",
        calibrationSessionChanged: "The Bluetooth session changed before pointer calibration could start. Retry once the connection is stable.",
        calibrationRequiresPointerSubscription: "Bluetooth has not subscribed to pointer reports. Reconnect AssistiveTouch and retry.",
        calibrationCheckingSystem: "Checking the iOS version. Retry pointer calibration when the check finishes.",
        calibrationRequiresVerifiedProfileIdentity: "The display-to-USB identity is not independently verified, so the profile cannot be saved.",
        calibrationPairingChanged: "The Bluetooth pairing changed before pointer calibration could start.",
        calibrationRetryUnavailable: "Pointer calibration is running or automatic retry is currently unavailable.",
        calibrationStartFailed: "Pointer calibration could not start.",
        untypeable: { "cannot type \($0) with a US keyboard" },
        unknownKey: { "unknown key \($0)" },
        pointerBusy: "mouse drag in progress: release the window mouse before a coordinate gesture",
        calibrationMismatch:
            "pointer calibration is missing, invalid, or does not match the current screen; recalibrate before coordinate control",
        physicalIdentityUnresolved:
            "The USB device identity is unconfirmed. Unlock the iPhone, make sure it trusts this Mac, and retry matching with only this phone connected.",
        invalidSwipePrefix: { "invalid swipe: \($0)" },
        pairingProbeUnavailable: "Bluetooth pointer probe is unavailable",
        pairingProbeBackpressure: "Bluetooth pointer reports remained queued under backpressure",
        swipeReasonPoints: "points must contain at least two finite coordinates in 0...1",
        swipeReasonDuration: "duration must be a finite positive number",
        swipeReasonReportCount: "duration and report interval produce an invalid report count")
}
