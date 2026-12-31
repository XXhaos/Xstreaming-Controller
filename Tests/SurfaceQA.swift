#if QA
import AppKit
import WebKit

// Offline smoke tests. All mouse messages are delivered directly to an
// in-process test window. There is no system event posting or player link.
@MainActor
final class SurfaceQA {
    private let app: ControllerApp
    private var samples: [[String: Double]] = []
    private var boxes: [String: [Double]] = [:]
    private var failures = 0
    private var number = 0
    private var tools: [String] = []
    private var panelModel: JSONObject = [:]
    private var confirmation = ToolbarConfirmation()
    private var exits = 0
    private var regions = 0
    private var checks = 0
    private var profileResponse: JSONObject?
    private var panel: GamepadPanel { app.panel }
    private var pad: LocalView { app.padPage }
    private var settings: LocalView { app.settingsPage }
    private var latest: [String: Double] { samples.last ?? [:] }

    init(_ app: ControllerApp) { self.app = app }

    func ensure(_ value: Bool, _ name: String) {
        checks += 1
        if !value { failures += 1 }
        print(value ? "PASS" : "FAIL", name)
    }

    func advance(_ ms: Int = 85) async {
        try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
    }

    func readLayout(_ view: WKWebView) async -> [String: [Double]] {
        let script = """
        Object.fromEntries([...document.querySelectorAll('[data-pad],[data-pad-tool]')].map(b=>{
          const r=b.getBoundingClientRect()
          return [b.dataset.pad || b.dataset.padTool, [r.left+r.width/2,r.top+r.height/2,r.width,r.height]]
        }))
        """
        return (try? await view.evaluateJavaScript(script)) as? [String: [Double]] ?? [:]
    }

    func mouse(_ type: NSEvent.EventType, _ name: String, _ xOffset: Double = 0, _ yOffset: Double = 0) {
        guard let b = boxes[name], b.count == 4 else { ensure(false, "missing " + name); return }
        let point = NSPoint(x: b[0] + xOffset * b[2], y: panel.frame.height - b[1] - yOffset * b[3])
        number += 1
        if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: number, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
            panel.sendEvent(e)
        } else { ensure(false, "construct local event") }
    }

    private func updateConfirmation() {
        panelModel["armed"] = confirmation.pending == .close
        panelModel["logoutArmed"] = confirmation.pending == .logout
        pad.update(panelModel)
    }

    func tap(_ key: String, secondary: Bool = false) async {
        mouse(secondary ? .rightMouseDown : .leftMouseDown, key)
        await advance(35)
        mouse(secondary ? .rightMouseUp : .leftMouseUp, key)
        await advance()
    }

    // Read only aggregate event counts. No event tap, key codes or content.
    func counts() -> [UInt32] {
        [CGEventType.keyDown, .keyUp, .flagsChanged].map {
            CGEventSource.counterForEventType(.combinedSessionState, eventType: $0)
        }
    }

    func settingsMouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) {
        let view = settings.view
        let local = NSPoint(x: x, y: view.isFlipped ? y : view.bounds.height - y)
        number += 1
        if let e = NSEvent.mouseEvent(with: type, location: view.convert(local, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: app.window.windowNumber,
            context: nil, eventNumber: number, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
            app.window.sendEvent(e)
        }
    }

    func run() async {
        let initial = UserDefaults.standard.data(forKey: Preferences.defaultsKey)
        let code = await exercise()
        // Offline fixtures contain only the test panel's validated numerical
        // samples. They are never obtained from a live stream or keyboard.
        if code == 0, let bytes = try? JSONEncoder().encode(samples) {
            let out = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("build/panel-frames.json")
            try? bytes.write(to: out, options:.atomic)
        }
        if let initial { UserDefaults.standard.set(initial, forKey: Preferences.defaultsKey) }
        else { UserDefaults.standard.removeObject(forKey: Preferences.defaultsKey) }
        print("Panel / WebKit assertions: \(checks), failed: \(failures)")
        fflush(stdout)
        exit(code)
    }

    private func exercise() async -> Int32 {
        for _ in 0..<90 {
            if pad.ready && settings.ready { break }
            await advance(100)
        }
        ensure(Installation.find() == nil && app.link == nil && pad.ready && settings.ready,
               "Offline build cannot discover or start an installed player")
        guard pad.ready && settings.ready && app.link == nil else { return 2 }
        await advance(300)
        let preview = await readLayout(settings.view)
        let explanation = (try? await settings.view.evaluateJavaScript("document.querySelector('footer')?.textContent")) as? String ?? ""
        ensure(explanation.contains("点两次") && explanation.contains("/logout 直接执行"), "Settings explain the two different confirmation policies")
        let heading = (try? await settings.view.evaluateJavaScript("document.querySelector('.primary').textContent")) as? String
        ensure(heading == "打开 XStreaming↗", "The 1.0.0 launch label is restored")
        let launchMenu = NSMenu()
        app.menuNeedsUpdate(launchMenu)
        ensure(launchMenu.items.first?.title == "打开 XStreaming" &&
               launchMenu.items.first?.action == #selector(ControllerApp.launch),
               "Menu bar offers a single manual launch entry")
        ensure(launchMenu.items.allSatisfy { $0.submenu == nil }, "No prior capture history at launch")
        for outcome in [CaptureOutcome.missing, .unavailable, .switching, .write, .newerCopy, .copied] {
            app.recordCapture(CaptureResult(outcome))
        }
        app.menuNeedsUpdate(launchMenu)
        let recent = launchMenu.items.first { $0.title == "最近截屏" }?.submenu?.items ?? []
        ensure(recent.count == 5 && recent.first?.title.contains("请在手机端查看") == true &&
               recent.last?.title.contains("无法读取游戏画面") == true,
               "Recent Captures menu retains the last five outcomes with the newest first")
        ensure(recent.allSatisfy { $0.action == nil && $0.keyEquivalent.isEmpty } &&
               recent[1].title.contains("保留新内容") && recent[2].title.contains("写入剪贴板") &&
               recent[3].title.contains("微信输入法已激活"),
               "Menu distinguishes copy conflict, write and activation failures without interactive commands")
        let previousCallback = settings.message
        var requested: [String] = []
        settings.message = { action, _ in requested.append(action) }
        for (phase, label, action) in [
            ("idle", "打开 XStreaming", "launch"),
            ("external", "重新打开并连接", "reopen"),
            ("waiting", "切回 XStreaming", "activate"),
            ("ready", "切回 XStreaming", "activate")
        ] {
            settings.update(["preferences":Preferences().json, "phase":phase, "resetId":0,
                             "keys":[String:String](), "native":false, "lang":"zh"])
            await advance()
            let title = (try? await settings.view.evaluateJavaScript("""
                (() => {
                  const button = document.querySelector(".primary");
                  if (document.querySelector(".manual") || button.disabled) return "unexpected";
                  button.click();
                  return button.firstChild.textContent;
                })()
            """)) as? String
            await advance()
            ensure(title == label && requested == [action] && app.link == nil, "Offline primary-button behavior " + phase)
            requested.removeAll()
        }
        settings.message = previousCallback
        settings.update(["preferences":Preferences.read().json, "phase":"missing", "resetId":0,
                         "keys":[String:String](), "native":false, "lang":"zh"])
        await advance()
        let disabled = (try? await settings.view.evaluateJavaScript("""
          document.querySelector('[data-pad-tool=capture]').disabled && document.querySelector('[data-pad-tool=close]').disabled &&
          document.querySelector('[data-pad-tool=account]').disabled && document.querySelector('[data-pad-tool=gameQuit]').disabled && document.querySelector('[data-pad-tool=apex]').disabled
        """)) as? Bool
        let separated=(try? await settings.view.evaluateJavaScript("""
          document.querySelector(".vg-tools").getBoundingClientRect().top >=
            document.querySelector(".stage-top").getBoundingClientRect().bottom+4
        """)) as? Bool
        ensure(separated == true, "Settings toolbar clears the preview label and edit button")
        ensure(disabled == true && preview["hide"] != nil && preview["hold"] == nil, "Preview cannot navigate, capture or close, and has no lock control")
        _ = try? await settings.view.evaluateJavaScript("document.querySelector('[data-pad-tool=hide]').click()")
        await advance()
        let hidden = await readLayout(settings.view)
        ensure(hidden["A"] == nil && hidden["hide"] == preview["hide"] && !Preferences.read().virtual_gamepad_enabled, "Eye persists in hidden preview")
        _ = try? await settings.view.evaluateJavaScript("document.querySelector('[data-pad-tool=hide]').click()")
        await advance()
        ensure(Preferences.read().virtual_gamepad_enabled, "Same eye button restores the preview")

        ensure(preview["A"] != nil && preview["RightStick"] != nil && preview["Nexus"] != nil, "Preview renders the controls")
        _ = try? await settings.view.evaluateJavaScript("document.querySelector('.reset').click()")
        await advance()
        let ranges = (try? await settings.view.evaluateJavaScript("""
          Array.from(document.querySelectorAll('input[type=range]'),(el,i)=>{
            const r=el.getBoundingClientRect();return [r.left+r.width*(i===0?0.28:0.71),r.top+r.height/2]
          })
        """)) as? [[Double]] ?? []
        for point in ranges where point.count == 2 {
            settingsMouse(.leftMouseDown, point[0], point[1])
            await advance(45)
            settingsMouse(.leftMouseUp, point[0], point[1])
            await advance()
        }
        let changed = Preferences.read()
        ensure(changed.virtual_gamepad_opacity < 0.55 && changed.virtual_gamepad_scale > 1.05, "Opacity and scale saved after native slider clicks")
        let wasEnabled = changed.virtual_gamepad_enabled
        _ = try? await settings.view.evaluateJavaScript("document.querySelector('[role=switch]').click()")
        await advance()
        ensure(Preferences.read().virtual_gamepad_enabled != wasEnabled, "Enable / hide switch saved")
        _ = try? await settings.view.evaluateJavaScript("document.querySelector('[role=switch]').click()")
        await advance()
        _ = try? await settings.view.evaluateJavaScript("document.querySelector('.edit').click()")
        await advance()
        if let pt = await readLayout(settings.view)["Y"] {
            settingsMouse(.leftMouseDown, pt[0], pt[1])
            await advance(45)
            settingsMouse(.leftMouseDragged, pt[0] - 44, pt[1] - 47)
            await advance()
            settingsMouse(.leftMouseUp, pt[0] - 44, pt[1] - 47)
            await advance()
        }
        ensure(Preferences.read().virtual_gamepad_layout["face"] != nil, "Native settings drag persists the face-button group")
        _ = try? await settings.view.evaluateJavaScript("document.querySelector('.edit').click()")
        await advance()
        let settingScript = """
        (()=>{document.querySelectorAll('.segmented button')[1].click();return true})()
        """
        _ = try? await settings.view.evaluateJavaScript(settingScript)
        await advance(140)
        ensure(Preferences.read().virtual_gamepad_position == "raised", "Preset persisted through AppKit")
        _ = try? await settings.view.evaluateJavaScript("document.querySelector('.reset').click()")
        await advance(140)
        let reset = Preferences.read()
        ensure(reset.virtual_gamepad_position == "standard" && reset.virtual_gamepad_layout.isEmpty &&
               reset.virtual_gamepad_scale == 1 && reset.virtual_gamepad_opacity == 0.6, "Reset persisted through AppKit")
        // Use the offline idle model in the manual. The QA executable still
        // cannot resolve Installation.find() or launch the official app.
        settings.update(["preferences":reset.json, "phase":"idle", "resetId":0, "keys":[String:String](),
                         "native":false, "lang":"zh"])
        await advance(160)
        if let image = try? await settings.view.takeSnapshot(configuration: nil),
           let data = image.tiffRepresentation, let rep = NSBitmapImageRep(data: data),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: "build/settings-preview.png"))
        }
        app.window.orderOut(nil)
        await advance(180)
        let keys = Dictionary(uniqueKeysWithValues: InputFilter.all.map { ($0, "test-" + $0) })
        pad.message = { [weak self] kind, value in
            guard let self else { return }
            if kind == "regions" {
                self.panel.receive(value)
                self.regions = (value as? [[Double]])?.count ?? 0
            }
            if kind == "profileChoice" { self.profileResponse = value as? JSONObject }
            if ["whitelist", "logout", "cancelProfiles", "closeStream", "capture", "hide", "addAccount", "cancelAccount", "dismissCode", "apex", "gameQuit", "cancelGameQuit"].contains(kind), let id = value as? Int, id == 100 {
                self.tools.append(kind)
                var accepted = false
                if kind == "closeStream" || kind == "logout" {
                    accepted = self.confirmation.click(kind == "logout" ? .logout : .close, overlay:id, session:8, at:ProcessInfo.processInfo.systemUptime)
                    if !accepted {
                        DispatchQueue.main.asyncAfter(deadline:.now()+3.02) { [weak self] in
                            guard let self else { return }
                            self.confirmation.expire(at:ProcessInfo.processInfo.systemUptime)
                            self.updateConfirmation()
                        }
                    }
                } else { self.confirmation.cancel() }
                if kind == "whitelist" || (kind == "logout" && accepted) {
                    self.panelModel["profileStage"] = "readingProfiles"
                    self.panelModel["profileMode"] = kind
                }
                if kind == "cancelProfiles" {
                    self.panelModel["profileStage"] = ""
                    self.panelModel["profileMode"] = ""
                    self.panelModel.removeValue(forKey:"profileReview")
                }
                if kind == "apex" { self.panelModel["gameStage"] = "apex_finding" }
                if kind == "gameQuit" { self.panelModel["gameStage"] = "finding_game" }
                if kind == "cancelGameQuit" { self.panelModel["gameStage"] = "" }
                if kind == "addAccount" { self.panelModel["accountStage"] = "picker" }
                if kind == "cancelAccount" { self.panelModel["accountStage"] = "" }
                if kind == "dismissCode" { self.panel.clearCode() }
                if kind == "closeStream" && accepted { self.exits += 1 }
                if kind == "hide", var prefs = self.panelModel["preferences"] as? JSONObject {
                    prefs["virtual_gamepad_enabled"] = !(prefs["virtual_gamepad_enabled"] as? Bool ?? false)
                    self.panelModel["preferences"] = prefs
                }
                self.updateConfirmation()
            }
            if kind == "input", let payload = value as? JSONObject,
               let state = InputFilter.sanitize(payload["pressures"]) {
                self.samples.append(state)
            }
        }
        let prefs = Preferences()
        let model: JSONObject = ["preferences":prefs.json, "phase":"ready", "resetId":100, "console":true,
                                 "keys":keys, "native":false, "lang":"zh"]
        panelModel = model
        panel.codeCleared = { [weak self] in
            guard let self else { return }
            self.panelModel["showingCode"] = false
            self.pad.update(self.panelModel)
        }
        let visible = NSScreen.main?.visibleFrame ?? CGRect(x:0,y:0,width:1280,height:720)
        panel.present(in: CGRect(x:visible.minX + 15, y:visible.minY + 15, width:960, height:540))
        pad.update(model)
        await advance(450)
        boxes = await readLayout(pad.view)
        ensure(boxes.count == 24, "All 16 controls plus eight toolbar buttons are present")
        ensure(panel.isVisible && !panel.isKeyWindow && !panel.isMainWindow &&
               !panel.canBecomeKey && !panel.canBecomeMain && !panel.isOpaque &&
               panel.styleMask.contains(.nonactivatingPanel), "Transparent nonactivating panel")
        guard boxes["A"] != nil else { return 2 }
        var partial = model
        partial["keys"] = ["B":"test-B"]
        pad.update(partial)
        await advance(120)
        let limited = (try? await pad.view.evaluateJavaScript("""
          ['A','DPad','LeftStick','RightStick'].every(name =>
            document.querySelector('[data-pad="'+name+'"]').getAttribute('aria-disabled') === 'true')
          """)) as? Bool
        let partialStart = samples.count
        await tap("A")
        await tap("DPad", secondary:true)
        await tap("RightStick")
        ensure(limited == true && samples.dropFirst(partialStart).allSatisfy { $0.isEmpty },
               "Unbound controls cannot emit input")
        pad.update(model)
        await advance(120)
        let trace = ProcessInfo.processInfo.environment["XSC_TRACE_DRAG"] == "1"
        if trace {
            _ = try? await pad.view.evaluateJavaScript("""
              window.traces = [];
              for (const kind of ['pointerdown','pointermove','pointerup','lostpointercapture','pointercancel']) {
                window.addEventListener(kind, e => window.traces.push([kind,e.pointerId,e.buttons,e.clientX,e.clientY,e.target?.dataset?.pad].join('/')),true)
              }
              true
            """)
        }
        let beforeKeys = counts()
        let beforeModifiers = NSEvent.modifierFlags
        let beforeFocus = NSWorkspace.shared.frontmostApplication?.processIdentifier
        for name in ["A","B","X","Y","LeftTrigger","RightTrigger","LeftShoulder","RightShoulder",
                     "Menu","View","Nexus","LeftThumb","RightThumb"] {
            let start = samples.count
            await tap(name)
            ensure(samples.dropFirst(start).contains { $0[name] == 1 } && latest.isEmpty, "Mouse down/up " + name)
        }
        ensure(beforeKeys == counts() && beforeModifiers == NSEvent.modifierFlags, "No system key or modifier events during all 13 button clicks")
        ensure(beforeFocus == NSWorkspace.shared.frontmostApplication?.processIdentifier && !panel.isKeyWindow, "No foreground or key-window change during mouse input")
        mouse(.leftMouseDown, "DPad", 0.32, 0)
        await advance()
        ensure(latest == ["DPadRight":1], "D-pad right")
        mouse(.leftMouseDragged, "DPad", 0.26, -0.26)
        await advance()
        ensure(latest == ["DPadRight":1, "DPadUp":1], "D-pad diagonal")
        mouse(.leftMouseUp, "DPad", 0.26, -0.26)
        await advance()
        ensure(latest.isEmpty, "D-pad neutral")
        for side in ["Left", "Right"] {
            let name = side + "Stick"
            let field = side + "ThumbXAxisMinus"
            mouse(.leftMouseDown, name)
            await advance(40)
            mouse(.leftMouseDragged, name, 0.15, 0)
            await advance()
            let partial = latest[field] ?? 0
            mouse(.leftMouseDragged, name, 0.62, 0)
            await advance()
            if trace { print("axis", name, partial, latest) }
            ensure((0.25...0.7).contains(partial) && (latest[field] ?? 0) > 0.96, side + " continuous fractional drag and clamp")
            mouse(.leftMouseUp, name, 0.62, 0)
            await advance()
            ensure(latest.isEmpty, side + " recentered on mouse up")
        }
        mouse(.leftMouseDown, "A"); await advance()
        mouse(.leftMouseDragged, "A", 1.4, 0); await advance()
        if trace {
            print("Local PointerEvent trace", (try? await pad.view.evaluateJavaScript("window.traces.slice(-22)")) ?? "")
        }
        ensure(latest.isEmpty, "Moving outside a button releases it before mouse up")
        mouse(.leftMouseUp, "A", 1.4, 0); await advance()
        let first = samples.count
        for _ in 0..<12 {
            mouse(.leftMouseDown, "X"); await advance(14)
            mouse(.leftMouseUp, "X"); await advance(14)
        }
        await advance(160)
        ensure(samples.dropFirst(first).filter { $0["X"] == 1 }.count == 12 && latest.isEmpty, "12 rapid mouse clicks")
        let beforeRight = samples.count
        await tap("LeftTrigger", secondary:true)
        await tap("RightTrigger", secondary:true)
        ensure(samples.dropFirst(beforeRight).allSatisfy { $0.isEmpty } && latest.isEmpty, "Right clicks neither latch nor emit any control")
        let visibleBoxes = boxes
        ensure((boxes["hide"]?[0] ?? 0) < (boxes["capture"]?[0] ?? 0) &&
               (boxes["capture"]?[0] ?? 0) < (boxes["account"]?[0] ?? 0) &&
               (boxes["account"]?[0] ?? 0) < (boxes["apex"]?[0] ?? 0) &&
               (boxes["apex"]?[0] ?? 0) < (boxes["gameQuit"]?[0] ?? 0) &&
               (boxes["gameQuit"]?[0] ?? 0) < (boxes["whitelist"]?[0] ?? 0) &&
               (boxes["whitelist"]?[0] ?? 0) < (boxes["logout"]?[0] ?? 0) &&
               (boxes["logout"]?[0] ?? 0) < (boxes["close"]?[0] ?? 0), "Toolbar order includes whitelist and logout before close")
        let codeAction = try? await pad.view.evaluateJavaScript("""
            (() => {
              const tool = document.querySelector('[data-pad-tool=account]');
              return tool.previousElementSibling.dataset.padTool === 'capture' &&
                tool.textContent === '获取登录码' && tool.title.includes('微信输入法') &&
                tool.title.includes('不会发送 Bot 消息');
            })()
        """)
        ensure(codeAction as? Bool == true, "Manual get-code control follows Capture and explains local-only delivery")
        await tap("hide")
        boxes = await readLayout(pad.view)
        ensure(boxes.count == 8 && regions == 1 && boxes["hide"] == visibleBoxes["hide"], "Hidden gamepad keeps toolbar and releases all other hit regions")
        let startTools = tools.count
        panelModel["console"] = false
        pad.update(panelModel); await advance()
        await tap("account")
        await tap("gameQuit")
        await tap("whitelist"); await tap("logout"); await tap("apex")
        ensure(tools.count == startTools, "No account, profile or game navigation on xCloud")
        panelModel["console"] = true
        pad.update(panelModel); await advance()
        await tap("account")
        let progress = try? await pad.view.evaluateJavaScript("""
            document.querySelector('[data-pad-tool=account]').textContent === '停止操作' &&
            document.querySelector('.vg-toast')?.textContent.includes('添加新用户')
        """)
        ensure(tools.last == "addAccount" && progress as? Bool == true && latest.isEmpty,
               "One toolbar click starts navigation and shows continuous progress while controls are hidden")
        await tap("account")
        ensure(tools.last == "cancelAccount" && latest.isEmpty, "A second click cancels without gamepad input")
        await tap("gameQuit")
        let quitState = try? await pad.view.evaluateJavaScript("""
          document.querySelector('[data-pad-tool=gameQuit]').textContent === '停止操作' &&
          document.querySelector('[data-pad-tool=account]').disabled &&
          document.querySelector('.vg-toast')?.textContent.includes('当前游戏')
        """)
        ensure(tools.last=="gameQuit" && quitState as? Bool == true && exits == 0, "Quit game starts one task without stopping the stream")
        await tap("gameQuit")
        ensure(tools.last=="cancelGameQuit" && latest.isEmpty && exits == 0,"Game navigation can be canceled without A or disconnect")
        await tap("apex")
        let opening = try? await pad.view.evaluateJavaScript("""
          document.querySelector('[data-pad-tool=apex]').textContent === '停止操作' &&
          document.querySelector('[data-pad-tool=gameQuit]').disabled &&
          document.querySelector('[data-pad-tool=whitelist]').disabled &&
          document.querySelector('.vg-toast')?.textContent.includes('Apex Legends')
        """)
        ensure(tools.last=="apex" && opening as? Bool == true && exits==0,"APEX starts a local, cancelable game task")
        await tap("apex")
        ensure(tools.last=="cancelGameQuit" && latest.isEmpty && exits==0,"APEX cancels without input or stream closure")
        let fixtureTags=["River", "测试玩家#1001", "测试玩家#1002"]
        do {
            let mode = "whitelist"
            await tap(mode)
            ensure(tools.last == mode && latest.isEmpty, "Profile toolbar action starts from the correct button")
            profileResponse=nil
            panelModel["profileStage"]="reviewingProfiles"
            panelModel["profileReview"]=["nonce":"fixture-"+mode,"mode":mode,"tags":fixtureTags,"keep":[1],"stale":false] as JSONObject
            pad.update(panelModel)
            await advance(180)
            let view = try? await pad.view.evaluateJavaScript("""
            (()=>{ let rows=document.querySelectorAll('[data-profile-index]');
              return rows.length===3 && rows[1].textContent.includes('#1001') && rows[2].textContent.includes('#1002') &&
                rows[1].dataset.keep==='true' && rows[2].dataset.keep==='false' &&
                !document.querySelector('[data-pad]') && document.querySelector('.profile-review').getBoundingClientRect().height<530; })()
            """)
            ensure(view as? Bool == true && regions == 2, "Full ID suffix, protected selection and panel hit regions")
            if let image = try? await pad.view.takeSnapshot(configuration:nil),
               let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data:tiff),
               let png = bitmap.representation(using:.png,properties:[:]) {
                try? png.write(to:URL(fileURLWithPath:"build/whitelist-preview.png"))
            }
            _ = try? await pad.view.evaluateJavaScript("document.querySelector('[data-profile-index=\"0\"]').click()")
            await advance()
            _ = try? await pad.view.evaluateJavaScript("document.querySelector('[data-profile-index=\"2\"]').click()")
            await advance()
            _ = try? await pad.view.evaluateJavaScript("document.querySelector('[data-profile-index=\"1\"]').click()")
            await advance()
            _ = try? await pad.view.evaluateJavaScript("document.querySelector('[data-review=save]').click()")
            await advance()
            ensure(profileResponse?["action"] as? String == "save" && profileResponse?["keep"] as? [Int] == [0,2],
                   "Multiple selections, removal from whitelist and save by index only")
            await tap(mode)
            ensure(tools.last == "cancelProfiles" && latest.isEmpty,"Cancel without sending any manual input")
        }
        profileResponse=nil
        let beforeLogout=await readLayout(pad.view)["logout"]
        await tap("logout")
        let warning = try? await pad.view.evaluateJavaScript("""
           document.querySelector('[data-pad-tool=logout]').textContent === '确认移除' &&
           document.querySelector('[data-pad-tool=logout]').dataset.armed === 'true' &&
           document.querySelector('.vg-toast')?.textContent.includes('非白名单') &&
           document.querySelector('.vg-toast')?.textContent.includes('3 秒') &&
           !document.querySelector('.profile-review')
        """)
        ensure(warning as? Bool == true && confirmation.pending == .logout &&
               panelModel["profileMode"] as? String == "" && latest.isEmpty, "First logout only warns, no navigation or input")
        ensure(await readLayout(pad.view)["logout"] == beforeLogout, "Confirmation stays under the pointer")
        let warningCapture=WKSnapshotConfiguration()
        warningCapture.rect=CGRect(x:0,y:0,width:pad.view.bounds.width,height:124)
        if let image = try? await pad.view.takeSnapshot(configuration:warningCapture),
           let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data:tiff),
           let png = bitmap.representation(using:.png,properties:[:]) {
            try? png.write(to:URL(fileURLWithPath:"build/logout-preview.png"))
        }
        await advance(3200)
        ensure(!confirmation.armed && panelModel["profileMode"] as? String == "", "Expired warning cannot start logout")
        await tap("logout"); await tap("close")
        ensure(confirmation.pending == .close && exits == 0, "Logout cannot confirm close")
        await tap("logout")
        ensure(confirmation.pending == .logout && panelModel["profileMode"] as? String == "" && exits == 0, "Close cannot confirm logout")
        await tap("logout")
        let started = try? await pad.view.evaluateJavaScript("""
            document.querySelector('[data-pad-tool=logout]').textContent === '停止操作' &&
            document.querySelector('[data-pad-tool=whitelist]').disabled && !document.querySelector('.profile-review')
        """)
        ensure(started as? Bool == true && !confirmation.armed && panelModel["profileMode"] as? String == "logout" &&
               profileResponse == nil && exits == 0, "Second logout starts exactly one job with no review prompt")
        await tap("logout")
        ensure(tools.last == "cancelProfiles" && latest.isEmpty && !confirmation.armed, "Logout can stop without authorizing a new operation")
        let sample = DeviceCode("TEST1234")!
        func showFixture(_ duration: Double) {
            panel.showCode(sample, caption:"Xbox 登录码", status:"正在通过微信输入法同步…", duration:duration)
            panelModel["showingCode"] = true
            panelModel["syncingCode"] = true
            pad.update(panelModel)
        }
        showFixture(5)
        await advance(150)
        func fields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { v -> [NSTextField] in
                if let field = v as? NSTextField { return [field] }
                return fields(in:v)
            }
        }
        let localDigits = fields(in:pad.view).first { $0.stringValue == sample.value }
        let privateCode = (try? await pad.view.evaluateJavaScript("""
          !document.body.textContent.includes('TEST1234') &&
          document.querySelector('[data-pad-tool=account]').textContent === '收起登录码' &&
          document.querySelector('[data-pad-tool=account]').getAttribute('aria-busy') === 'true'
        """)) as? Bool
        let noSettings = (try? await settings.view.evaluateJavaScript("!document.body.textContent.includes('TEST1234')")) as? Bool
        ensure(privateCode == true && noSettings == true && panel.showingCode && localDigits?.isSelectable == false &&
               !panel.isKeyWindow && !panel.isMainWindow, "Only a nonselectable native panel field displays the synthetic code")
        if let card = localDigits?.superview {
            let box = card.convert(card.bounds, to:pad.view)
            ensure(card.window === panel && pad.view.bounds.contains(box) && box.height >= 60 &&
                   abs(box.midX-pad.view.bounds.midX)<1 && box.minY >= 43 && box.minY < 58,
                   "Code card is centered below the toolbar with no focus or layout change")
        } else { ensure(false, "Native code card rendered") }
        panel.codeStatus("请在手机端查看登录码")
        panelModel["syncingCode"] = false
        pad.update(panelModel); await advance()
        ensure(fields(in:pad.view).contains { $0.stringValue == "请在手机端查看登录码" },
               "Code result asks user to check phone without asserting receipt")
        await tap("account")
        ensure(tools.last == "dismissCode" && localDigits?.stringValue == "" && !panel.showingCode,
               "Dismiss removes and blanks the code, without navigating again")
        showFixture(0.16)
        await advance(320)
        ensure(!panel.showingCode && !fields(in:pad.view).contains { $0.stringValue == sample.value },
               "Code expiry removes native digits")
        panelModel["syncingCode"] = false
        pad.update(panelModel); await advance()
        let startShots = tools.count
        mouse(.leftMouseDown, "capture"); await advance(60)
        ensure(tools.count == startShots + 1 && tools.last == "capture" && latest.isEmpty,
               "Shutter starts on pointer down while controls are hidden")
        mouse(.leftMouseUp, "capture"); await advance()
        ensure(tools.count == startShots + 1, "Mouse release never duplicates a capture")
        await tap("capture", secondary: true)
        ensure(tools.count == startShots + 1, "Secondary button does not capture")
        panelModel["capturing"] = 1
        pad.update(panelModel); await advance()
        let activeShot = (try? await pad.view.evaluateJavaScript("""
            document.querySelector('[data-pad-tool=capture]').textContent === '同步中' &&
            !!document.querySelector('.vg-sync') && !document.querySelector('.vg-toast') &&
            !document.querySelector('[data-pad-tool=close]').disabled &&
            !document.querySelector('[data-pad-tool=capture]').disabled
        """)) as? Bool
        let syncingLayout = await readLayout(pad.view)
        ensure(activeShot == true && syncingLayout["capture"] == visibleBoxes["capture"],
               "Sync state stays inside the button with no toast or layout shift")
        await tap("capture")
        ensure(tools.count == startShots + 2, "Another shutter is available during background sync")
        panelModel["capturing"] = 3
        pad.update(panelModel); await advance()
        let full = (try? await pad.view.evaluateJavaScript("""
            document.querySelector('[data-pad-tool=capture]').textContent === '同步中 3' &&
            document.querySelector('[data-pad-tool=capture]').disabled &&
            !document.querySelector('[data-pad-tool=close]').disabled
        """)) as? Bool
        ensure(full == true, "Full queue displays its count and leaves close available")
        panelModel["capturing"] = 0
        panelModel["notice"] = "截屏完成，请在手机端查看。"
        pad.update(panelModel); await advance()
        let completed = (try? await pad.view.evaluateJavaScript("""
            !document.querySelector('.vg-sync') && document.querySelector('[data-pad-tool=capture]').textContent === '截屏' &&
            document.querySelectorAll('.vg-toast').length === 1 && document.querySelector('.vg-toast').textContent === '截屏完成，请在手机端查看。'
        """)) as? Bool
        ensure(completed == true, "Only the final outcome replaces the persistent sync indicator")
        panelModel["notice"] = ""
        pad.update(panelModel); await advance()
        await tap("hide")
        boxes = await readLayout(pad.view)
        ensure(boxes.count == 24 && regions == 17 && boxes["hide"] == visibleBoxes["hide"], "Second eye click restores all 16 controls at the same coordinates")
        await tap("close")
        let armed = (try? await pad.view.evaluateJavaScript("document.querySelector('[data-pad-tool=close]').textContent")) as? String
        ensure(exits == 0 && confirmation.armed && armed == "确认关闭", "One click only arms a clearly labeled confirmation")
        ensure(await readLayout(pad.view)["close"] == visibleBoxes["close"], "Confirm target does not shift under the pointer")
        await tap("capture")
        ensure(!confirmation.armed && exits == 0, "Capture cancels pending close without sending input")
        await tap("close"); await tap("close")
        ensure(!confirmation.armed && exits == 1 && latest.isEmpty, "Two quick clicks confirm exactly one simulated disconnect")
        await tap("A")
        ensure(latest.isEmpty, "Toolbar actions leave following clicks neutral")
        pad.reset(); await advance(150)
        ensure(latest.isEmpty, "Native reset leaves the gamepad neutral")
        mouse(.leftMouseDown, "Y"); await advance(125)
        ensure(latest["Y"] == 1, "Mouse held, not a single tap")
        await advance(700)
        ensure(latest.isEmpty, "Lost mouse-up safety net")
        mouse(.leftMouseUp, "Y")
        for (w,h) in [(320,420),(390,510),(480,305),(640,360),(1380,800),(640,790),(1920,1080)] {
            panel.present(in: CGRect(x:visible.minX,y:visible.minY,width:CGFloat(w),height:CGFloat(h)))
            await advance(180)
            let placements = await readLayout(pad.view)
            ensure(placements.count == 24 && placements.values.allSatisfy { r in
                r[0]-r[2]/2 >= -1 && r[1]-r[3]/2 >= -1 && r[0]+r[2]/2 <= Double(w)+1 && r[1]+r[3]/2 <= Double(h)+1
            }, "WebKit resize \(w)×\(h)")
        }
        showFixture(5)
        panel.dismiss()
        ensure(!panel.showingCode && !panel.isVisible && app.link == nil, "Test ends with panel hidden and no player")
        return failures == 0 ? 0 : 1
    }
}
#endif
