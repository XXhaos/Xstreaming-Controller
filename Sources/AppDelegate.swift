import AppKit
import WebKit

final class ControllerApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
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
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.checkInstallation() }
        RunLoop.main.add(timer, forMode: .common)
        versionCheck = timer
        // The native process and the overlay are in separate WebKit processes.
        // A stalled overlay must not keep a pinned gamepad button down.
        let watchdog = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, self.lastHold > 0,
                  ProcessInfo.processInfo.systemUptime - self.lastHold > 1.5 else { return }
            self.releaseAll()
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
         "native": info.native, "resetId": resetId, "lang": lang]
    }

    private func updatePages() {
        let current = model()
        settingsPage?.update(current)
        padPage?.update(current)
        updateOverlay()
    }

    private func updateOverlay() {
        guard info.ready, preferences.virtual_gamepad_enabled, link?.foreground == true, padPage.ready, !ending else {
            if panel.isVisible { suspendPad() }
            return
        }
        panel.present(in: info.frame)
    }

    private func suspendPad() {
        link?.release()
        lastHold = 0
        resetId += 1
        mouseGeneration += 1
        panel.dismiss()
        padPage.update(model())
    }

    private func endMouse() {
        // A final safety net for a WebKit process that misses mouseUp.
        // A new press invalidates this check, and deliberate pins survive it.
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
            lastHold = ProcessInfo.processInfo.systemUptime
            link?.send(state)
        case "hide": if panel.isVisible { toggleVisibility() }
        default: break
        }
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
        case "activate": activatePlayer()
        case "launch": launch()
        case "reopen": askToReopen()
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
        link?.pause()
        suspendPad()
    }

    @objc func launch() {
        guard link == nil, !ending, let install = Installation.find() else { return }
        if !install.running.isEmpty { checkInstallation(); return }
        guard let url = Bundle.main.url(forResource: "stream", withExtension: "js"),
              let script = try? String(contentsOf: url, encoding: .utf8) else { return }
        do {
            let controller = try StreamLink(installation: install, script: script)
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
            controller.start()
            window.orderOut(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.activatePlayer() }
        } catch {
            info = StreamInfo(phase: "error")
            updatePages()
        }
    }

    @objc func askToReopen() {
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
        waitForExit(app, attempts: 75)
    }

    private func waitForExit(_ app: NSRunningApplication, attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.ending else { return }
            if app.isTerminated {
                self.reconnecting = false
                self.launch()
            } else if attempts > 0 {
                self.waitForExit(app, attempts: attempts - 1)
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
        if !preferences.virtual_gamepad_enabled { suspendPad() }
        updatePages()
    }

    @objc func releaseAll() {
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
        if link == nil {
            let external = info.phase == "external"
            menu.addItem(item(external ? local("重新打开并连接…", "Reopen & Connect…") : local("打开 XStreaming", "Open XStreaming"),
                              external ? #selector(askToReopen) : #selector(launch)))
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
