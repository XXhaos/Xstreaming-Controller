import AppKit
import WebKit

@MainActor final class ControllerApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    var settingsPage: LocalView!
    var padPage: LocalView!
    var window: NSWindow!
    var panel: GamepadPanel!
    var link: StreamLink?
    private var status: NSStatusItem!
    private var resetId = 0
    private var preferences = Preferences.read()
    private var lang = UserDefaults.standard.string(forKey: "Language") ?? "zh"
    private var info = StreamInfo(phase: "idle")
    private var reconnecting = false
    private var versionCheck: Timer?
    private var ending = false
    private var mouseGeneration = 0
    private var holdTimer: Timer?
    private var lastHold: TimeInterval = 0
    private var confirmation = CloseConfirmation()
    private var captureInProgress = false
    private var notice = ""
    private var noticeGeneration = 0
    private lazy var screenshots = CaptureCoordinator(sources: SystemSources(), clipboard: PasteboardImages(.general),
                                                      guardian: InputRestorer())
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func local(_ zh: String, _ en: String) -> String { lang == "zh" ? zh : en }

    func applicationDidFinishLaunching(_ notification: Notification) {
        signal(SIGPIPE, SIG_IGN)
        let peers = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        if let previous = peers.first(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
            previous.activate(options: [.activateAllWindows])
            NSApp.terminate(nil)
            return
        }

        NSApp.appearance = NSAppearance(named: .darkAqua)
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: "XStreaming Controller")
        status.button?.toolTip = "XStreaming Controller"
        let menu = NSMenu()
        menu.delegate = self
        status.menu = menu
        buildMainMenu()

        settingsPage = LocalView(overlay: false)
        padPage = LocalView(overlay: true)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 890, height: 716),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "XStreaming Controller"
        window.backgroundColor = NSColor(srgbRed: 0.082, green: 0.094, blue: 0.11, alpha: 1)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 680, height: 550)
        window.contentView = settingsPage.view
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("ControllerSettings")
        panel = GamepadPanel(content: padPage.view)
        settingsPage.message = { [weak self] type, data in self?.settingMessage(type, data) }
        padPage.message = { [weak self] type, data in self?.padMessage(type, data) }
        padPage.recovered = { [weak self] in self?.suspendPad() }
        panel.mouseBegan = { [weak self] in self?.mouseGeneration += 1 }
        panel.mouseEnded = { [weak self] in self?.endMouse() }
        settingsPage.load()
        padPage.load()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(activeChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(sleeping), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkInstallation() }
        }
        RunLoop.main.add(timer, forMode: .common)
        versionCheck = timer
        // The native process and the overlay are in separate WebKit processes.
        // A stalled overlay must not keep a gamepad button down.
        let watchdog = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.lastHold > 0,
                      ProcessInfo.processInfo.systemUptime - self.lastHold > 1.5 else { return }
                self.releaseAll()
            }
        }
        RunLoop.main.add(watchdog, forMode: .common)
        holdTimer = watchdog
        checkInstallation()
        #if QA
        window.orderFrontRegardless()
        Task { @MainActor in await SurfaceQA(self).run() }
        #else
        showSettings()
        #endif
    }

    func checkInstallation() {
        guard link == nil, !ending, !reconnecting else { return }
        let install = Installation.find()
        let phase = install == nil ? "missing" : install!.running.isEmpty ? "idle" : "external"
        if info.phase != phase {
            info = StreamInfo(phase: phase)
            updatePages()
        }
    }

    private func model() -> JSONObject {
        ["preferences": preferences.json, "phase": info.phase, "keys": info.keys,
         "native": info.native, "resetId": resetId, "lang": lang,
         "armed": confirmation.armed, "capturing": captureInProgress, "notice": notice]
    }

    private func updatePages() {
        let current = model()
        settingsPage?.update(current)
        padPage?.update(current)
        updateOverlay()
    }

    private func updateOverlay() {
        guard info.toolsAvailable, link?.foreground == true, padPage.ready, !ending else {
            if panel.isVisible { suspendPad() }
            return
        }
        panel.present(in: info.frame)
    }

    private func suspendPad() {
        confirmation.cancel()
        link?.release()
        lastHold = 0
        resetId += 1
        mouseGeneration += 1
        panel.dismiss()
        padPage.update(model())
    }

    private func endMouse() {
        // A final safety net for a WebKit process that misses mouseUp.
        // A new press invalidates this check.
        mouseGeneration += 1
        let stamp = mouseGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
            guard let self, self.mouseGeneration == stamp, self.panel.isVisible,
                  NSEvent.pressedMouseButtons & 3 == 0 else { return }
            self.padPage.view.evaluateJavaScript("window.controllerMouseEnded?.()")
        }
    }

    private func padMessage(_ type: String, _ data: Any?) {
        switch type {
        case "ready": updatePages()
        case "regions": panel.receive(data)
        case "heartbeat":
            if lastHold > 0, let id = data as? Int, id == resetId, panel.isVisible {
                lastHold = ProcessInfo.processInfo.systemUptime
            }
        case "input":
            guard let payload = data as? JSONObject, let id = payload["id"] as? Int, id == resetId else { return }
            guard let state = InputFilter.sanitize(payload["pressures"]) else { releaseAll(); return }
            if state.isEmpty { lastHold = 0; link?.release(); return }
            guard panel.isVisible, preferences.virtual_gamepad_enabled, link?.foreground == true, info.ready else {
                link?.release(); return
            }
            if confirmation.armed { confirmation.cancel(); padPage.update(model()) }
            lastHold = ProcessInfo.processInfo.systemUptime
            link?.send(state)
        case "hide", "capture", "closeStream":
            guard let id = data as? Int, id == resetId, panel.isVisible,
                  let link, link.foreground, info.toolsAvailable, !ending else { return }
            if type == "hide" { toggleVisibility(); return }
            guard !captureInProgress else { return }
            if type == "capture" { capture(link); return }
            if confirmation.click(id, at: now) {
                clearNotice()
                releaseAll()
                link.disconnectAndQuit()
            } else {
                padPage.update(model())
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.02) { [weak self] in
                    guard let self, !self.ending else { return }
                    self.confirmation.expire(at: self.now)
                    self.padPage.update(self.model())
                }
            }
        default: break
        }
    }

    private func clearNotice() {
        noticeGeneration += 1
        notice = ""
        status?.button?.toolTip = "XStreaming Controller"
    }

    private func notify(_ message: String) {
        noticeGeneration += 1
        let generation = noticeGeneration
        notice = message
        status.button?.toolTip = message
        updatePages()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.5) { [weak self] in
            guard let self, self.noticeGeneration == generation, !self.ending else { return }
            self.clearNotice()
            self.updatePages()
        }
    }

    private func capture(_ active: StreamLink) {
        confirmation.cancel()
        clearNotice()
        captureInProgress = true
        let generation = active.sessionGeneration
        notice = local("正在确认微信输入法…", "Checking WeType…")
        updatePages()
        Task { @MainActor [weak self, weak active] in
            guard let self else { return }
            let outcome = await self.screenshots.run(available: {
                guard let active else { return false }
                return !self.ending && self.link === active && active.sessionGeneration == generation &&
                    active.foreground && self.info.toolsAvailable && self.panel.isVisible
            }, frame: { verified in
                guard let active else { return nil }
                self.notice = self.local("正在截取游戏画面并复制，等待微信输入法读取…", "Copying the game frame and waiting for WeType…")
                self.padPage.update(self.model())
                return await active.copyFrame(generation: generation, verified: verified)
            })
            self.captureInProgress = false
            if !self.ending { self.notify(self.message(for: outcome)) }
        }
    }

    private func message(for result: CaptureResult) -> String {
        let text: String
        switch result.outcome {
        case .copied: text = local("游戏画面已复制到剪贴板，请等待手机端接收。", "Game frame copied. Please wait for it on your phone.")
        case .missing: text = local("请安装并启用微信输入法，已取消截屏。", "Install and enable WeType. Capture cancelled.")
        case .unknown: text = local("无法确认当前输入法或安全恢复方式，已取消截屏。", "Could not verify the input source or its recovery. Capture cancelled.")
        case .switching: text = local("未能确认微信输入法已激活，未复制图片。", "WeType activation could not be verified. No image was copied.")
        case .unavailable: text = local("暂时无法读取游戏画面，请在视频播放时重试。", "No game frame available. Retry while video is playing.")
        case .write: text = local("截屏失败，未能将图片写入剪贴板。", "Could not write the image to the clipboard.")
        case .interrupted: text = local("串流状态已变化，截屏已取消。", "The stream changed. Capture cancelled.")
        case .clipboardChanged: text = local("已复制图片，随后剪贴板被替换，无法确认同步。", "Image copied, then the clipboard changed. Sync is unconfirmed.")
        case .unconfirmed: text = local("图片已复制，微信输入法的同步状态未知。", "Image copied. WeType sync is unconfirmed.")
        case .busy: text = local("上一张截屏仍在处理中。", "Another capture is still in progress.")
        }
        return result.restored ? text : text + local(" 未能确认原输入法已恢复，请检查输入源。", " Check your input source. Restoration could not be verified.")
    }

    private func settingMessage(_ type: String, _ data: Any?) {
        switch type {
        case "ready": updatePages()
        case "preferences":
            guard let raw = data as? JSONObject, let bytes = try? JSONSerialization.data(withJSONObject: raw),
                  let next = Preferences.decode(bytes) else { return }
            preferences = next
            preferences.save()
            // The settings renderer already has this slider value. Only
            // update the overlay to avoid stale round trips during a drag.
            padPage.update(model())
            updateOverlay()
        case "language":
            guard let value = data as? String, ["zh", "en"].contains(value) else { return }
            lang = value
            UserDefaults.standard.set(value, forKey: "Language")
            buildMainMenu()
            updatePages()
        case "hide": toggleVisibility()
        case "activate": activatePlayer()
        case "launch": startStream()
        case "manual": openOnly()
        default: break
        }
    }

    @objc func activeChanged() {
        if link?.foreground != true {
            link?.pause()
            if panel.isVisible { suspendPad() }
        }
    }

    @objc func sleeping() {
        if captureInProgress { screenshots.shutdown() }
        link?.pause()
        suspendPad()
    }

    @objc func startStream() { launch(connect: true) }
    @objc func openOnly() { launch(connect: false) }

    private func launch(connect: Bool) {
        guard !ending, !reconnecting else { return }
        if let link {
            if connect && info.phase == "waiting" { link.requestConsole() }
            activatePlayer()
            return
        }
        guard let install = Installation.find() else { checkInstallation(); return }
        if !install.running.isEmpty { askToReopen(connect: connect); return }
        guard let url = Bundle.main.url(forResource: "stream", withExtension: "js"),
              let script = try? String(contentsOf: url, encoding: .utf8),
              let second = Bundle.main.url(forResource: "home", withExtension: "js"),
              let home = try? String(contentsOf: second, encoding: .utf8) else { return }
        clearNotice()
        do {
            let controller = try StreamLink(installation: install, script: script, home: home)
            link = controller
            info = controller.info
            updatePages()
            controller.onChange = { [weak self, weak controller] next in
                guard let self, self.link === controller else { return }
                let old = self.info
                self.info = next
                if next.phase != old.phase || next.keys != old.keys || next.native != old.native { self.updatePages() }
                else { self.updateOverlay() }
            }
            controller.onExit = { [weak self, weak controller] in
                guard let self, self.link === controller, !self.ending else { return }
                self.suspendPad()
                self.link = nil
                self.info = StreamInfo(phase: "idle")
                self.updatePages()
            }
            controller.onIssue = { [weak self, weak controller] _ in
                guard let self, self.link === controller else { return }
                self.notify(self.local("未能确认安全断开，已保留 XStreaming。请在原版中手动断开。", "Disconnect could not be verified. XStreaming was left open. Please disconnect in the app."))
            }
            if connect { controller.requestConsole() }
            controller.start()
            window.orderOut(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, weak controller] in
                guard let self, self.link === controller, !self.info.toolsAvailable else { return }
                self.activatePlayer()
            }
        } catch {
            info = StreamInfo(phase: "error")
            updatePages()
        }
    }

    private func askToReopen(connect: Bool) {
        guard link == nil, !reconnecting, let running = Installation.find()?.running, running.count == 1 else {
            showSettings()
            return
        }
        let alert = NSAlert()
        alert.messageText = local("重新打开原版 XStreaming？", "Reopen XStreaming?")
        alert.informativeText = local("需要由控制器启动才能建立专用连接。请先结束正在进行的串流，原版会正常退出并重新打开。", "The private connection is created at launch. Finish any active stream first. XStreaming will quit normally, then reopen.")
        alert.addButton(withTitle: local("重新打开", "Reopen"))
        alert.addButton(withTitle: local("取消", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let app = running[0]
        guard app.terminate() else { return }
        reconnecting = true
        info = StreamInfo(phase: "starting")
        updatePages()
        waitForExit(app, attempts: 75, connect: connect)
    }

    private func waitForExit(_ app: NSRunningApplication, attempts: Int, connect: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.ending else { return }
            if app.isTerminated {
                self.reconnecting = false
                self.launch(connect: connect)
            } else if attempts > 0 {
                self.waitForExit(app, attempts: attempts - 1, connect: connect)
            } else {
                self.reconnecting = false
                self.checkInstallation()
            }
        }
    }

    @objc func activatePlayer() {
        guard let app = link?.pipe.application else { return }
        window.orderOut(nil)
        app.unhide()
        app.activate(options: [.activateAllWindows])
    }

    @objc func showSettings() {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func toggleVisibility() {
        preferences.virtual_gamepad_enabled.toggle()
        preferences.save()
        confirmation.cancel()
        releaseAll()
        updatePages()
    }

    @objc func releaseAll() {
        confirmation.cancel()
        lastHold = 0
        link?.release()
        resetId += 1
        padPage.update(model())
    }

    func windowWillClose(_ notification: Notification) { settingsPage.reset() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        ending = true
        if captureInProgress { screenshots.shutdown() }
        versionCheck?.invalidate()
        holdTimer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if panel != nil { suspendPad() }
        link?.close()
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc func quit() { NSApp.terminate(nil) }

    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let menu = NSMenu()
        menu.addItem(item(local("设置…", "Settings…"), #selector(showSettings), ","))
        menu.addItem(.separator())
        menu.addItem(item(local("退出 XStreaming Controller", "Quit XStreaming Controller"), #selector(quit), "q"))
        appItem.submenu = menu
        main.addItem(appItem)
        let windowItem = NSMenuItem()
        let windows = NSMenu(title: local("窗口", "Window"))
        windows.addItem(withTitle: local("关闭窗口", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windows
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if link == nil || info.phase == "waiting" {
            menu.addItem(item(local("打开 XStreaming 串流", "Start XStreaming stream"), #selector(startStream)))
            menu.addItem(item(local("仅打开应用", "Open app only"), #selector(openOnly)))
        } else {
            menu.addItem(item(local("切回 XStreaming", "Return to XStreaming"), #selector(activatePlayer)))
        }
        menu.addItem(.separator())
        menu.addItem(item(preferences.virtual_gamepad_enabled ? local("隐藏虚拟手柄", "Hide Virtual Gamepad") : local("显示虚拟手柄", "Show Virtual Gamepad"), #selector(toggleVisibility)))
        menu.addItem(item(local("松开全部按键", "Release All Controls"), #selector(releaseAll)))
        menu.addItem(item(local("手柄设置…", "Controller Settings…"), #selector(showSettings)))
        menu.addItem(.separator())
        menu.addItem(item(local("退出控制器", "Quit Controller"), #selector(quit)))
    }
}
