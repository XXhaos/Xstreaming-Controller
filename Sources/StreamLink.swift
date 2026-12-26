import AppKit

struct StreamInfo: Equatable {
    var phase: String
    var frame = CGRect.zero
    var keys: [String: String] = [:]
    var native = false
    var ready: Bool { phase == "ready" }
    var toolsAvailable: Bool { ready || phase == "unmapped" }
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
    private let homeBridge: String
    private var targetID: String?
    private var launchIntent: LaunchIntent?
    private var quitIntent: QuitIntent?
    private var choosing = false
    var onIssue: ((String) -> Void)?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    var sessionGeneration: Int { epoch }
    private var session: String?
    private var object: String?
    private var inFlight = false
    private var timer: Timer?
    private var epoch = 0
    private var closed = false
    private var failures = 0
    private var misses = 0
    private var lastActivity = ProcessInfo.processInfo.systemUptime
    private var nextProbe: TimeInterval = 0
    private var pressure: [String: Double] = [:]
    private(set) var info = StreamInfo(phase: "starting")
    private static let scope = "xsc-stream-controller"

    init(installation: Installation, script: String, home: String) throws {
        pipe = try PrivatePipe(installation: installation)
        bridge = script
        homeBridge = home
        pipe.onExit = { [weak self] in
            self?.timer?.invalidate()
            self?.closed = true
            self?.onExit?()
        }
    }

    func requestConsole() {
        guard !closed, object == nil, session == nil, launchIntent == nil, quitIntent == nil else { return }
        choosing = false
        launchIntent = LaunchIntent(now: now, fromLibrary: info.phase == "waiting")
        publish(StreamInfo(phase: "searching"))
        nextProbe = 0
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

    private func publish(_ value: StreamInfo) {
        if info == value { return }
        if info.ready && !value.ready { release() }
        info = value
        onChange?(value)
    }

    private func tick() {
        guard !closed else { return }
        if !foreground && info.toolsAvailable { pause() }
        if launchIntent?.valid(at: now, foreground: foreground) == false { launchIntent = nil }
        if let quitIntent, now >= quitIntent.until { stopFailed() }
        guard !inFlight else {
            if ProcessInfo.processInfo.systemUptime - lastActivity > 0.75 && info.toolsAvailable { pause() }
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
                self.publish(StreamInfo(phase: state, frame: box, keys: keys.filter { InputFilter.all.contains($0.key) },
                                        native: status["native"] as? Bool ?? false))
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
            let pages = targets.filter {
                $0["type"] as? String == "page" && InputFilter.trustedStream($0["url"] as? String ?? "")
            }
            guard pages.count == 1, let target = pages[0]["targetId"] as? String else {
                self.misses = 0
                if self.launchIntent != nil {
                    let local = targets.filter {
                        $0["type"] as? String == "page" && ($0["url"] as? String)?.hasPrefix("app://./") == true
                    }
                    let route = InputFilter.route(local.first?["url"] as? String ?? "")
                    let fromLibrary = self.launchIntent?.fromLibrary == true
                    if local.count == 1, self.foreground, let id = local.first?["targetId"] as? String,
                       route == "home" || (fromLibrary && route == "xcloud") {
                        self.tryHome(id, pass: pass)
                        return
                    }
                    if !pages.isEmpty || local.count > 1 || (route == "xcloud" && !fromLibrary) { self.launchIntent = nil }
                }
                self.inFlight = false
                self.publish(StreamInfo(phase: self.launchIntent != nil ? "searching" : self.choosing ? "choosing" : "waiting"))
                return
            }
            self.launchIntent = nil
            self.choosing = false
            self.targetID = target
            self.publish(StreamInfo(phase: self.misses > 240 ? "unsupported" : "connecting"))
            self.pipe.request(.attach, ["targetId": target, "flatten": true]) { [weak self] response in
                guard let self, self.epoch == pass, !self.closed else { return }
                self.inFlight = false
                if case .success(let result) = response { self.session = result["sessionId"] as? String }
            }
        }
    }

    private func tryHome(_ target: String, pass: Int) {
        pipe.request(.attach, ["targetId": target, "flatten": true]) { [weak self] response in
            guard let self else { return }
            guard case .success(let result) = response, let token = result["sessionId"] as? String else {
                self.inFlight = false
                return
            }
            guard self.epoch == pass, !self.closed, self.foreground, let intent = self.launchIntent else {
                self.pipe.request(.detach, ["sessionId": token])
                self.inFlight = false
                return
            }
            let allow = intent.allowConfigured(at: self.now) ? "true" : "false"
            let move = intent.fromLibrary ? "true" : "false"
            // Consume before dispatch. A missing reply can never duplicate a start.
            self.launchIntent = nil
            self.pipe.request(.open, ["expression": self.homeBridge + "(" + allow + "," + move + ")", "silent": true,
                                      "returnByValue": true, "includeCommandLineAPI": false], session: token) { [weak self] packet in
                guard let self else { return }
                self.pipe.request(.detach, ["sessionId": token])
                guard self.epoch == pass, !self.closed else { return }
                self.inFlight = false
                var pending = intent
                guard case .success(let body) = packet, body["exceptionDetails"] == nil,
                      let state = (body["result"] as? JSONObject)?["value"] as? String else { return }
                if pending.retry(state, at: self.now), pending.valid(at: self.now, foreground: self.foreground) {
                    self.launchIntent = pending
                } else if state == "choose" {
                    self.choosing = true
                    self.publish(StreamInfo(phase: "choosing"))
                } else if state == "started" {
                    self.publish(StreamInfo(phase: "connecting"))
                }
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
            self.lastActivity = ProcessInfo.processInfo.systemUptime
        }
    }

    private func box(_ status: JSONObject) -> CGRect? {
        guard let x = status["x"] as? Double, let y = status["y"] as? Double,
              let width = status["width"] as? Double, let height = status["height"] as? Double,
              [x, y, width, height].allSatisfy({ $0.isFinite }),
              (160...32768).contains(width), (140...32768).contains(height), let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: x, y: primary.frame.maxY - y - height, width: width, height: height)
    }

    private func call(_ name: String, session: String, object: String, data: [String: Double]? = nil,
                      reply: @escaping PrivatePipe.Reply = { _ in }) {
        let handler: String
        switch name {
        case "status":
            handler = pressure.isEmpty || !foreground
                ? "function(){return this.status(false)}" : "function(){return this.status(true)}"
        case "apply": handler = "function(data){return this.apply(data)}"
        case "release": handler = "function(){this.release()}"
        case "capture": handler = "function(){return this.capture()}"
        case "nextFramePart": handler = "function(){return this.nextFramePart()}"
        case "forgetFrame": handler = "function(){this.forgetFrame()}"
        case "disconnect": handler = "function(){return this.disconnect()}"
        case "dispose": handler = "function(){this.dispose()}"
        default: return
        }
        var params: JSONObject = ["objectId": object, "functionDeclaration": handler,
                                  "returnByValue": true, "silent": true]
        if let data { params["arguments"] = [["value": data]] }
        pipe.request(.call, params, session: session, reply: reply)
    }

    @MainActor private func value(_ name: String, _ token: String, _ ref: String) async -> Any? {
        await withCheckedContinuation { continuation in
            call(name, session: token, object: ref) { response in
                guard case .success(let packet) = response, packet["exceptionDetails"] == nil else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: (packet["result"] as? JSONObject)?["value"])
            }
        }
    }

    @MainActor func copyFrame(generation: Int, verified: () -> Bool) async -> Data? {
        guard let session, let object, !closed, epoch == generation, info.toolsAvailable, foreground,
              !Task.isCancelled, verified() else { return nil }
        defer {
            if !closed && epoch == generation { call("forgetFrame", session: session, object: object) }
        }
        guard let length = await value("capture", session, object) as? Int,
              var frame = FrameBuffer(length: length) else { return nil }
        let until = now + 7.5
        while !frame.complete {
            guard !closed, epoch == generation, now < until, info.toolsAvailable, foreground,
                  !Task.isCancelled, verified(),
                  let chunk = await value("nextFramePart", session, object) as? String,
                  frame.append(chunk) else { return nil }
        }
        return epoch == generation && foreground && verified() ? frame.image : nil
    }

    func disconnectAndQuit() {
        guard !closed, let session, let object, let targetID, quitIntent == nil,
              foreground, info.toolsAvailable else { return }
        release()
        launchIntent = nil
        epoch += 1
        let pass = epoch
        inFlight = true
        publish(StreamInfo(phase: "stopping"))
        call("disconnect", session: session, object: object) { [weak self] response in
            guard let self, self.epoch == pass, !self.closed else { return }
            self.detach()
            guard case .success(let packet) = response,
                  (packet["result"] as? JSONObject)?["value"] as? Bool == true else {
                self.stopFailed()
                return
            }
            self.quitIntent = QuitIntent(target: targetID, now: self.now)
            self.nextProbe = 0
        }
    }

    private func stopFailed() {
        quitIntent = nil
        publish(StreamInfo(phase: "waiting"))
        onIssue?("disconnect")
    }

    private func watchExit(_ targets: [JSONObject]) {
        switch quitIntent?.check(targets, at: now) {
        case .terminate:
            guard let app = pipe.application, app.processIdentifier == pipe.pid, app.terminate() else {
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

    func pause() {
        release()
        if info.toolsAvailable { var next = info; next.phase = "paused"; publish(next) }
    }

    private func detach() {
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
        timer?.invalidate()
        detach()
        pipe.shutdown(flush: true)
    }

    deinit { timer?.invalidate() }
}
