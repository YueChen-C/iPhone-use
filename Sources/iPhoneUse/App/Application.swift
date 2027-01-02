import AppKit
import Foundation

func log(_ message: String) {
    let stamp = ISO8601DateFormatter.string(
        from: Date(), timeZone: .current,
        formatOptions: [.withFullDate, .withTime, .withDashSeparatorInDate, .withColonSeparatorInTime])
    let entry = "[\(stamp)] \(message)\n"
    try? FileHandle.standardError.write(contentsOf: Data(entry.utf8))
    DiagnosticLog.shared.append(entry)
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Retain all device controllers for as long as their windows remain open.
    private let windows = WorkbenchWindowCoordinator()
    private var quietModeItem: NSMenuItem?
    private var quitItem: NSMenuItem?
    private var editMenu: NSMenu?
    private var editItem: NSMenuItem?
    private var windowMenu: NSMenu?
    private var windowItem: NSMenuItem?
    private var showAllItem: NSMenuItem?
    private var minimizeItem: NSMenuItem?
    private var bringToFrontItem: NSMenuItem?
    private var ddiReviewItem: NSMenuItem?
    private var ddiReviewWindow: DDIReviewWindowController?
    private var languageItems: [NSMenuItem] = []
    private var languageObserver: NSObjectProtocol?
    private var runModeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        QuietModeActivityController.shared.start()
        windows.start()
        if AppRunModeStore.shared.mode == .desktop {
            NSApp.activate(ignoringOtherApps: true)
        }
        // Retitle items in place when the language changes. Swapping NSApp.mainMenu
        // or reassigning windowsMenu would dismiss the open menu and duplicate
        // AppKit-managed items; in-place title/state changes repaint live.
        languageObserver = NotificationCenter.default.addObserver(
            forName: AppLanguageStore.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshMenuTitles()
        }
        runModeObserver = NotificationCenter.default.addObserver(
            forName: AppRunModeStore.didChangeNotification, object: AppRunModeStore.shared, queue: .main
        ) { [weak self] _ in
            self?.refreshRunModeMenuState()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windows.showAllDevices()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard USBInputController.shared.stop(waitTimeout: Application.inputShutdownWaitTimeout) else {
            log("USB input shutdown incomplete: release/worker exit unconfirmed; quit cancelled, input remains gated")
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let languageObserver { NotificationCenter.default.removeObserver(languageObserver) }
        languageObserver = nil
        if let runModeObserver { NotificationCenter.default.removeObserver(runModeObserver) }
        runModeObserver = nil
        QuietModeActivityController.shared.stop()
        windows.stop()
        Application.finishScreenRecordings()
        let inputReleased = USBInputController.shared.stop(waitTimeout: Application.inputShutdownWaitTimeout)
        if !inputReleased { log("USB input shutdown incomplete: release/worker exit unconfirmed") }
        let stopResult = ScreenCaptureManager.shared.stop(waitTimeout: Application.shutdownWaitTimeout)
        if !stopResult.isClean {
            log(
                "capture shutdown incomplete: captureDrained=\(stopResult.captureDrained), usbRestored=\(stopResult.usbRestored)"
            )
        }
        HIDPeripheral.shared.stop()
    }

    @objc private func showAllDevices(_ sender: Any?) { windows.showAllDevices() }

    @objc private func showDDIReview(_ sender: Any?) {
        if ddiReviewWindow == nil {
            ddiReviewWindow = DDIReviewWindowController(language: AppLanguageStore.shared.language)
        }
        ddiReviewWindow?.showWindow(nil)
        ddiReviewWindow?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleQuietBackgroundMode(_ sender: NSMenuItem) {
        let next: AppRunMode = AppRunModeStore.shared.mode == .residentQuiet ? .desktop : .residentQuiet
        AppRunModeStore.shared.set(next)
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard AppLanguage.allCases.indices.contains(sender.tag) else { return }
        AppLanguageStore.shared.set(AppLanguage.allCases[sender.tag])
    }

    private func installMenus() {
        let menu = NSMenu()
        let appMenu = NSMenu(title: "iPhone Use")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        menu.addItem(appItem)

        // The picker's own titles stay constant so it is readable in both modes.
        let languageMenu = NSMenu(title: "语言 / Language")
        let languageItem = NSMenuItem()
        languageItem.submenu = languageMenu
        appMenu.addItem(languageItem)
        for (index, language) in AppLanguage.allCases.enumerated() {
            let item = NSMenuItem(
                title: language.displayName, action: #selector(selectLanguage(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            item.state = language == AppLanguageStore.shared.language ? .on : .off
            languageMenu.addItem(item)
            languageItems.append(item)
        }
        let quietMode = NSMenuItem(
            title: StringsUI.current.quietBackgroundMode,
            action: #selector(toggleQuietBackgroundMode(_:)),
            keyEquivalent: "")
        quietMode.target = self
        quietMode.state = AppRunModeStore.shared.mode == .residentQuiet ? .on : .off
        quietMode.toolTip = StringsUI.current.quietBackgroundModeHelp
        appMenu.addItem(quietMode)
        quietModeItem = quietMode
        let review = NSMenuItem(title: StringsDDIReview.current.title, action: #selector(showDDIReview(_:)), keyEquivalent: "")
        review.target = self
        appMenu.addItem(review)
        ddiReviewItem = review
        appMenu.addItem(.separator())

        let quit = NSMenuItem(
            title: StringsUI.current.quitApp, action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q")
        quit.target = NSApp
        appMenu.addItem(quit)
        quitItem = quit

        // Standard responder-chain editing belongs to local native text fields.
        // PhoneControlView handles its own remote key equivalents only when focused.
        let editMenu = AppEditMenu.make(language: AppLanguageStore.shared.language)
        let editItem = NSMenuItem(title: editMenu.title, action: nil, keyEquivalent: "")
        editItem.submenu = editMenu
        menu.addItem(editItem)
        self.editMenu = editMenu
        self.editItem = editItem

        let windowMenu = NSMenu(title: StringsUI.current.windowMenu)
        let windowItem = NSMenuItem(title: StringsUI.current.windowMenu, action: nil, keyEquivalent: "")
        windowItem.submenu = windowMenu
        menu.addItem(windowItem)
        self.windowMenu = windowMenu
        self.windowItem = windowItem
        let showAll = NSMenuItem(
            title: StringsUI.current.showAllDevices, action: #selector(showAllDevices(_:)), keyEquivalent: "")
        showAll.target = self
        windowMenu.addItem(showAll)
        showAllItem = showAll
        windowMenu.addItem(.separator())
        let minimize = NSMenuItem(
            title: StringsUI.current.minimize, action: #selector(NSWindow.miniaturize(_:)),
            keyEquivalent: "m")
        windowMenu.addItem(minimize)
        minimizeItem = minimize
        let bringToFront = NSMenuItem(
            title: StringsUI.current.bringAllToFront,
            action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        bringToFront.target = NSApp
        windowMenu.addItem(bringToFront)
        bringToFrontItem = bringToFront
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windowMenu
    }

    private func refreshMenuTitles() {
        let table = StringsUI.current
        if let editMenu {
            AppEditMenu.localize(editMenu, language: AppLanguageStore.shared.language)
            editItem?.title = editMenu.title
        }
        quietModeItem?.title = table.quietBackgroundMode
        quietModeItem?.toolTip = table.quietBackgroundModeHelp
        ddiReviewItem?.title = StringsDDIReview.current.title
        quitItem?.title = table.quitApp
        windowMenu?.title = table.windowMenu
        windowItem?.title = table.windowMenu
        showAllItem?.title = table.showAllDevices
        minimizeItem?.title = table.minimize
        bringToFrontItem?.title = table.bringAllToFront
        let current = AppLanguageStore.shared.language
        for (index, item) in languageItems.enumerated() {
            item.state = AppLanguage.allCases[index] == current ? .on : .off
        }
    }

    private func refreshRunModeMenuState() {
        quietModeItem?.state = AppRunModeStore.shared.mode == .residentQuiet ? .on : .off
    }
}

/// Native text editing through the responder chain; never reads or forwards clipboard data.
enum AppEditMenu {
    private static let commands: [(selector: String, key: String)] = [
        ("undo:", "z"), ("redo:", "z"), ("cut:", "x"),
        ("copy:", "c"), ("paste:", "v"), ("selectAll:", "a"),
    ]

    static func make(language: AppLanguage) -> NSMenu {
        let menu = NSMenu()
        for (index, command) in commands.enumerated() {
            if index == 2 { menu.addItem(.separator()) }
            let item = NSMenuItem(title: "", action: Selector(command.selector), keyEquivalent: command.key)
            item.tag = index
            item.keyEquivalentModifierMask = index == 1 ? [.command, .shift] : [.command]
            // A nil target lets AppKit route editing to the actual first responder.
            menu.addItem(item)
        }
        localize(menu, language: language)
        return menu
    }

    static func localize(_ menu: NSMenu, language: AppLanguage) {
        let titles = language == .zh
            ? ["撤销", "重做", "剪切", "拷贝", "粘贴", "全选"]
            : ["Undo", "Redo", "Cut", "Copy", "Paste", "Select All"]
        menu.title = language == .zh ? "编辑" : "Edit"
        for item in menu.items where !item.isSeparatorItem && titles.indices.contains(item.tag) {
            item.title = titles[item.tag]
        }
    }
}

/// Owns the startup sequence shared by SwiftPM and the packaged application.
/// MCP mode bypasses this path entirely and never starts AppKit or hardware.
enum Application {
    static let shutdownWaitTimeout: TimeInterval = 3.0

    static func finishScreenRecordings() {
        if !ScreenVideoRecording.finishAll(waitTimeout: 5) {
            log("timed out while saving screen recordings")
        }
    }
    static let inputShutdownWaitTimeout: TimeInterval = 4.0

    static func terminationExitCode(for stopResult: ScreenCaptureStopResult, usbInputReleased: Bool = true) -> Int32 {
        stopResult.isClean && usbInputReleased ? 0 : 1
    }

    static func run() {
        let port = UInt16(ProcessInfo.processInfo.environment["IPHONE_USE_PORT"] ?? "") ?? 7390

        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        // A packaged app uses its bundle icon; SwiftPM runs use the copied resource.
        if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
            ?? Bundle.module.url(forResource: "AppIcon", withExtension: "icns"),
            let icon = NSImage(contentsOf: iconURL)
        {
            app.applicationIconImage = icon
        }
        let appDelegate = AppDelegate()
        app.delegate = appDelegate

        // Explicit launch-only selection wins over the discovered iOS default.
        if let device = ProcessInfo.processInfo.environment["IPHONE_USE_USB_DEVICE"], !device.isEmpty {
            do { try USBInputController.shared.selectAtLaunch(physicalID: device) }
            catch { log("USB selection refused: \(error)") }
        }

        DeviceRegistry.shared.start()
        // Allows USB-only operation without registering any CoreBluetooth manager.
        if ProcessInfo.processInfo.environment["IPHONE_USE_DISABLE_BLUETOOTH"] != "1" {
            HIDPeripheral.shared.start(initialDisplayState: HIDPeripheral.onlineDisplayState())
        }
        let powerObservers = installPowerObservers()
        ScreenCaptureManager.shared.start()
        let server = HTTPServer(port: port, handler: ControlAPI.handle)
        do {
            try server.start()
            log("listening on http://127.0.0.1:\(port)")
        } catch {
            log("http failed: \(error)")
            exit(1)
        }

        // NSApplication's delegate is weak. Retain process-owned services and
        // observers until the run loop exits, even when optimized in release builds.
        let signalSources = installTerminationSignals(server: server)
        withExtendedLifetime((appDelegate, server, signalSources, powerObservers)) {
            app.run()
        }
    }

    private static func installPowerObservers() -> [NSObjectProtocol] {
        let center = NSWorkspace.shared.notificationCenter
        return [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { _ in
                log("system will sleep; unregistering Bluetooth sessions")
                HIDPeripheral.shared.systemWillSleep()
            },
            center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: nil) { _ in
                HIDPeripheral.shared.systemWillSleep()
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
                let displayState = HIDPeripheral.onlineDisplayState()
                log("system did wake (displayState=\(displayState))")
                HIDPeripheral.shared.systemDidWake(displayState: displayState)
            },
            center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: nil) { _ in
                log("displays did sleep")
                HIDPeripheral.shared.screensDidSleep()
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: nil) { _ in
                log("displays did wake")
                HIDPeripheral.shared.screensDidWake()
            },
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
            ) { _ in
                HIDPeripheral.shared.refreshDisplayStateIfNeeded()
            },
        ]
    }

    private static func installTerminationSignals(server: HTTPServer) -> [DispatchSourceSignal] {
        [SIGINT, SIGTERM].map { sig in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                server.stop()
                Self.finishScreenRecordings()
                let inputReleased = USBInputController.shared.stop(waitTimeout: Self.inputShutdownWaitTimeout)
                log(inputReleased
                    ? "USB input shutdown confirmed: release/worker exit barrier passed"
                    : "USB input shutdown incomplete: release/worker exit unconfirmed")
                let stopResult = ScreenCaptureManager.shared.stop(waitTimeout: Self.shutdownWaitTimeout)
                if !stopResult.isClean {
                    log(
                        "capture shutdown incomplete: captureDrained=\(stopResult.captureDrained), usbRestored=\(stopResult.usbRestored)"
                    )
                }
                HIDPeripheral.shared.stop()
                exit(Self.terminationExitCode(for: stopResult, usbInputReleased: inputReleased))
            }
            source.resume()
            return source
        }
    }
}
