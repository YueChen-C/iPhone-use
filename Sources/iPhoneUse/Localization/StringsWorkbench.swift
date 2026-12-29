import Foundation

struct StringsWorkbench: LocalizedTable {
    let title: String
    let subtitle: String
    let devices: String
    let search: String
    let connect: String
    let grid: String
    let focus: String
    let current: String
    let onlyCurrent: String
    let noDevice: String
    let waitingNativeCapture: String
    let guide: String
    let inputBackend: String
    let experimental: String
    let recalibrate: String
    let recalibrating: String
    let verifyingCalibrationIdentity: String
    let bluetoothMatchRetry: String
    let bluetoothMatching: String
    let bluetoothMatchFailed: String
    let bluetoothMatchAmbiguous: String
    let bluetoothMatchNotObserved: String
    let recalibrationHelp: String
    let recalibrationUnavailable: String
    let recalibrationAbsolute: String
    let recalibrationRelative: String
    let recalibrationFailed: String
    let screenshot: String
    let screenshotIdentityUnverified: String
    let screenshotNotReady: String
    let record: String
    let recordingStop: String
    let recordingSaving: String
    let recordingSaved: String
    let recordingFailed: String
    let recordingIdentityUnverified: String
    let recordingNoFrames: String
    let recordingDestinationBusy: String
    let recordingEncodingFailed: String
    let independent: String
    let expand: String
    let closeIndependent: String
    let removeDeviceCard: String
    let textInput: String
    let send: String
    let usbPaste: String
    let usbCopy: String
    let usbCopyHint: String
    let usbCopied: String
    let usbCopyToMac: String
    let usbCopyToMacHint: String
    let usbClipboardReading: String
    let usbCopiedToMac: String
    let usbClipboardNoText: String
    let usbClipboardTooLarge: String
    let usbClipboardFailed: String
    let usbCopyToMacCancelled: String
    let usbPasteHint: String
    let usbPasteWorking: String
    let usbPasteRequested: String
    let usbPasteUnavailable: String
    let usbPasteIdentity: String
    let usbPasteTooLarge: String
    let usbPasteUnconfirmed: String
    let usbPasteBusy: String
    let usbPasteKeyUnconfirmed: String
    let keyboardUnsupported: String
    let pasteHint: String
    let ai: String
    let api: String
    let mcpHint: String
    let local: String
    let disconnected: String
    let waitingInput: String
    let usbPicture: String
    let noMatches: String
    let textSent: String
    let textCancelled: String
    let actionFailed: String
    let preview: String
    let backendHelp: String

    static var current: Self { Self(language: AppLanguageStore.shared.language) }
    static let zh = Self(
        title: "设备工作台", subtitle: "真实 iPhone，各自独立，也能一览全局。", devices: "已发现设备", search: "搜索设备名称或 ID…", connect: "连接设备",
        grid: "平铺", focus: "聚焦", current: "当前控制设备", onlyCurrent: "操作仅作用于此设备", noDevice: "连接你的第一台 iPhone",
        waitingNativeCapture: "iPhone 已通过 USB 连接，正在等待画面",
        guide: "USB 连接并信任此 Mac，允许相机权限用于投屏。iOS 17.3 及以上默认 USB 触控；旧系统默认蓝牙，需完成配对与辅助触控设置。", inputBackend: "输入后端", experimental: "USB Touch · 实验性",
        recalibrate: "重新校验", recalibrating: "正在校验指针…", verifyingCalibrationIdentity: "正在复验 USB 身份…",
        bluetoothMatchRetry: "重新匹配蓝牙", bluetoothMatching: "正在匹配蓝牙…", bluetoothMatchFailed: "蓝牙匹配未通过",
        bluetoothMatchAmbiguous: "无法唯一确定这台 iPhone 的蓝牙连接。请确认当前设备已连接后再试。",
        bluetoothMatchNotObserved: "未在当前画面确认指针移动。请保持 iPhone 解锁、开启辅助触控，并在画面静止时重试。",
        recalibrationHelp: "请解锁 iPhone 并保持画面静止。校验期间指针会移动，请勿操作手机。",
        recalibrationUnavailable: "暂时无法校验。请确认投屏、蓝牙配对和辅助触控已就绪，且 iPhone 已解锁。",
        recalibrationAbsolute: "绝对指针已验证", recalibrationRelative: "相对指针已校准", recalibrationFailed: "校验未通过",
        screenshot: "截图", screenshotIdentityUnverified: "画面与设备身份尚未确认，未保存截图；请先重新匹配原设备。",
        screenshotNotReady: "画面尚未就绪，未保存截图。",
        record: "录制", recordingStop: "结束录制", recordingSaving: "正在保存…", recordingSaved: "录制已保存", recordingFailed: "录制失败",
        recordingIdentityUnverified: "画面与设备身份尚未确认，暂时无法录制。", recordingNoFrames: "未收到可录制的视频帧。",
        recordingDestinationBusy: "另一段录制正在使用此保存位置。", recordingEncodingFailed: "无法完成视频编码。",
        independent: "独立窗口", expand: "扩大",
        closeIndependent: "关闭小窗口", removeDeviceCard: "移除设备卡片",
        textInput: "文本输入", send: "发送文本",
        usbPaste: "USB 原文粘贴", usbCopy: "USB 复制到手机",
        usbCopyHint: "原文会覆盖 iPhone 剪贴板。复制后，请在手机输入框中点“粘贴”。",
        usbCopied: "原文已复制到 iPhone，请在手机输入框中点“粘贴”。",
        usbCopyToMac: "USB 复制到 Mac",
        usbCopyToMacHint: "读取这台 iPhone 剪贴板中的文字，替换 Mac 剪贴板内容。",
        usbClipboardReading: "正在通过 USB 读取 iPhone 剪贴板…",
        usbCopiedToMac: "已复制到 Mac，可按 ⌘V 粘贴。",
        usbClipboardNoText: "请先在 iPhone 上复制一段纯文本。",
        usbClipboardTooLarge: "文本超过 16 KiB，请在 iPhone 上分段复制。",
        usbClipboardFailed: "无法确认剪贴板内容，请在 iPhone 上重新复制文字。",
        usbCopyToMacCancelled: "已取消复制到 Mac，请检查所选设备和剪贴板。",
        usbPasteHint: "USB 原文粘贴会覆盖 iPhone 剪贴板。若手机提示，请确认粘贴。",
        usbPasteWorking: "正在通过 USB 写入 iPhone 剪贴板…",
        usbPasteRequested: "原文已写入 iPhone 剪贴板，已请求粘贴。请查看手机并按提示允许粘贴。",
        usbPasteUnavailable: "USB 剪贴板不可用。请检查设备信任、开发者模式和兼容的开发者镜像。",
        usbPasteIdentity: "无法确认 USB 设备身份，请重新检查所选 iPhone。",
        usbPasteTooLarge: "原文超过 USB 单次传输上限，请缩短后再粘贴。",
        usbPasteUnconfirmed: "无法核实 iPhone 剪贴板内容，请检查手机后再继续。",
        usbPasteBusy: "这台 iPhone 正在传输剪贴板内容，请等待完成。",
        usbPasteKeyUnconfirmed: "原文已复制到 iPhone，粘贴按键结果未知。请检查输入框。",
        keyboardUnsupported: "键盘无法输入部分字符。请用“USB 原文粘贴”传输完整文本。",
        pasteHint: "发送 ⌘V，粘贴 iPhone 剪贴板中已有的内容。",
        ai: "AI 接入", api: "脚本与 API", mcpHint: "通过外部 MCP 客户端使用截图、点击、滑动与输入工具。", local: "HTTP 仅监听本机回环地址",
        disconnected: "USB 已断开 · 等待原设备", waitingInput: "输入尚未就绪", usbPicture: "USB 画面", noMatches: "没有匹配的设备",
        textSent: "文本已发送", textCancelled: "本次输入已取消，草稿已保留；部分内容可能已输入，请先核对手机。",
        actionFailed: "操作失败；未自动重试", preview: "离线界面预览 · 不连接设备",
        backendHelp: "USB Touch 需 iOS 17+、兼容的 Apple Silicon 主机、开发者模式与 DDI；失败不会自动回退。")
    static let en = Self(
        title: "Device Workbench", subtitle: "Real iPhones. Independent control. One workspace.",
        devices: "Discovered devices", search: "Search devices or IDs…", connect: "Connect device", grid: "Grid",
        focus: "Focus", current: "Current device", onlyCurrent: "Actions target this device only",
        noDevice: "Connect your first iPhone",
        waitingNativeCapture: "iPhone connected over USB. Waiting for its display.",
        guide:
            "Connect via USB, trust this Mac and allow camera access for capture. iOS 17.3+ defaults to USB Touch; older systems default to Bluetooth, which needs pairing and AssistiveTouch.",
        inputBackend: "Input backend", experimental: "USB Touch · Experimental",
        recalibrate: "Recheck pointer", recalibrating: "Checking pointer…", verifyingCalibrationIdentity: "Verifying USB identity…",
        bluetoothMatchRetry: "Retry Bluetooth match", bluetoothMatching: "Matching Bluetooth…",
        bluetoothMatchFailed: "Bluetooth match failed",
        bluetoothMatchAmbiguous: "Could not identify one Bluetooth connection for this iPhone. Check the connection and try again.",
        bluetoothMatchNotObserved: "Pointer movement could not be confirmed on this display. Keep the iPhone unlocked, enable AssistiveTouch, and try again on a still screen.",
        recalibrationHelp: "Keep the iPhone unlocked and its screen still. The pointer will move during the check.",
        recalibrationUnavailable: "Check unavailable. Ensure the iPhone is unlocked, its display and Bluetooth pairing are ready, and AssistiveTouch is on.",
        recalibrationAbsolute: "Absolute verified", recalibrationRelative: "Relative calibrated",
        recalibrationFailed: "Check failed", screenshot: "Screenshot",
        screenshotIdentityUnverified: "Display identity is unverified. Screenshot not saved; rematch the original device first.",
        screenshotNotReady: "Display not ready. Screenshot not saved.",
        record: "Record", recordingStop: "Stop recording", recordingSaving: "Saving…",
        recordingSaved: "Recording saved", recordingFailed: "Recording failed",
        recordingIdentityUnverified: "Display identity is unverified. Match the device before recording.",
        recordingNoFrames: "No video frames were received.",
        recordingDestinationBusy: "Another recording is using this destination.",
        recordingEncodingFailed: "The video could not be encoded.",
        independent: "Separate window", expand: "Expand", closeIndependent: "Close separate window",
        removeDeviceCard: "Remove device card", textInput: "Text input", send: "Send text",
        usbPaste: "Paste via USB", usbCopy: "Copy to iPhone",
        usbCopyHint: "Replaces the iPhone clipboard. Tap Paste in the text field on the phone after copying.",
        usbCopied: "Text copied to iPhone. Tap Paste in the text field on the phone.",
        usbCopyToMac: "Copy to Mac",
        usbCopyToMacHint: "Copy text from this iPhone over USB, replacing the Mac clipboard.",
        usbClipboardReading: "Reading the iPhone clipboard over USB…",
        usbCopiedToMac: "Copied to Mac. Press ⌘V to paste.",
        usbClipboardNoText: "Copy a single plain text selection on the iPhone first.",
        usbClipboardTooLarge: "Text exceeds 16 KiB. Copy a smaller selection on the iPhone.",
        usbClipboardFailed: "Could not confirm the clipboard contents. Copy the text again on the iPhone.",
        usbCopyToMacCancelled: "Copy to Mac cancelled. Check the selected device and clipboard.",
        usbPasteHint: "USB paste replaces the iPhone clipboard. Allow paste on the phone if prompted.",
        usbPasteWorking: "Writing to the iPhone clipboard over USB…",
        usbPasteRequested: "Text copied to iPhone. Paste requested. Check the phone and allow paste if prompted.",
        usbPasteUnavailable: "USB clipboard unavailable. Check device trust, Developer Mode and the developer disk image.",
        usbPasteIdentity: "USB identity unconfirmed. Check the selected iPhone.",
        usbPasteTooLarge: "Text exceeds the USB transfer limit. Shorten it and paste again.",
        usbPasteUnconfirmed: "Could not verify the iPhone clipboard. Check the phone before continuing.",
        usbPasteBusy: "A clipboard transfer is in progress on this iPhone. Wait for it to finish.",
        usbPasteKeyUnconfirmed: "Text copied to iPhone. Paste shortcut delivery is uncertain. Check the field.",
        keyboardUnsupported: "Some characters cannot be typed. Use Paste via USB to transfer the full text.",
        pasteHint: "Send ⌘V to paste the current iPhone clipboard.", ai: "AI connection",
        api: "Scripts & API", mcpHint: "Use screenshots, taps, swipes and text through an external MCP client.",
        local: "HTTP listens on loopback only", disconnected: "USB disconnected · Waiting for original device",
        waitingInput: "Input not ready", usbPicture: "USB display", noMatches: "No matching devices",
        textSent: "Text sent", textCancelled: "Input cancelled; draft kept. Some text may already be entered; check the phone first.",
        actionFailed: "Action failed; not automatically retried",
        preview: "Offline UI preview · No device connection",
        backendHelp:
            "USB Touch requires iOS 17+, a compatible Apple Silicon host, developer mode and DDI. Failures never fall back automatically."
    )
}
