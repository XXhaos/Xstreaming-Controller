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
    private var confirmation = ToolbarConfirmation()
    private var batchCount = 0
    private var batchFailure: CaptureResult?
    private var pendingShots = 0
    private var checkingShot = false
    private var ownerShot: FloorpLink?
    private var accountTask: Task<Void, Never>? { didSet { updateAccountIndicator() } }
    private var deliveryID: Int? { didSet { updateAccountIndicator() } }
    private var accountActivity: NSObjectProtocol?
    private var accountRunning: Bool { accountTask != nil || deliveryID != nil }
    private var accountStage: AccountShortcut.Stage?
    private var accountID = 0
    private var accountGeneration = 0
    // Login and Quit share an exclusive navigation task and serial number.
    private var gameStage: String?
    private var launchingApex: Bool { gameStage?.hasPrefix("apex_") == true }
    private var checkingProfiles = false
    private var profileMode: ProfilePurpose?
    private var profileStage: ProfileNavigator.Stage?
    private var profileCaller: FloorpLink?
    private var profileReview: ProfileReview?
    private var profileChoice: ProfileReview.Choice?
    private var checkingGame = false
    private var gameCaller: FloorpLink?
    private var floorp: FloorpLink? { didSet { updateAccountIndicator() } }
    private var floorpTask: Task<Void, Never>?
    private var checkingFloorp = false
    private var checkingStop = false
    private var stopCaller: FloorpLink?
    private var showOnFailedPairing = false
    private var floorpNavigating = false
    private var captureEpoch = 0
    // Diagnostic only. No image, app state or input-source identifier is kept.
    private var recentCaptures: [(at: Date, result: CaptureResult)] = []
    private var notice = ""
    private var noticeGeneration = 0
    private let screenshots: CaptureCoordinator
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(transfers: CaptureCoordinator? = nil) {
        screenshots = transfers ?? CaptureCoordinator(sources: SystemSources(), clipboard: TransferPasteboard(),
                                                        guardian: InputRestorer())
        super.init()
    }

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
        panel.codeCleared = { [weak self] in
            guard let self, !self.ending else { return }
            self.padPage.update(self.model())
        }
        settingsPage.message = { [weak self] type, data in self?.settingMessage(type, data) }
        padPage.message = { [weak self] type, data in self?.padMessage(type, data) }
        padPage.recovered = { [weak self] in self?.stopAccount(); self?.suspendPad() }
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
                guard let self else { return }
                if let caller = self.floorp, !caller.alive { self.endFloorp(.interrupted) }
                #if !QA
                if self.link != nil { self.checkGameQuit(); self.checkProfiles(); self.checkOwnerScreenshot() }
                if let game=self.gameCaller, !game.alive { self.cancelGameQuit() }
                #endif
                guard self.lastHold > 0,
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
        // Start the shared menu model while the user opens the player.
        // This only recognizes a generated label, never a real frame.
        Task { _ = await AccountShortcut.menusReady() }
        if checkingFloorp { showOnFailedPairing = true }
        else { showSettings() }
        #endif
    }

    func checkInstallation() {
        #if !QA
        checkFloorp()
        #endif
        guard link == nil, !ending, !reconnecting else { return }
        let install = Installation.find()
        let phase = install == nil ? "missing" : install!.running.isEmpty ? "idle" : "external"
        if info.phase != phase {
            info = StreamInfo(phase: phase)
            updatePages()
        }
    }

    private func checkFloorp() {
        guard !ending, !checkingStop, stopCaller == nil else { return }
        // Stop has a separate, authenticated channel so it can interrupt a
        // pending sign-in without ever being treated as a launch request.
        if FloorpLink.ticketPending(operation:.stop) {
            checkingStop = true
            let original = link
            let generation = original?.stopGeneration
            Task { @MainActor [weak self] in
                let caller = await Task.detached(priority:.userInitiated) { FloorpLink.take(.stop) }.value
                guard let self else { return }
                self.checkingStop = false
                guard !self.ending else { return }
                guard let caller, caller.alive else {
                    // A dead socket left by a crashed bot cannot block sign-in.
                    self.checkSignIn()
                    return
                }
                guard self.link === original, original?.stopGeneration == generation,
                      !self.reconnecting, self.stopCaller == nil else { caller.fail(.busy); return }
                await self.runStop(caller)
            }
            return
        }
        checkGameQuit()
        checkProfiles()
        checkOwnerScreenshot()
        checkSignIn()
    }

    // This entry has no path to runFloorp, launchPlayer, requestSignInStart
    // or a virtual button. Pin the session before verifying the local peer.
    private func checkOwnerScreenshot() {
        guard !ending, !checkingShot, ownerShot == nil, !checkingStop, stopCaller == nil,
              FloorpLink.ticketPending(operation:.screenshot) else { return }
        checkingShot = true
        let original = link
        let generation = original?.sessionGeneration
        let playing = original?.info.ownerCanCapture == true
        Task { @MainActor [weak self] in
            let caller = await Task.detached(priority:.userInitiated) { FloorpLink.take(.screenshot) }.value
            guard let self else { return }
            self.checkingShot = false
            guard let caller, caller.alive, !self.ending else { return }
            guard playing, let original, self.link === original, original.sessionGeneration == generation,
                  original.info.ownerCanCapture else { caller.fail(.noStream); return }
            guard !self.checkingStop, self.stopCaller == nil, !self.reconnecting,
                  self.floorp == nil, !self.accountRunning, !self.confirmation.armed,
                  self.pendingShots < CaptureCoordinator.capacity else { caller.fail(.busy); return }
            self.ownerShot = caller
            self.capture(original, caller:caller)
        }
    }

    // The account management paths are passive until an already active,
    // verified Remote Play session belongs to this controller.
    private func checkProfiles() {
        guard !ending, !checkingProfiles, profileCaller == nil, !checkingStop, stopCaller == nil else { return }
        let op: FloorpLink.Operation
        if FloorpLink.ticketPending(operation:.whitelist) { op = .whitelist }
        else if FloorpLink.ticketPending(operation:.logout) { op = .logout }
        else { return }
        checkingProfiles = true
        let original = link
        let generation = original?.sessionGeneration
        let playing = original?.info.ownerCanCapture == true
        Task { @MainActor [weak self] in
            let caller = await Task.detached(priority:.userInitiated) { FloorpLink.take(op) }.value
            guard let self else { return }
            self.checkingProfiles = false
            guard let caller, caller.alive, !self.ending else { return }
            guard playing, let original, self.link === original, generation == original.sessionGeneration,
                  original.info.ownerCanCapture else { caller.fail(.noStream); return }
            guard original.info.console else { caller.fail(.cloud); return }
            guard self.confirmation.pending != .close else { caller.fail(.busy); return }
            // The owner command is a separate request, never a second click.
            self.confirmation.cancel()
            self.padPage.update(self.model())
            self.startProfiles(op == .logout ? .logout : .whitelist, active:original, caller:caller)
        }
    }

    private func startProfiles(_ mode: ProfilePurpose, active: StreamLink, caller: FloorpLink?) {
        guard !ending, !checkingStop, !reconnecting, stopCaller == nil, !accountRunning, floorp == nil,
              !panel.showingCode, !screenshots.busy, pendingShots == 0, lastHold == 0 else {
            if let caller { caller.fail(.busy) }
            else { notify(local("请先结束当前操作。","Finish the current operation first.")) }
            return
        }
        guard active.info.canNavigate else {
            caller?.fail(.noStream)
            notify(local(ProfileResult.noStream.messages.0,ProfileResult.noStream.messages.1))
            return
        }
        confirmation.cancel()
        clearNotice()
        accountID += 1
        let id=accountID, generation=active.sessionGeneration
        accountGeneration=generation
        profileCaller=caller
        profileMode=mode
        profileStage = .openingSettings
        updatePages()
        accountTask = Task { @MainActor [weak self, weak active] in
            guard let active else { return }
            let nav=ProfileNavigator(active,id:id,generation:generation,permitted:{ [weak self] in
                guard let self, self.accountID == id, self.link === active, !self.ending, self.stopCaller == nil,
                      self.profileCaller === caller else { return false }
                return caller?.alive ?? true
            },progress:{ [weak self] stage in
                guard let self, self.accountID == id else { return }
                self.profileStage=stage
                self.updatePages()
            },report:{ [weak self] update in
                guard let self, self.accountID == id, self.profileCaller === caller else { return }
                caller?.report(update)
            })
            let warm = await AccountShortcut.prepare().value
            guard let self, self.accountID == id, !Task.isCancelled else { return }
            let result: ProfileResult
            if !warm { result = .menu }
            else {
                result = await nav.run(mode) { [weak self] review in
                    guard let self, self.accountID == id else { return .cancel }
                    return await self.reviewProfiles(review, nav:nav, id:id, caller:caller)
                }
            }
            guard !self.ending, self.accountID == id, self.link === active, !Task.isCancelled else { return }
            self.profileCaller=nil
            self.profileMode=nil
            self.profileStage=nil
            self.profileReview=nil
            self.profileChoice=nil
            self.accountTask=nil
            caller?.profilesFinished(result)
            self.notify(self.local(result.messages.0,result.messages.1),duration:7)
        }
    }

    private func reviewProfiles(_ review: ProfileReview, nav: ProfileNavigator, id: Int, caller: FloorpLink?) async -> ProfileReview.Choice {
        guard review.purpose == .whitelist, profileMode == .whitelist else { return .cancel }
        if let caller {
            guard caller.offerProfiles(review) else { return .cancel }
        } else {
            profileReview=review
            profileChoice=nil
            updatePages()
        }
        defer {
            if accountID == id { profileReview=nil;profileChoice=nil;updatePages() }
        }
        let expires=now+180
        var nextCheck=now
        while now < expires && !Task.isCancelled && accountID == id {
            if let caller {
                if let reply=caller.readProfileChoice(review) { return reply }
            } else if let profileChoice { return profileChoice }
            if now >= nextCheck {
                guard await nav.valid() else { return .cancel }
                nextCheck=now+0.5
            }
            try? await Task.sleep(nanoseconds:80_000_000)
        }
        return .cancel
    }

    @objc private func cancelProfiles() {
        guard profileMode != nil else { return }
        let removing=profileStage == .removingProfiles
        stopAccount()
        notify(removing ? local("已停止后续操作，已提交的移除无法撤回。请核对主机。","Stopped. Check the console for previously submitted removals.") :
            local("已停止账号操作。","Profile operation stopped."))
    }

    // Bind a /quit request to the session that already exists before the
    // local peer is authenticated. There is deliberately no launch path.
    private func checkGameQuit() {
        guard !ending, !checkingGame, gameCaller == nil, !checkingStop, stopCaller == nil,
            FloorpLink.ticketPending(operation: .gameQuit)
        else { return }
        checkingGame = true
        let original = link
        let generation = original?.sessionGeneration
        let playing = original?.info.ownerCanCapture == true
        Task { @MainActor [weak self] in
            let caller = await Task.detached(priority: .userInitiated) { FloorpLink.take(.gameQuit) }.value
            guard let self else { return }
            self.checkingGame = false
            guard let caller, caller.alive, !self.ending else { return }
            guard playing, let original, self.link === original, original.sessionGeneration == generation,
                original.info.ownerCanCapture
            else { caller.fail(.noStream); return }
            guard original.info.console else { caller.fail(.cloud); return }
            guard !self.confirmation.armed else { caller.fail(.busy); return }
            self.startGameQuit(original, caller: caller)
        }
    }

    private func startApex(_ active: StreamLink) {
        guard !ending, !reconnecting, !checkingStop, stopCaller == nil, floorp == nil,
              !accountRunning, lastHold == 0, !screenshots.busy, pendingShots == 0,
              !panel.showingCode, active.info.canNavigate else {
            notify(local("请先结束当前操作，并确认主机已连接。","Finish the current operation and check the console connection."))
            return
        }
        confirmation.cancel()
        clearNotice()
        accountID+=1
        let id=accountID, generation=active.sessionGeneration
        accountGeneration=generation
        gameStage="apex_finding"
        updatePages()
        accountTask=Task { @MainActor [weak self,weak active] in
            guard let active else {return}
            let navigator=ApexNavigator(active,id:id,generation:generation,permitted:{ [weak self] in
                guard let self else {return false}
                return self.accountID==id && self.link === active && !self.ending && self.stopCaller == nil
            })
            let warmed=await AccountShortcut.gameMenusReady()
            guard let self,self.accountID==id,!Task.isCancelled else{return}
            let result:ApexResult
            if !warmed {result = .menu}
            else {
                result=await navigator.launch { [weak self] stage in
                    guard let self,self.accountID==id else{return}
                    self.gameStage=stage
                    self.updatePages()
                }
            }
            guard self.accountID==id, self.link === active, !self.ending,!Task.isCancelled else{return}
            self.gameStage=nil
            self.accountTask=nil
            self.notify(self.local(result.messages.0,result.messages.1),duration:6)
        }
    }

    private func startGameQuit(_ active: StreamLink, caller: FloorpLink?) {
        guard !ending, !reconnecting, !checkingStop, stopCaller == nil, floorp == nil,
            !accountRunning, lastHold == 0, pendingShots == 0, !panel.showingCode
        else {
            if let caller {
                caller.fail(.busy)
            } else {
                notify(local("请先结束当前操作。", "Finish the current operation first."))
            }
            return
        }
        guard active.info.canNavigate else {
            let reason: GameQuitResult = active.info.console && active.info.keys.isEmpty ? .mapping : .noStream
            caller?.fail(reason == .mapping ? .mapping : .noStream)
            notify(local(reason.messages.0, reason.messages.1))
            return
        }
        confirmation.cancel()
        clearNotice()
        accountID += 1
        let id = accountID, generation = active.sessionGeneration
        accountGeneration = generation
        gameCaller = caller
        gameStage = "finding_game"
        caller?.report(.findingGame)
        updatePages()
        accountTask = Task { @MainActor [weak self, weak active] in
            guard let active else { return }
            // Wait for the same local Vision warm-up as the launch button.
            // A slow first recognition must not spend the Guide deadline.
            let warmed = await AccountShortcut.gameMenusReady()
            guard self?.accountID == id, !Task.isCancelled else { return }
            let result: GameQuitResult = !warmed ? .menu : await GameQuit.run(
                active, id: id, generation: generation,
                permitted: { [weak self] in
                    guard let self, self.accountID == id, !self.ending, self.link === active,
                        self.gameCaller === caller, self.stopCaller == nil
                    else { return false }
                    return caller?.alive ?? true
                },
                progress: { [weak self] committed in
                    guard let self, self.accountID == id, committed else { return }
                    self.gameStage = "checking_exit"
                    caller?.report(.checkingExit)
                    self.updatePages()
                },apexProgress:{ [weak self] signingOut in
                    guard let self,self.accountID==id else{return}
                    self.gameStage=signingOut ? "signing_out_apex" : "rechecking_apex"
                    caller?.report(signingOut ? .signingOutApex : .recheckingApex)
                    self.updatePages()
                })
            guard let self, !self.ending, self.accountID == id, self.link === active, !Task.isCancelled else { return }
            self.gameCaller = nil
            self.gameStage = nil
            self.accountTask = nil
            switch result {
            case .apexClosed: caller?.gameFinished(.apexClosed)
            case .apexBlocked: caller?.fail(.apexBlocked)
            case .quit: caller?.gameFinished(.closed)
            case .noGame: caller?.gameFinished(.noneRunning)
            case .unconfirmed: caller?.fail(.gameUnconfirmed)
            case .mapping: caller?.fail(.mapping)
            case .interrupted: caller?.fail(.interrupted)
            case .noStream: caller?.fail(.noStream)
            case .menu: caller?.fail(.menu)
            }
            let (zh, en) = result.messages
            self.notify(self.local(zh, en))
        }
    }

    @objc private func cancelGameQuit() {
        guard gameStage != nil else { return }
        if launchingApex {
            stopAccount()
            notify(local("已停止后续启动操作。","Stopped further launch actions."))
            return
        }
        let result: GameQuitResult = gameStage == "checking_exit" ? .unconfirmed : .interrupted
        stopAccount()
        notify(local(result.messages.0, result.messages.1))
    }

    private func cancelOwnerShot() {
        ownerShot?.fail(.canceled)
        ownerShot = nil
    }

    private func checkSignIn() {
        if let floorp {
            if !floorp.alive { endFloorp(.canceled) }
            return
        }
        guard !checkingFloorp, FloorpLink.ticketPending() else { return }
        checkingFloorp = true
        Task { @MainActor [weak self] in
            let client = await Task.detached(priority:.userInitiated) { FloorpLink.take() }.value
            guard let self else { return }
            self.checkingFloorp = false
            let showIfStale = self.showOnFailedPairing
            self.showOnFailedPairing = false
            guard let client, client.alive, !self.ending else {
                if showIfStale && !self.ending && self.link == nil { self.showSettings() }
                return
            }
            guard !self.checkingStop, self.stopCaller == nil,
                  self.floorp == nil, self.accountTask == nil, !self.screenshots.busy, !self.reconnecting,
                  !self.confirmation.armed, self.lastHold == 0 else { client.fail(.busy); return }
            self.floorp = client
            self.floorpTask = Task { @MainActor [weak self] in await self?.runFloorp(client) }
        }
    }

    private func runStop(_ caller: FloorpLink) async {
        guard caller.operation == .stop, caller.alive, !ending else { return }
        cancelOwnerShot()
        endFloorp(.canceled)
        guard let active = link else {
            let external = NSRunningApplication.runningApplications(withBundleIdentifier:Installation.id)
                .contains { !$0.isTerminated }
            if external { caller.fail(.external) }
            else { caller.stopped(.idle) }
            return
        }
        guard active.info.phase != "stopping" else { caller.fail(.busy); return }
        if profileMode != nil { stopAccount() }
        stopCaller = caller
        clearNotice()
        releaseAll()
        active.cancelSignInStart()
        await active.stopForOwner(generation: active.stopGeneration, authorized: { [weak self, weak active, weak caller] in
            guard let self, let active, let caller else { return false }
            return self.link === active && self.stopCaller === caller && caller.alive && !self.ending && !self.reconnecting
        }) { [weak self, weak caller] result in
            guard let self, let caller, self.stopCaller === caller else { return }
            self.stopCaller = nil
            switch result {
            case .disconnected: caller.stopped(.stopped)
            case .quitFromList: caller.stopped(.quit)
            case .unconfirmed: caller.fail(.disconnect)
            }
        }
    }

    private func endFloorp(_ failure: FloorpLink.Failure? = nil) {
        guard let caller = floorp else { return }
        floorp = nil
        link?.cancelSignInStart()
        floorpTask?.cancel()
        floorpTask = nil
        let navigating = floorpNavigating
        floorpNavigating = false
        if let failure {
            caller.fail(failure)
            if navigating && accountRunning { stopAccount(); updatePages() }
        }
    }

    /// A request can make exactly one transition from the official console
    /// list. Reuse an existing managed session, never quit an external app.
    private func runFloorp(_ caller: FloorpLink) async {
        guard caller.operation == .signIn, !checkingStop, stopCaller == nil,
              !Task.isCancelled, floorp === caller, caller.alive, !ending else {
            if floorp === caller { endFloorp(.canceled) }
            return
        }
        let started = now
        let freshLaunch = link == nil
        if freshLaunch {
            guard let installed = Installation.find() else { endFloorp(.missing); return }
            guard installed.running.isEmpty else { endFloorp(.external); return }
            launchPlayer(activate: false)
        }
        guard let active = link else { endFloorp(.launch); return }
        guard active.info.phase != "stopping" else { endFloorp(.busy); return }
        guard let url = Bundle.main.url(forResource:"signin-start",withExtension:"js"),
              let script = try? String(contentsOf:url,encoding:.utf8) else { endFloorp(.launch); return }
        var asked = false
        var observedStream = active.info.canNavigate || active.info.toolsAvailable || active.info.phase == "connecting"
        while !Task.isCancelled, floorp === caller {
            guard !ending, caller.alive else { endFloorp(.canceled); return }
            guard link === active else { endFloorp(.connection); return }
            guard now - started < 65 else { endFloorp(.timeout); return }
            if let issue = active.startIssue {
                switch issue {
                case .ambiguous: endFloorp(.selectConsole)
                case .cloud: endFloorp(.cloud)
                case .failed: endFloorp(.connection)
                }
                return
            }
            let stream = active.info
            if stream.toolsAvailable || stream.canNavigate ||
                (stream.phase == "paused" && stream.ownerStop == .ready) {
                guard stream.console else { endFloorp(.cloud); return }
                guard stream.canNavigate else { endFloorp(.mapping); return }
                guard lastHold == 0, !screenshots.busy, !accountRunning else { endFloorp(.busy); return }
                active.cancelSignInStart()
                floorpNavigating = true
                panel.clearCode()
                revealSignInPad()
                startAccount(active, caller:caller)
                return
            }
            if stream.phase == "connecting" || stream.phase == "paused" { observedStream = true }
            if stream.phase == "waiting" {
                guard !observedStream else { endFloorp(.connection); return }
                if !asked && now - started > (freshLaunch ? 2.8 : 0.5) {
                    asked = true
                    active.requestSignInStart(script:script) { [weak self, weak caller] in
                        guard let self, let caller else { return false }
                        return self.floorp === caller && caller.alive && !self.ending
                    }
                }
            }
            if ["error","unsupported","stopping","locked"].contains(stream.phase) {
                endFloorp(.connection); return
            }
            try? await Task.sleep(nanoseconds:150_000_000)
        }
    }

    private func model() -> JSONObject {
        ["preferences": preferences.json, "phase": info.phase, "keys": info.keys,
         "native": info.native, "resetId": resetId, "lang": lang,
         "console": info.console, "gameStage": gameStage ?? "", "accountStage": accountStage?.rawValue ?? "", "showingCode": panel?.showingCode == true,
         "profileMode":profileMode?.rawValue ?? "", "profileStage":profileStage?.rawValue ?? "",
         "profileBot":profileCaller != nil, "syncingCode": screenshots.syncingCode,
         "armed": confirmation.pending == .close, "logoutArmed": confirmation.pending == .logout, "capturing": pendingShots, "captureLimit": CaptureCoordinator.capacity, "notice": notice]
    }

    private func updatePages() {
        var current = model()
        settingsPage?.update(current)
        if let review=profileReview, profileCaller == nil, link?.foreground == true {
            current["profileReview"]=review.json
        }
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
        // Foreground UI and screenshots end here. A one-shot account
        // request has its own ID, verified player and cancellation path.
        captureEpoch += 1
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

    private func confirmed(_ action: ToolbarConfirmation.Action, overlay: Int, link: StreamLink) -> Bool {
        let accepted = confirmation.click(action, overlay:overlay, session:link.sessionGeneration, at:now)
        if !accepted {
            padPage.update(model())
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.02) { [weak self] in
                guard let self, !self.ending else { return }
                self.confirmation.expire(at:self.now)
                self.padPage.update(self.model())
            }
        }
        return accepted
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
            if floorp != nil { endFloorp(.interrupted) }
            if accountRunning || panel.showingCode { stopAccount(); updatePages() }
            if confirmation.armed { confirmation.cancel(); padPage.update(model()) }
            lastHold = ProcessInfo.processInfo.systemUptime
            link?.send(state)
        case "profileChoice":
            guard let review=profileReview, profileCaller == nil, profileChoice == nil,
                  let data=data as? JSONObject, panel.isVisible, link?.foreground == true, info.canNavigate,
                  !ending, let choice=review.choice(data) else { return }
            profileChoice=choice
        case "whitelist", "logout", "cancelProfiles":
            guard let id=data as? Int, id == resetId, panel.isVisible, let link, link.foreground,
                  info.toolsAvailable, info.console, !ending else { return }
            if type == "cancelProfiles" { cancelProfiles(); return }
            guard profileMode == nil else { return }
            if type == "logout" {
                guard info.canNavigate, !accountRunning, !panel.showingCode, !checkingProfiles,
                      !checkingStop, stopCaller == nil, floorp == nil, !screenshots.busy,
                      pendingShots == 0, lastHold == 0 else {
                    confirmation.cancel()
                    notify(local("请先结束当前操作并确认主机串流可用。","Finish the current task and check the console stream first."))
                    return
                }
                guard confirmed(.logout, overlay:id, link:link) else { return }
            } else { confirmation.cancel() }
            startProfiles(type == "logout" ? .logout : .whitelist, active:link, caller:nil)
        case "hide", "capture", "closeStream", "apex", "gameQuit", "cancelGameQuit", "addAccount", "cancelAccount", "dismissCode":
            guard let id = data as? Int, id == resetId, panel.isVisible,
                  let link, link.foreground, info.toolsAvailable, !ending else { return }
            if type != "closeStream" && confirmation.armed { confirmation.cancel(); padPage.update(model()) }
            if profileMode != nil && type != "closeStream" { return }
            if type == "cancelGameQuit" { cancelGameQuit(); return }
            if type == "apex" {
                if info.console && gameStage == nil { startApex(link) }
                return
            }
            if type == "gameQuit" {
                if info.console && gameStage == nil {startGameQuit(link,caller:nil)}
                return
            }
            if type == "dismissCode" { panel.clearCode(); return }
            if ["hide","capture","closeStream"].contains(type) { endFloorp(.interrupted) }
            if type == "addAccount" {
                if floorp != nil { return }
                if accountTask == nil && !panel.showingCode && link.info.console {
                    // Manual requests carry no return channel. Do not infer
                    // a destination from the running bot or clipboard.
                    revealSignInPad()
                    startAccount(link, caller:nil)
                }
                return
            }
            if type == "cancelAccount" {
                guard accountTask != nil else { return }
                stopAccount()
                notify(local("已停止自动导航。", "Navigation stopped."), duration: 2.5)
                return
            }
            if type == "hide" { toggleVisibility(); return }
            if type == "capture" { panel.clearCode(); capture(link); return }
            stopAccount()
            if confirmed(.close, overlay:id, link:link) {
                cancelOwnerShot()
                clearNotice()
                releaseAll()
                link.disconnectAndQuit()
            }
        default: break
        }
    }

    private func stopAccount() {
        panel?.clearCode()
        guard accountRunning else { return }
        accountTask?.cancel()
        gameCaller?.fail(gameStage=="checking_exit" ? .gameUnconfirmed : .interrupted)
        gameCaller=nil
        gameStage=nil
        profileCaller?.fail(.interrupted)
        profileCaller=nil
        profileReview=nil
        profileChoice=nil
        profileMode=nil
        profileStage=nil
        link?.endAccount(accountID,accountGeneration)
        deliveryID = nil
        accountTask = nil
        accountStage = nil
        accountID += 1
        if floorpNavigating { endFloorp(.interrupted) }
    }

    private func revealSignInPad() {
        guard !preferences.virtual_gamepad_enabled else { return }
        preferences.virtual_gamepad_enabled = true
        preferences.save()
        updatePages()
    }

    private func startAccount(_ active: StreamLink, caller: FloorpLink?) {
        guard !ending, accountTask == nil, !screenshots.syncingCode, lastHold == 0 else { return }
        confirmation.cancel()
        clearNotice()
        accountID += 1
        let id = accountID, generation = active.sessionGeneration
        let replacing = screenshots.clipboardVersion
        accountGeneration = generation
        accountStage = .check
        updatePages()
        accountTask = Task { @MainActor [weak self, weak active] in
            guard let active else { return }
            var verified: DeviceCode?
            let outcome = await AccountShortcut.run(active, id: id, generation: generation, progress: { [weak self] stage in
                guard let self, self.accountID == id, self.accountStage != stage else { return }
                self.accountStage = stage
                self.padPage.update(self.model())
            }, onCode: { verified = $0 })
            guard let self, !self.ending, self.link === active,
                  self.accountID == id, !Task.isCancelled else { return }
            self.accountTask = nil
            self.accountStage = nil
            guard active.sessionGeneration == generation, active.info.canNavigate else {
                if caller != nil { self.endFloorp(.interrupted) }
                self.updatePages()
                return
            }
            if let verified, outcome == .signIn || outcome == .alreadyOpen {
                self.clearNotice()
                self.shareCode(verified, on: active, id: id, generation: generation, replacing: replacing, caller:caller)
                return
            }
            if caller != nil {
                switch outcome {
                case .unmapped: self.endFloorp(.mapping)
                case .blocked: self.endFloorp(.restriction)
                case .unclear: self.endFloorp(.menu)
                case .noCode, .uncertain: self.endFloorp(.login)
                case .vision: self.endFloorp(.vision)
                case .unavailable: self.endFloorp(.connection)
                case .warmingTimeout: self.endFloorp(.video)
                default: self.endFloorp(.interrupted)
                }
            }
            let (zh,en) = outcome.messages
            self.notify(self.local(zh,en), duration: 6.5)
        }
    }

    private func shareCode(_ code: DeviceCode, on active: StreamLink, id: Int, generation: Int, replacing: Int,
                           caller: FloorpLink?) {
        deliveryID = id
        let deadline = now + 15
        if active.foreground && panel.isVisible {
            panel.showCode(code, caption: local("Xbox 登录码", "Xbox sign-in code"),
                           status: local("正在通过微信输入法同步…", "Syncing with WeType…"))
        }
        let current = { [weak self, weak active] in
            guard let self, let active else { return false }
            return (caller == nil || (caller === self.floorp && caller?.alive == true)) &&
                !self.ending && self.link === active && self.accountID == id && self.deliveryID == id &&
                self.now < deadline && active.sessionGeneration == generation && active.info.canNavigate
        }
        let submitted = screenshots.submitCode(code, replacing: replacing, available: current, completion: { [weak self] result in
            guard let self, !self.ending else { return }
            let valid = current()
            if self.deliveryID == id { self.deliveryID = nil }
            if let caller, self.floorp === caller {
                if valid {
                    caller.deliver(code, result:result)
                    self.endFloorp()
                } else { self.endFloorp(.interrupted) }
            }
            self.updatePages()
            guard valid else { return }
            let status = self.codeResult(result)
            if self.panel.showingCode { self.panel.codeStatus(status) }
            else { self.notify(status, duration: 4) }
        })
        if !submitted {
            deliveryID = nil
            if caller != nil { endFloorp(.busy) }
            let message = codeResult(CaptureResult(.busy))
            if panel.showingCode { panel.codeStatus(message) }
            else { notify(message) }
        }
        updatePages()
    }

    private func codeResult(_ result: CaptureResult) -> String {
        let message: String
        switch result.outcome {
        case .copied: message = local("登录码已复制，请在手机端查看", "Code copied. Check your phone.")
        case .missing: message = local("未同步，请安装并启用微信输入法", "Enable WeType to sync the code")
        case .newerCopy: message = local("已有新复制内容，未同步登录码", "Newer clipboard item kept. Code not synced.")
        case .clipboardChanged, .unconfirmed:
            message = local("同步状态未确认，请在手机端查看", "Sync unconfirmed. Check your phone.")
        case .write: message = local("登录码未能写入剪贴板", "Could not copy the sign-in code")
        case .unknown, .recovery, .switching:
            message = local("未能安全切换微信输入法，未同步", "Could not activate WeType safely. Not synced.")
        default: message = local("未同步登录码，请重新操作", "Code not synced. Try again.")
        }
        return result.restored ? message : message + local("。请检查原输入法是否已恢复", " · Check your input source")
    }

    private func clearNotice() {
        noticeGeneration += 1
        notice = ""
        status?.button?.toolTip = "XStreaming Controller"
    }

    private func notify(_ message: String, duration: TimeInterval = 5.5) {
        noticeGeneration += 1
        let generation = noticeGeneration
        notice = message
        status.button?.toolTip = message
        updatePages()
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.noticeGeneration == generation, !self.ending else { return }
            self.clearNotice()
            self.updatePages()
        }
    }

    private func capture(_ active: StreamLink, caller: FloorpLink? = nil) {
        guard pendingShots < CaptureCoordinator.capacity else {
            if let caller, ownerShot === caller { ownerShot = nil; caller.fail(.busy) }
            return
        }
        let generation = active.sessionGeneration
        let epoch = captureEpoch
        var verified: Data?
        let available = { [weak self, weak active] in
            guard let self, let active, !self.ending, self.link === active,
                  active.sessionGeneration == generation else { return false }
            if let caller {
                return self.ownerShot === caller && caller.alive && active.info.ownerCanCapture
            }
            return verified != nil || (self.captureEpoch == epoch && active.foreground &&
                                      self.info.toolsAvailable && self.panel.isVisible)
        }
        let accepted = screenshots.submit(available: available, frame: { [weak active] in
            await active?.copyFrame(generation: generation, fromOwner: caller != nil, available: available)
        }, verifiedImage: { png in
            verified = png
        }, completion: { [weak self] result in
            guard let self, !self.ending else { return }
            if let caller {
                guard self.ownerShot === caller else { self.captureFinished(CaptureResult(.interrupted)); return }
                self.ownerShot = nil
            }
            guard let png = verified, result.outcome != .interrupted else {
                caller?.fail(result.outcome == .interrupted ? .canceled : .video)
                self.captureFinished(result)
                return
            }
            // Transfer independently from the clipboard queue. Subsequent
            // mouse-downs can freeze new frames during an upload.
            Task { @MainActor [weak self] in
                let delivery = await FloorpLink.shareScreenshot(png, result:result, caller:caller)
                self?.captureFinished(CaptureResult(result.outcome, restored:result.restored, telegram:delivery))
            }
        })
        guard accepted else {
            if let caller, ownerShot === caller { ownerShot = nil; caller.fail(.busy) }
            return
        }
        confirmation.cancel()
        clearNotice()
        batchCount += 1
        pendingShots += 1
        updatePages()
    }

    private func captureFinished(_ result: CaptureResult) {
        guard !ending else { return }
        pendingShots -= 1
        recordCapture(result)
        if result.outcome != .copied || !result.restored || ![.localOnly, .sent].contains(result.telegram) {
            if batchFailure == nil || !result.restored { batchFailure = result }
        }
        guard pendingShots == 0 else { updatePages(); return }
        defer { batchCount = 0; batchFailure = nil }
        if let failure = batchFailure {
            let prefix = batchCount > 1 ? local("部分截屏未完成。", "Some captures did not complete. ") : ""
            notify(prefix + message(for: failure))
        } else {
            let text = (batchCount > 1 ? local("共 \(batchCount) 张。", "\(batchCount) captures. ") : "") + message(for: result)
            notify(text, duration: 2.4)
        }
    }

    func recordCapture(_ result: CaptureResult) {
        recentCaptures.insert((Date(), result), at: 0)
        if recentCaptures.count > 5 { recentCaptures.removeLast() }
    }

    private func message(for result: CaptureResult) -> String {
        let text: String
        switch result.outcome {
        case .copied: text = result.telegram == .localOnly
            ? local("截屏完成，请在手机端查看。", "Capture complete. Check your phone.")
            : local("微信输入法已复制，请在手机端核对。", "Copied via WeType. Check your phone.")
        case .missing: text = local("未复制，请安装并启用微信输入法。", "Not copied. Enable WeType.")
        case .unknown: text = local("无法确认原输入法，未复制图片。", "Unknown input source. Image not copied.")
        case .recovery: text = local("输入法恢复保护未就绪，未复制图片。", "Input recovery unavailable. Image not copied.")
        case .switching: text = local("未能确认微信输入法已激活，未复制图片。", "WeType activation could not be verified. No image was copied.")
        case .unavailable: text = local("暂时无法读取游戏画面，请在视频播放时重试。", "No game frame available. Retry while video is playing.")
        case .invalidImage: text = local("游戏画面数据不完整，未复制图片。", "Incomplete game frame. No image was copied.")
        case .newerCopy: text = local("截屏期间剪贴板已变化，已保留新内容。", "The clipboard changed. Your newer copy was kept.")
        case .write: text = local("未能将图片写入剪贴板。", "Could not write the image to the clipboard.")
        case .interrupted: text = local("串流状态已变化，截屏已取消。", "The stream changed. Capture cancelled.")
        case .clipboardChanged: text = local("等待期间剪贴板已变化，无法确认同步。", "Clipboard changed during transfer. Sync is unconfirmed.")
        case .unconfirmed: text = local("无法确认微信输入法同步状态，请在手机端查看。", "WeType sync is unconfirmed. Check your phone.")
        case .busy: text = local("上一张截屏仍在处理中。", "Another capture is still in progress.")
        }
        let bot: String
        switch result.telegram {
        case .localOnly: bot = ""
        case .sent: bot = local("Telegram 照片已发送。", "Photo sent to Telegram. ")
        case .offline: bot = local("未连接配对的 Bot，原图未发送。", "Paired bot unavailable. Image not sent. ")
        case .rejected: bot = local("Telegram 照片未发送。", "Telegram image not sent. ")
        case .unconfirmed: bot = local("未收到 Telegram 发送回执，请查看私聊。", "Telegram receipt unconfirmed. Check your chat. ")
        }
        return bot + text + (result.restored ? "" : local(" 请检查原输入法是否已恢复。", " Check your input source."))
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
        cancelOwnerShot()
        endFloorp(.interrupted)
        stopAccount()
        screenshots.shutdown()
        link?.pause()
        suspendPad()
    }

    @objc func launch() { launchPlayer(activate: true) }

    private func launchPlayer(activate: Bool) {
        guard link == nil, !ending, !reconnecting, let install = Installation.find() else { return }
        if !install.running.isEmpty { checkInstallation(); return }
        guard let url = Bundle.main.url(forResource: "stream", withExtension: "js"),
              let script = try? String(contentsOf: url, encoding: .utf8) else { return }
        clearNotice()
        do {
            let controller = try StreamLink(installation: install, script: script)
            link = controller
            info = controller.info
            updatePages()
            controller.onChange = { [weak self, weak controller] next in
                guard let self, self.link === controller else { return }
                let old = self.info
                self.info = next
                if next.phase != old.phase || next.keys != old.keys || next.native != old.native ||
                    next.console != old.console || next.canNavigate != old.canNavigate {
                    if self.confirmation.pending == .logout && (!next.canNavigate || !next.console ||
                        next.keys != old.keys || next.native != old.native) { self.confirmation.cancel() }
                    if !next.canNavigate || next.keys != old.keys || next.native != old.native {
                        self.stopAccount()
                    }
                    self.updatePages()
                }
                else { self.updateOverlay() }
            }
            controller.onExit = { [weak self, weak controller] in
                guard let self, self.link === controller, !self.ending else { return }
                self.cancelOwnerShot()
                self.endFloorp(.connection)
                self.stopAccount()
                self.suspendPad()
                self.link = nil
                self.info = StreamInfo(phase: "idle")
                self.updatePages()
            }
            controller.onIssue = { [weak self, weak controller] _ in
                guard let self, self.link === controller else { return }
                self.notify(self.local("未能确认安全断开，已保留 XStreaming。请在原版中手动断开。", "Disconnect could not be verified. XStreaming was left open. Please disconnect in the app."))
            }
            controller.start()
            Task { @MainActor [weak self, weak controller] in
                guard await AccountShortcut.menusReady(), let self, let controller,
                      !self.ending, self.link === controller, self.gameStage == nil else { return }
                AccountShortcut.prepare()
            }
            guard activate else { return }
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
        endFloorp(.interrupted)
        preferences.virtual_gamepad_enabled.toggle()
        preferences.save()
        confirmation.cancel()
        releaseAll()
        updatePages()
    }

    @objc func releaseAll() {
        stopAccount()
        confirmation.cancel()
        lastHold = 0
        link?.release()
        resetId += 1
        padPage.update(model())
    }

    func windowWillClose(_ notification: Notification) { settingsPage.reset() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if floorp != nil || checkingFloorp || FloorpLink.ticketPending() {
            if floorp == nil { showOnFailedPairing = true }
            checkFloorp()
            return true
        }
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        ending = true
        cancelOwnerShot()
        stopCaller?.fail(.disconnect)
        stopCaller = nil
        endFloorp(.interrupted)
        stopAccount()
        screenshots.shutdown()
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

    private func updateAccountIndicator() {
        let busy = accountRunning || floorp != nil
        status?.button?.title = profileMode != nil ? local(" 账号…"," Profiles…") : launchingApex ? " APEX…" : gameStage != nil ? local(" 退出游戏…"," Quit game…") : busy ? local(" 登录码…", " Sign-in…") : ""
        if busy, accountActivity == nil {
            accountActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                    reason: "User-requested Xbox navigation")
        } else if !busy, let activity = accountActivity {
            ProcessInfo.processInfo.endActivity(activity)
            accountActivity = nil
        }
    }

    @objc private func cancelSignIn() {
        guard accountRunning || floorp != nil else { return }
        endFloorp(.canceled)
        stopAccount()
        notify(local("已停止获取登录码。", "Sign-in request stopped."), duration: 2.5)
    }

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
        if profileMode != nil {
            menu.addItem(item(local("停止账号操作","Cancel profile management"), #selector(cancelProfiles)))
            menu.addItem(.separator())
        } else if gameStage != nil {
            menu.addItem(item(launchingApex ? local("停止打开 Apex","Stop opening Apex") : local("停止退出游戏操作","Cancel game navigation"), #selector(cancelGameQuit)))
            menu.addItem(.separator())
        } else if accountRunning || floorp != nil {
            menu.addItem(item(local("停止获取登录码", "Stop sign-in request"), #selector(cancelSignIn)))
            menu.addItem(.separator())
        }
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
        if !recentCaptures.isEmpty {
            let history = NSMenu(title: local("最近截屏", "Recent Captures"))
            history.autoenablesItems = false
            for entry in recentCaptures {
                let time = entry.at.formatted(date: .omitted, time: .standard)
                let title = time + "  " + message(for: entry.result)
                let row = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                row.toolTip = title
                history.addItem(row)
            }
            let item = NSMenuItem(title: history.title, action: nil, keyEquivalent: "")
            item.submenu = history
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(item(local("退出控制器", "Quit Controller"), #selector(quit)))
    }
}
