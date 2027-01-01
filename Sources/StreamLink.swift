import AppKit

struct StreamInfo: Equatable {
    enum OwnerStop: String { case loading, ready, blocked }
    var phase: String
    var frame = CGRect.zero
    var keys: [String: String] = [:]
    var native = false
    var console = false
    var ownerStop: OwnerStop = .blocked
    // The renderer may still have a verified, usable console player while
    // the interactive overlay is paused. This never grants manual input.
    var accountReady = false
    enum ActiveGame: String { case none, apex, other }
    var activeGame: ActiveGame = .none
    // Local, monotonic and scoped to an observed title change in this stream.
    var apexStartedAt: TimeInterval?
    mutating func trackApexStart(from previous: StreamInfo, now: TimeInterval) {
        apexStartedAt = nil
        guard console, activeGame == .apex, previous.console else { return }
        if previous.activeGame == .apex { apexStartedAt = previous.apexStartedAt }
        else if previous.canNavigate && previous.activeGame == .none { apexStartedAt = now }
    }
    var ready: Bool { phase == "ready" }
    var toolsAvailable: Bool { ready || phase == "unmapped" }
    var ownerCanCapture: Bool {
        ownerStop == .ready && (toolsAvailable || phase == "paused")
    }
    var canNavigate: Bool {
        console && accountReady && !keys.isEmpty && (ready || phase == "paused")
    }
}

enum InputFilter {
    static let buttons: Set<String> = [
        "A", "B", "X", "Y", "LeftShoulder", "RightShoulder", "LeftTrigger", "RightTrigger",
        "LeftThumb", "RightThumb", "DPadUp", "DPadDown", "DPadLeft", "DPadRight", "View", "Menu", "Nexus"
    ]
    static let axes: Set<String> = Set(["Left", "Right"].flatMap { side in
        ["X", "Y"].flatMap { axis in ["Plus", "Minus"].map { side + "Thumb" + axis + "Axis" + $0 } }
    })
    static let all = buttons.union(axes)
    static func sanitize(_ source: Any?) -> [String: Double]? {
        guard let values = source as? JSONObject, values.count <= all.count else { return nil }
        var validated: [String: Double] = [:]
        for (name, number) in values {
            guard all.contains(name), let raw = number as? NSNumber,
                  CFGetTypeID(raw) != CFBooleanGetTypeID(),
                  let amount = number as? Double, amount.isFinite,
                  amount > 0, amount <= 1, !buttons.contains(name) || amount == 1 else { return nil }
            if name.hasSuffix("Plus"), values[String(name.dropLast(4)) + "Minus"] != nil { return nil }
            validated[name] = amount
        }
        return validated
    }

    static func trustedStream(_ value: String) -> Bool { route(value) == "stream" }
    static func route(_ value: String) -> String? {
        // Never retain query strings, server addresses or account details.
        guard value.hasPrefix("app://./"), let url = URLComponents(string: value),
              url.scheme == "app", url.host == ".", url.user == nil, url.password == nil, url.port == nil,
              url.percentEncodedPath.range(of: #"^/(en|zh|zht|pt|jp)/(stream|home|xcloud)/?$"#,
                                           options: .regularExpression) != nil else { return nil }
        return url.percentEncodedPath.split(separator: "/").last.map(String.init)
    }
}

/// Owns only the specific child it launched. No attachment to an existing
/// process by name, no debugging socket and no other application's windows.
final class StreamLink {
    let pipe: PrivatePipe
    var onChange: ((StreamInfo) -> Void)?
    var onExit: (() -> Void)?
    private let bridge: String
    private var targetID: String?
    private var quitIntent: QuitIntent?
    // Re-attaching to a still-loading renderer rotates the transport epoch,
    // not the managed window or console selected by this stop request.
    private var stopPage: QuitIntent.Page?
    private(set) var stopGeneration = 0
    private var stopAuthorized: (() -> Bool)?
    enum StopResult { case disconnected, quitFromList, unconfirmed }
    private var stopReply: ((StopResult) -> Void)?
    private var signInStart: SignInStart?
    var startIssue: SignInStart.Issue? { signInStart?.issue }
    var startingConsole: Bool { signInStart != nil }
    func requestSignInStart(script: String, authorized: @escaping () -> Bool) {
        guard signInStart == nil, !closed, quitIntent == nil, session == nil, object == nil,
              !info.toolsAvailable, !script.isEmpty else { return }
        signInStart = SignInStart(script:script, deadline:now + 42, authorized:authorized)
        nextProbe = 0
    }
    func cancelSignInStart() { signInStart = nil }
    var onIssue: ((String) -> Void)?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var sessionGeneration: Int { epoch }
    private var session: String?
    private var object: String?
    private var inFlight = false
    private var timer: Timer?
    private var epoch = 0
    private var frameSerial = 0
    private var closed = false
    private var failures = 0
    private var misses = 0
    private var lastActivity = ProcessInfo.processInfo.systemUptime
    private var attachedAt: TimeInterval = 0
    private var nextProbe: TimeInterval = 0
    private var pressure: [String: Double] = [:]
    private(set) var info = StreamInfo(phase: "starting")
    private static let scope = "xsc-stream-controller"

    init(installation: Installation, script: String) throws {
        pipe = try PrivatePipe(installation: installation)
        bridge = script
        pipe.onExit = { [weak self] in
            guard let self else { return }
            self.timer?.invalidate()
            self.closed = true
            // A successful terminate() only submits a request. Acknowledge
            // the bot after the watched child actually exits.
            if let intent = self.quitIntent, intent.requested {
                self.completeStop(intent.fromList ? .quitFromList : .disconnected)
            } else { self.completeStop(.unconfirmed) }
            self.onExit?()
        }
    }

    func start() {
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
    }

    var foreground: Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return false }
        return app.processIdentifier == pipe.pid && pipe.installation.matches(app)
    }

    private func publish(_ incoming: StreamInfo) {
        var value = incoming
        value.trackApexStart(from: info, now: now)
        if info == value { return }
        if info.ready && !value.ready { release() }
        info = value
        onChange?(value)
    }

    private func tick() {
        guard !closed else { return }
        if !foreground && info.toolsAvailable { pause() }
        if let quitIntent, now >= quitIntent.until || (!quitIntent.requested && stopAuthorized?() == false) {
            stopFailed()
            return
        }
        guard !inFlight else {
            if now - lastActivity > 0.75 && (info.toolsAvailable || info.canNavigate) { pause(stale: true) }
            return
        }
        if object == nil {
            let now = ProcessInfo.processInfo.systemUptime
            guard now >= nextProbe else { return }
            nextProbe = now + (session == nil ? 0.42 : 0.24)
        }
        inFlight = true
        let pass = epoch
        if let object, let session {
            call("status", session: session, object: object) { [weak self] result in
                guard let self, self.epoch == pass, !self.closed else { return }
                self.inFlight = false
                guard case .success(let response) = result,
                      let status = (response["result"] as? JSONObject)?["value"] as? JSONObject,
                      let box = self.box(status), let keys = status["keys"] as? [String: String] else {
                    self.detach()
                    self.publish(StreamInfo(phase: "connecting"))
                    return
                }
                self.lastActivity = ProcessInfo.processInfo.systemUptime
                let ready = (status["ready"] as? Bool == true) && self.foreground
                let canUseTools = status["usable"] as? Bool == true && self.foreground
                let state = ready && !keys.isEmpty ? "ready" : canUseTools ? "unmapped" :
                    status["locked"] as? Bool == true ? "locked" : "paused"
                let ownerStop = StreamInfo.OwnerStop(rawValue: status["ownerStop"] as? String ?? "") ?? .blocked
                self.publish(StreamInfo(phase: state, frame: box, keys: keys.filter { InputFilter.all.contains($0.key) },
                                        native: status["native"] as? Bool ?? false, console: status["console"] as? Bool ?? false,
                                        ownerStop: ownerStop, accountReady: status["accountReady"] as? Bool == true,
                                        activeGame: StreamInfo.ActiveGame(rawValue: status["activeGame"] as? String ?? "") ?? .none))
            }
        } else if let session {
            probe(session: session, pass: pass)
        } else {
            discover(pass)
        }
    }

    private func discover(_ pass: Int) {
        guard pipe.application != nil else { inFlight = false; return }
        pipe.request(.targets, ["filter": [["type": "page"], ["exclude": true]]]) { [weak self] result in
            guard let self, self.epoch == pass, !self.closed else { return }
            guard case .success(let data) = result, let targets = data["targetInfos"] as? [JSONObject] else {
                self.inFlight = false
                self.failures += 1
                if self.failures > 3 { self.publish(StreamInfo(phase: "error")) }
                return
            }
            self.failures = 0
            if self.quitIntent != nil {
                self.inFlight = false
                self.watchExit(targets)
                return
            }
            let page = QuitIntent.localPage(targets)
            if self.stopPage != page {
                if self.info.phase != "starting" || self.stopPage != nil { self.stopGeneration += 1 }
                self.stopPage = page
            }
            let pages = targets.filter {
                $0["type"] as? String == "page" && InputFilter.trustedStream($0["url"] as? String ?? "")
            }
            if let intent = self.signInStart, intent.current(self.now), pages.isEmpty {
                let local = targets.filter {
                    $0["type"] as? String == "page" && ($0["url"] as? String)?.hasPrefix("app://./") == true
                }
                if local.count > 1 { self.signInStart?.issue = .ambiguous }
                if local.count == 1, let page = local.first, let target = page["targetId"] as? String {
                    switch InputFilter.route(page["url"] as? String ?? "") {
                    case "xcloud": self.signInStart?.issue = .cloud
                    case "home":
                        self.trySignInStart(target, intent:intent, pass:pass)
                        return
                    default: break
                    }
                }
            } else if pages.count > 1 { self.signInStart?.issue = .ambiguous }
            guard pages.count == 1, let target = pages[0]["targetId"] as? String else {
                self.misses = 0
                self.inFlight = false
                self.publish(StreamInfo(phase: "waiting"))
                return
            }
            self.signInStart = nil
            self.targetID = target
            self.publish(StreamInfo(phase: self.misses > 240 ? "unsupported" : "connecting"))
            self.pipe.request(.attach, ["targetId": target, "flatten": true]) { [weak self] response in
                guard let self, self.epoch == pass, !self.closed else { return }
                self.inFlight = false
                if case .success(let result) = response { self.session = result["sessionId"] as? String }
            }
        }
    }

    private func trySignInStart(_ target: String, intent: SignInStart, pass: Int) {
        pipe.request(.attach, ["targetId":target,"flatten":true]) { [weak self] response in
            guard let self else { return }
            guard case .success(let data) = response, let token = data["sessionId"] as? String else {
                self.inFlight = false
                return
            }
            guard self.epoch == pass, !self.closed, self.signInStart?.id == intent.id,
                  intent.current(self.now) else {
                self.pipe.request(.detach,["sessionId":token])
                self.inFlight = false
                return
            }
            // Consume before dispatch. Missing or ambiguous replies must never
            // retrigger an already-started connection.
            self.signInStart?.sent = true
            let flag = intent.allowConfigured(self.now) ? "true" : "false"
            self.pipe.request(.open, ["expression":intent.script + "(" + flag + ")", "silent":true,
                "returnByValue":true, "includeCommandLineAPI":false], session:token) { [weak self] result in
                guard let self else { return }
                self.pipe.request(.detach,["sessionId":token])
                guard self.epoch == pass else { return }
                self.inFlight = false
                guard self.signInStart?.id == intent.id else { return }
                var answer: String?
                if case .success(let packet) = result, packet["exceptionDetails"] == nil {
                    answer = (packet["result"] as? JSONObject)?["value"] as? String
                }
                self.signInStart?.received(answer, now:self.now)
            }
        }
    }

    private func probe(session: String, pass: Int) {
        pipe.request(.open, ["expression": bridge, "objectGroup": Self.scope, "silent": true,
                             "returnByValue": false, "includeCommandLineAPI": false], session: session) { [weak self] result in
            guard let self, self.epoch == pass, !self.closed else { return }
            self.inFlight = false
            guard case .success(let packet) = result, packet["exceptionDetails"] == nil,
                  let value = packet["result"] as? JSONObject, let object = value["objectId"] as? String else {
                self.misses += 1
                // A page may have navigated within Next.js without replacing
                // its DevTools target. Re-validate its route before retrying.
                if self.misses % 4 == 0 { self.detach() }
                if self.misses > 240 { self.publish(StreamInfo(phase: "unsupported")) }
                return
            }
            self.object = object
            self.misses = 0
            self.attachedAt = self.now
            self.lastActivity = self.attachedAt
        }
    }

    private func box(_ status: JSONObject) -> CGRect? {
        guard let x = status["x"] as? Double, let y = status["y"] as? Double,
              let width = status["width"] as? Double, let height = status["height"] as? Double,
              [x, y, width, height].allSatisfy({ $0.isFinite }),
              (160...32768).contains(width), (140...32768).contains(height), let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: x, y: primary.frame.maxY - y - height, width: width, height: height)
    }

    private func call(_ name: String, session: String, object: String, data: [String: Double]? = nil, frameID: Int? = nil, step: Int? = nil, row: Int = 0,
                      reply: @escaping PrivatePipe.Reply = { _ in }) {
        let handler: String
        switch name {
        case "status":
            handler = pressure.isEmpty || !foreground
                ? "function(){return this.status(false)}" : "function(){return this.status(true)}"
        case "apply": handler = "function(data){return this.apply(data)}"
        case "release": handler = "function(){this.release()}"
        case "capture": handler = "function(id){return this.capture(id)}"
        case "ownerCapture": handler = "function(id){return this.capture(id,true)}"
        case "nextFramePart": handler = "function(id){return this.nextFramePart(id)}"
        case "forgetFrame": handler = "function(id){this.forgetFrame(id)}"
        case "beginApex": handler = "function(id){return this.beginApex(id)}"
        case "apexStep": handler = "function(id,key,y){return this.apexStep(id,key,y)}"
        case "beginGameQuit": handler = "function(id){return this.beginGameQuit(id)}"
        case "gameStep": handler = "function(id,key,y){return this.gameStep(id,key,y)}"
        case "beginProfiles": handler = "function(id,mode){return this.beginProfiles(id,mode)}"
        case "armProfiles": handler = "function(id,count){return this.armProfiles(id,count)}"
        case "profileStep": handler = "function(id,key,y){return this.profileStep(id,key,y)}"
        case "beginAccount": handler = "function(id){return this.beginAccount(id)}"
        case "accountValid": handler = "function(id){return this.accountValid(id)}"
        case "accountFrame": handler = "function(id){return this.accountFrame(id)}"
        case "accountStep": handler = "function(id,key,y){return this.accountStep(id,key,y)}"
        case "endAccount": handler = "function(id){this.endAccount(id)}"
        case "disconnect": handler = "function(){return this.disconnect()}"
        case "ownerDisconnect": handler = "function(){return this.disconnect(true)}"
        case "dispose": handler = "function(){this.dispose()}"
        default: return
        }
        var params: JSONObject = ["objectId": object, "functionDeclaration": handler,
                                  "returnByValue": true, "silent": true]
        if ["capture", "ownerCapture", "beginAccount", "accountStep", "beginGameQuit", "gameStep", "beginApex", "apexStep", "beginProfiles", "armProfiles", "profileStep", "accountValid"].contains(name) { params["awaitPromise"] = true }
        if let frameID { params["arguments"] = [["value": frameID]] }
        if let frameID, let step { params["arguments"] = [["value": frameID], ["value": step], ["value": row]] }
        if let data { params["arguments"] = [["value": data]] }
        pipe.request(.call, params, session: session, reply: reply)
    }

    @MainActor private func value(_ name: String, _ token: String, _ ref: String, _ frameID: Int, step: Int? = nil, row: Int = 0) async -> Any? {
        await withCheckedContinuation { continuation in
            call(name, session: token, object: ref, frameID: frameID, step: step, row: row) { response in
                guard case .success(let packet) = response, packet["exceptionDetails"] == nil else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: (packet["result"] as? JSONObject)?["value"])
            }
        }
    }

    @MainActor func copyFrame(generation: Int, fromOwner: Bool = false, available: () -> Bool) async -> Data? {
        func current() -> Bool {
            guard !closed, epoch == generation, !Task.isCancelled, available() else { return false }
            if fromOwner { return info.ownerCanCapture && now - lastActivity < 0.75 && quitIntent == nil }
            return info.toolsAvailable && foreground
        }
        guard let session, let object, current() else { return nil }
        frameSerial += 1
        let id = frameSerial
        defer {
            if !closed && epoch == generation { call("forgetFrame", session: session, object: object, frameID: id) }
        }
        // The page draws the clicked frame synchronously, before encoding
        // or any input-source work. Independent IDs isolate overlapping shots.
        let until = now + 7.5
        guard let length = await value(fromOwner ? "ownerCapture" : "capture", session, object, id) as? Int,
              var frame = FrameBuffer(length: length) else { return nil }
        while !frame.complete {
            guard current(), now < until,
                  let chunk = await value("nextFramePart", session, object, id) as? String,
                  frame.append(chunk) else { return nil }
        }
        return current() ? frame.image : nil
    }

    @MainActor private func accountCall(_ name: String, id: Int, generation: Int, step: Int? = nil, row: Int = 0) async -> Any? {
        func safe() -> Bool {
            !closed && !Task.isCancelled && epoch == generation && info.canNavigate &&
                pressure.isEmpty && now - lastActivity < 0.7
        }
        guard safe(), let session, let object else { return nil }
        let result = await value(name, session, object, id, step: step, row: row)
        return safe() ? result : nil
    }

    @MainActor func beginAccount(_ id: Int, _ generation: Int) async -> AccountStart {
        let answer = await accountCall("beginAccount", id: id, generation: generation)
        if answer as? String == "wait" { return .waiting }
        return answer as? Bool == true ? .ready : .rejected
    }

    @MainActor func accountValid(_ id: Int, _ generation: Int) async -> Bool {
        await accountCall("accountValid", id: id, generation: generation) as? Bool == true
    }

    @MainActor func accountFrame(_ id: Int, _ generation: Int) async -> Data? {
        guard let data = await accountCall("accountFrame", id: id, generation: generation) as? String,
              data.utf8.count <= 1_700_000 else { return nil }
        return Data(base64Encoded: data)
    }

    @MainActor func accountStep(_ step: GuideStep, _ id: Int, _ generation: Int, row: Int = 0) async -> StepResult {
        guard step == .select ? (85...680).contains(row) : row == 0 else { return .stopped }
        // The upstream player removes and re-registers its pad on startup.
        // Keep observing the same live session through this short window.
        // Never repeat Guide once it has been submitted (it toggles closed).
        if step == .guide && now - attachedAt < 1.25 {
            guard await accountValid(id, generation) else { return .stopped }
            return .refresh
        }
        let reply = await accountCall("accountStep", id: id, generation: generation, step: step.rawValue, row: row)
        if reply as? String == "refresh" { return .refresh }
        return reply as? Bool == true ? .sent : .stopped
    }

    // The player can expose the toolbar before its video and session state
    // have settled. Only an explicit read-only "wait" permits another probe.
    // Never launch a player, cross generations or replay a submitted action.
    @MainActor private func beginGameNavigation(_ name: String, _ id: Int, _ generation: Int) async -> Bool {
        let deadline = now + 6
        while now < deadline {
            let answer = await accountCall(name, id: id, generation: generation)
            guard now < deadline else { return false }
            if answer as? String == "wait" {
                do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return false }
                continue
            }
            guard answer as? Bool == true else { return false }
            // This also covers a first action of Down or Back on an open Guide.
            let remaining = 1.25 - (now - attachedAt)
            if remaining <= 0 { return true }
            do { try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) } catch { return false }
            return await accountValid(id, generation)
        }
        return false
    }

    @MainActor func beginApex(_ id: Int, _ generation: Int) async -> Bool {
        await beginGameNavigation("beginApex", id, generation)
    }

    @MainActor func apexStep(_ step: ApexStep, _ id: Int, _ generation: Int, row: Int) async -> StepResult {
        guard (0...660).contains(row) else { return .stopped }
        if step == .guide && now - attachedAt < 1.25 { return .refresh }
        let reply = await accountCall("apexStep",id:id,generation:generation,step:step.rawValue,row:row)
        if reply as? String == "refresh" { return .refresh }
        return reply as? Bool == true ? .sent : .stopped
    }

    @MainActor func beginGameQuit(_ id: Int, _ generation: Int) async -> Bool {
        await beginGameNavigation("beginGameQuit", id, generation)
    }

    @MainActor func gameStep(_ step: GameStep, _ id: Int, _ generation: Int, row: Int) async -> StepResult {
        guard (step == .guide || step == .recoverGuide) ? row == 0 : (85...660).contains(row) else { return .stopped }
        if step == .guide && now - attachedAt < 1.25 { return .refresh }
        let answer = await accountCall("gameStep", id: id, generation: generation, step: step.rawValue, row: row)
        if answer as? String == "refresh" { return .refresh }
        return answer as? Bool == true ? .sent : .stopped
    }

    @MainActor func beginProfiles(_ id: Int, _ generation: Int, write: Bool) async -> String? {
        await accountCall("beginProfiles", id:id, generation:generation, step:write ? 2 : 1) as? String
    }

    @MainActor func armProfiles(_ id: Int, _ generation: Int, count: Int) async -> Bool {
        guard (1...40).contains(count) else { return false }
        return await accountCall("armProfiles", id:id, generation:generation, step:count) as? Bool == true
    }

    @MainActor func profileStep(_ step: ProfileStep, _ id: Int, _ generation: Int, row: Int) async -> StepResult {
        guard (0...660).contains(row) else { return .stopped }
        if step == .guide && now - attachedAt < 1.25 { return .refresh }
        let answer = await accountCall("profileStep", id:id, generation:generation, step:step.rawValue, row:row)
        if answer as? String == "refresh" { return .refresh }
        return answer as? Bool == true ? .sent : .stopped
    }

    func endAccount(_ id: Int, _ generation: Int) {
        if !closed, epoch == generation, let session, let object {
            call("endAccount", session: session, object: object, frameID: id)
        }
    }

    /// Keep the owner's request bound to the same managed stream across
    /// initial probes. Never retry the actual disconnect or wait out a dialog.
    @MainActor func stopForOwner(generation: Int, timeout: TimeInterval = 27,
                                 authorized: @escaping () -> Bool, reply: @escaping (StopResult) -> Void) async {
        let until = now + timeout
        while !closed && !Task.isCancelled && now < until && stopGeneration == generation && authorized() {
            switch info.phase {
            case "starting", "connecting": break
            case "paused" where info.ownerStop == .loading: break
            case "waiting", "ready", "unmapped", "paused":
                beginStop(authorized: authorized, ownerReply: reply)
                return
            default: reply(.unconfirmed); return
            }
            do { try await Task.sleep(nanoseconds: 100_000_000) }
            catch { break }
        }
        reply(.unconfirmed)
    }

    /// Both entry points use the same normal disconnect callback, stable
    /// route check and verified child termination. An owner request may also
    /// close a managed app already sitting on its home or cloud list.
    func disconnectAndQuit() {
        beginStop(authorized: { true }, ownerReply: nil)
    }

    private func beginStop(authorized: @escaping () -> Bool, ownerReply: ((StopResult) -> Void)?) {
        let remote = ownerReply != nil
        guard !closed, quitIntent == nil, info.phase != "stopping", pipe.application != nil, authorized() else {
            ownerReply?(.unconfirmed); return
        }
        let fromList = remote && info.phase == "waiting" && session == nil && object == nil &&
            (stopPage?.route == "home" || stopPage?.route == "xcloud")
        if remote && !fromList && (stopPage?.route != "stream" || info.ownerStop != .ready) {
            ownerReply?(.unconfirmed); return
        }
        guard fromList || (session != nil && object != nil && targetID != nil &&
            ((foreground && info.toolsAvailable) || (remote && (info.toolsAvailable || info.phase == "paused")))) else {
            ownerReply?(.unconfirmed); return
        }
        cancelSignInStart()
        stopReply = ownerReply
        stopAuthorized = remote ? authorized : nil
        release()
        epoch += 1
        let pass = epoch
        inFlight = true
        publish(StreamInfo(phase: "stopping"))
        guard remote else { disconnectPlayer(pass, remote:false); return }
        // A private command must not act on a stale page or an unmanaged
        // window. Re-check the live target before any irreversible action.
        pipe.request(.targets, ["filter": [["type": "page"], ["exclude": true]]]) { [weak self] response in
            guard let self, self.epoch == pass, !self.closed else { return }
            guard authorized(), case .success(let data) = response, let pages = data["targetInfos"] as? [JSONObject],
                  let page = QuitIntent.localPage(pages), page == self.stopPage else { self.stopFailed(); return }
            if fromList {
                guard page.route == "home" || page.route == "xcloud" else { self.stopFailed(); return }
                self.inFlight = false
                self.quitIntent = QuitIntent(target:page.id, now:self.now, fromList:true)
                self.watchExit(pages)
                self.nextProbe = 0
                return
            }
            guard page.route == "stream", self.targetID == page.id else { self.stopFailed(); return }
            self.disconnectPlayer(pass, remote:true)
        }
    }

    private func disconnectPlayer(_ pass: Int, remote: Bool) {
        guard let session, let object, let targetID else { stopFailed(); return }
        call(remote ? "ownerDisconnect" : "disconnect", session: session, object: object) { [weak self] response in
            guard let self, self.epoch == pass, !self.closed else { return }
            self.detach()
            guard case .success(let packet) = response,
                  packet["exceptionDetails"] == nil,
                  (packet["result"] as? JSONObject)?["value"] as? Bool == true else {
                self.stopFailed()
                return
            }
            self.quitIntent = QuitIntent(target: targetID, now: self.now, original: self.stopPage)
            self.nextProbe = 0
        }
    }

    private func completeStop(_ result: StopResult) {
        let reply = stopReply
        stopReply = nil
        stopAuthorized = nil
        reply?(result)
    }

    private func stopFailed() {
        // Abandon any preflight or watch reply outstanding for this command.
        // A fresh discovery is required before this window can be used again.
        detach()
        quitIntent = nil
        completeStop(.unconfirmed)
        publish(StreamInfo(phase: "waiting"))
        onIssue?("disconnect")
    }

    private func watchExit(_ targets: [JSONObject]) {
        switch quitIntent?.check(targets, at: now) {
        case .terminate:
            guard stopAuthorized?() != false, let app = pipe.application, app.processIdentifier == pipe.pid,
                  app.terminate() else {
                stopFailed()
                return
            }
        case .cancel: stopFailed()
        default: break
        }
    }

    func send(_ data: [String: Double]) {
        guard !closed, let session, let object else { return }
        guard !data.isEmpty else { release(); return }
        guard foreground && info.ready && ProcessInfo.processInfo.systemUptime - lastActivity < 0.7 else {
            release(); return
        }
        guard data != pressure else { return }
        pressure = data
        let pass = epoch
        call("apply", session: session, object: object, data: data) { [weak self] result in
            guard let self, self.epoch == pass else { return }
            if case .success(let packet) = result, packet["exceptionDetails"] == nil,
               (packet["result"] as? JSONObject)?["value"] as? Bool == true { return }
            self.pause()
        }
    }

    func release() {
        guard !pressure.isEmpty else { return }
        pressure = [:]
        if let session, let object { call("release", session: session, object: object) }
    }

    func pause(stale: Bool = false) {
        release()
        var next = info
        if next.toolsAvailable { next.phase = "paused" }
        if stale { next.accountReady = false; next.ownerStop = .blocked }
        publish(next)
    }

    private func detach() {
        cancelSignInStart()
        if object != nil { stopGeneration += 1 }
        epoch += 1
        release()
        if let session {
            if let object { call("dispose", session: session, object: object) }
            pipe.request(.release, ["objectGroup": Self.scope], session: session)
            pipe.request(.detach, ["sessionId": session])
        }
        object = nil
        session = nil
        targetID = nil
        inFlight = false
    }

    func close() {
        guard !closed else { return }
        closed = true
        completeStop(.unconfirmed)
        timer?.invalidate()
        detach()
        pipe.shutdown(flush: true)
    }

    deinit { timer?.invalidate() }
}
