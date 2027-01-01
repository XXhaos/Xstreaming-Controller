// Compile in place of PrivatePipe.swift. This test owns no process, fd, real
// application or network connection. Every transport reply is manufactured.
import AppKit
import Foundation

typealias JSONObject = [String: Any]
enum PipeError: Error { case timedOut }

struct Installation {
    var active = true
    static let id = "test.offline.invalid"
    static func find() -> Installation? { Installation(active:false) }
    var running: [NSRunningApplication] { [] }
    func matches(_ app: NSRunningApplication?) -> Bool { active }
}

final class FakePlayer {
    let processIdentifier: pid_t
    var exits = 0
    init(_ pid: pid_t) { processIdentifier = pid }
    var acceptsExit = true
    func unhide() { fatalError("An owner request must not bring a player to the front") }
    func activate(options: NSApplication.ActivationOptions) { fatalError("Unexpected activation") }
    func terminate() -> Bool { exits += 1; return acceptsExit }
}

final class PrivatePipe {
    enum Method { case targets, attach, open, call, release, detach }
    typealias Reply = (Result<JSONObject, PipeError>) -> Void
    var onExit: (() -> Void)?
    let pid: pid_t
    var installation: Installation
    let application: FakePlayer?
    var route = "home"
    var pageID = "fixture"
    var query = "?serverid=alpha"
    var initialMisses = 0
    var loading = false
    var blocked = false
    var secondPage = false
    var scans = 0, attachments = 0, scripts = 0, exits = 0, captures = 0, forget = 0, chunkReads = 0
    var seenIDs = Set<Int>()
    var ownerCaptures = 0
    var acceptsClose = true
    var controls = true
    var accountCalls = 0
    var accountSteps = 0
    var gameStarts = 0, gameSteps = 0
    var gameReplies: [Any] = []
    var manualPresses = 0
    var loginImage: Data?
    var images = 0
    var startAnswer = "started"
    var starts = 0
    var playback = true
    var bytes = Data()
    var remaining = Data()
    var holdStatus = false
    var deferred: Reply?
    var closed = false

    init(installation: Installation) throws {
        pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
        self.installation = installation
        application = FakePlayer(pid)
    }

    func request(_ command: Method, _ params: JSONObject = [:], session: String? = nil, reply: @escaping Reply = { _ in }) {
        func answer(_ value: Any) { reply(.success(["result": ["value": value]])) }
        switch command {
        case .targets:
            scans += 1
            let suffix = route == "stream" ? query : ""
            var pages = [["type":"page", "targetId":pageID, "url":"app://./en/" + route + "/" + suffix]]
            if secondPage { pages.append(["type":"page","targetId":"other","url":"app://./zh/home/"]) }
            reply(.success(["targetInfos":pages]))
        case .attach:
            attachments += 1
            reply(.success(["sessionId": "local-test"]))
        case .open:
            guard let code = params["expression"] as? String, session == "local-test" else { fatalError("bad fixture request") }
            scripts += 1
            if (code == "fixtureStream" || loginImage != nil), route == "stream" {
                if initialMisses > 0 { initialMisses -= 1; answer(NSNull()); return }
                reply(.success(["result": ["objectId":"player-object"]]))
            } else if code.hasSuffix(")") && (code.hasPrefix("fixtureStart(") || loginImage != nil), route == "home" {
                starts += 1
                answer(startAnswer)
            } else { reply(.failure(.timedOut)) }
        case .call:
            let command = params["functionDeclaration"] as? String ?? ""
            guard session == "local-test" && params["objectId"] as? String == "player-object" else { fatalError("wrong object") }
            if command.contains("this.status") {
                if holdStatus { deferred = reply; return }
                if !playback { answer(NSNull()); return }
                let clear = !loading && !blocked
                let keys = ["A":"virtual","Nexus":"guide","RightShoulder":"rb","DPadDown":"down","DPadUp":"up","Menu":"options","B":"back"]
                answer(["ready":controls && clear, "usable":clear, "keys":controls ? keys : [:],
                        "console":true, "accountReady":controls && clear,
                        "ownerStop":loading ? "loading" : blocked ? "blocked" : "ready",
                        "x":0.0, "y":0.0, "width":1024.0, "height":640.0] as JSONObject)
            } else if command.contains("this.accountFrame"), let loginImage {
                images += 1
                answer(loginImage.base64EncodedString())
            } else if command.contains("this.beginGameQuit") || command.contains("this.beginApex") {
                gameStarts += 1
                answer(gameReplies.isEmpty ? true : gameReplies.removeFirst())
            } else if command.contains("this.gameStep") {
                gameSteps += 1; answer(true)
            } else if command.contains("this.beginAccount") || command.contains("this.accountValid") ||
                         command.contains("this.accountStep") {
                accountCalls += 1
                if command.contains("this.accountStep") { accountSteps += 1 }
                answer(true)
            } else if command.contains("this.apply") {
                manualPresses += 1
                answer(true)
            } else if command.contains("this.capture(id)") || command.contains("this.capture(id,true)") {
                if command.contains("this.capture(id,true)") { ownerCaptures += 1 }
                guard params["awaitPromise"] as? Bool == true,
                      let id = (params["arguments"] as? [JSONObject])?.first?["value"] as? Int,
                      id > 0, seenIDs.insert(id).inserted else { fatalError("missing isolated frame ID") }
                captures += 1
                remaining = bytes.base64EncodedData()
                answer(remaining.count)
            } else if command.contains("this.nextFramePart(id)") {
                chunkReads += 1
                let part = remaining.prefix(FrameBuffer.part)
                let content = String(decoding: part, as: UTF8.self)
                remaining.removeFirst(part.count)
                answer(content)
            } else if command.contains("this.forgetFrame(id)") {
                forget += 1; remaining.removeAll(); answer(true)
            } else if command.contains("this.disconnect()") || command.contains("this.disconnect(true)") {
                guard !loading, !blocked else { fatalError("disconnect sent while obstructed") }
                exits += 1
                if acceptsClose { route = "home" }
                answer(acceptsClose)
            } else { answer(true) }
        case .release, .detach: reply(.success([:]))
        }
    }
    func shutdown(flush: Bool) { closed = flush }
}

#if !ACCOUNT_INTEGRATION
@main @MainActor enum FlowTests {
    static func require(_ ok: Bool, _ name: String) {
        if !ok { print("FAIL flow " + name); exit(1) }
        print("PASS flow " + name)
    }
    static func wait(_ duration: Double, for check: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + duration
        while ProcessInfo.processInfo.systemUptime < deadline {
            if check() { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return check()
    }
    static func instance() throws -> StreamLink {
        try StreamLink(installation: Installation(), script: "fixtureStream")
    }
    static func main() async throws {
        let link = try instance()
        let pipe = link.pipe
        guard pipe.pid > 0, NSScreen.screens.first != nil else {
            print("SKIP simulation requires a GUI login")
            return
        }
        link.start()
        require(await wait(2) { pipe.scans >= 3 } && link.info.phase == "waiting" &&
                pipe.attachments == 0 && pipe.scripts == 0, "launch only observes the console list, with no attach or script")
        pipe.route = "xcloud"
        let initial = pipe.scans
        require(await wait(2) { pipe.scans >= initial + 2 } && link.info.phase == "waiting" &&
                pipe.attachments == 0 && pipe.scripts == 0 && pipe.route == "xcloud", "no library navigation or cloud launch")
        pipe.route = "stream" // Simulate the user choosing a game in the original app.
        require(await wait(3) { link.info.ready } && pipe.attachments == 1 && pipe.scripts == 1, "attach only after manual stream selection")
        pipe.bytes = Data(repeating: 252, count: 3_000_001)
        let epoch = link.sessionGeneration
        let denied = await link.copyFrame(generation: epoch, available: { false })
        require(denied == nil && pipe.captures == 0, "no media request when the stream is unavailable")
        let image = await link.copyFrame(generation: epoch, available: { true })
        require(image == pipe.bytes && pipe.chunkReads > 5 && pipe.remaining.isEmpty && pipe.forget == 1, "large frame transfer and cleanup")
        let stopAt = pipe.chunkReads + 1
        let partial = await link.copyFrame(generation: epoch) { pipe.chunkReads < stopAt }
        require(partial == nil && pipe.remaining.isEmpty && pipe.forget == 2, "mid-transfer session change cancels and discards frame")
        pipe.controls = false
        require(await wait(1) { link.info.toolsAvailable && !link.info.ready }, "toolbar remains available without mapped input")
        pipe.installation.active = false
        require(await wait(1) { link.info.phase == "paused" && link.info.ownerCanCapture }, "unfocused player allows only an owner capture")
        let deniedHidden = await link.copyFrame(generation:epoch, available:{ true })
        require(deniedHidden == nil && pipe.ownerCaptures == 0, "hidden player rejects manual capture")
        let remoteImage = await link.copyFrame(generation:epoch, fromOwner:true, available:{ true })
        require(remoteImage == pipe.bytes && pipe.ownerCaptures == 1 && pipe.starts == 0 &&
                pipe.manualPresses == 0 && pipe.accountCalls == 0, "owner capture uses video without gamepad, launch or account navigation")
        pipe.loading = true
        require(await wait(1) { !link.info.ownerCanCapture }, "owner capture blocked by loading state")
        let blockedShot = await link.copyFrame(generation:epoch, fromOwner:true, available:{ true })
        require(blockedShot == nil && pipe.ownerCaptures == 1, "loading player cannot be captured")
        pipe.loading = false
        pipe.installation.active = true
        require(await wait(1) { link.info.toolsAvailable }, "foreground player resumed after read-only screenshot")
        pipe.holdStatus = true
        require(await wait(1) { pipe.deferred != nil }, "in-flight status fixture")
        link.disconnectAndQuit()
        link.disconnectAndQuit()
        pipe.deferred?(.failure(.timedOut))
        require(pipe.exits == 1 && pipe.application?.exits == 0, "disconnect happens once before quit")
        require(await wait(4) { pipe.application?.exits == 1 } && pipe.attachments == 1 && pipe.scripts == 1, "exit follows stable return to home, no reconnection")
        let stale = await link.copyFrame(generation: epoch, available: { true })
        let staleOwner = await link.copyFrame(generation:epoch, fromOwner:true, available:{ true })
        require(stale == nil && staleOwner == nil && pipe.captures == 3, "old session cannot capture after disconnect")
        link.close()
        require(pipe.closed, "flush and close simulation")
        let manual = try instance()
        manual.pipe.route = "stream"
        manual.start()
        require(await wait(2) { manual.info.ready }, "existing playback attaches")
        manual.pipe.route = "home"
        manual.pipe.playback = false
        require(await wait(2) { manual.info.phase == "waiting" }, "manual disconnect returns to passive waiting")
        let seen = manual.pipe.scans
        require(await wait(2) { manual.pipe.scans >= seen + 2 } && manual.pipe.attachments == 1 &&
                manual.pipe.scripts == 1 && manual.pipe.application?.exits == 0, "no restart after the user leaves a stream")
        manual.close()
        let refusal = try instance()
        refusal.pipe.route = "stream"
        refusal.pipe.acceptsClose = false
        var issue = false
        refusal.onIssue = { _ in issue = true }
        refusal.start()
        require(await wait(2) { refusal.info.ready }, "manually started session attaches")
        refusal.disconnectAndQuit()
        require(await wait(1) { issue } && refusal.pipe.application?.exits == 0, "failed disconnect never quits the player")
        refusal.close()
        // A real cold start can take many probe cycles. The transport is
        // attached again every four misses on exactly the same renderer.
        let pending = try instance()
        pending.pipe.route = "stream"
        pending.pipe.installation.active = false
        pending.pipe.initialMisses = 8
        pending.pipe.loading = true
        pending.start()
        let receipt = pending.stopGeneration, transportEpoch = pending.sessionGeneration
        var acknowledgments = [StreamLink.StopResult]()
        let request = Task { @MainActor in
            await pending.stopForOwner(generation: receipt, authorized: { true }) { acknowledgments.append($0) }
        }
        require(await wait(8) { pending.info.ownerStop == .loading }, "connecting request survives multiple transport re-attachments")
        require(pending.sessionGeneration >= transportEpoch + 2 && pending.stopGeneration == receipt &&
                pending.pipe.exits == 0 && acknowledgments.isEmpty, "transport changes do not invalidate the same loading console")
        try await Task.sleep(nanoseconds: 320_000_000)
        require(pending.pipe.exits == 0 && acknowledgments.isEmpty, "no premature callback during the first paused heartbeat")
        pending.pipe.loading = false
        await request.value
        require(pending.pipe.exits == 1 && pending.pipe.starts == 0 && !pending.foreground &&
                acknowledgments.isEmpty, "one background disconnect after the loading curtain clears")
        require(await wait(4) { pending.pipe.application?.exits == 1 } && acknowledgments.isEmpty,
                "pending stop still requires a stable list and an actual child exit")
        pending.pipe.onExit?()
        require(acknowledgments == [.disconnected], "pending command completes once on exit")
        for mode in ["selection", "target", "ambiguous", "left", "expired", "canceled", "replacedPlayer", "blocked"] {
            let delayed = try instance()
            let p = delayed.pipe
            p.route = "stream"
            let live = ["replacedPlayer", "blocked"].contains(mode)
            p.initialMisses = live ? 0 : 12
            p.loading = mode == "replacedPlayer"
            p.blocked = mode == "blocked"
            delayed.start()
            let initialGeneration = delayed.stopGeneration
            if live { require(await wait(2) { delayed.info.phase == "paused" }, "prepared paused player: " + mode) }
            var permitted = true, replies = [StreamLink.StopResult]()
            let operation = Task { @MainActor in
                await delayed.stopForOwner(generation: initialGeneration, timeout: mode == "expired" ? 0.15 : 5,
                                           authorized: { permitted }) { replies.append($0) }
            }
            try await Task.sleep(nanoseconds: 140_000_000)
            switch mode {
            case "selection": p.query = "?serverid=beta"
            case "target": p.pageID = "other"
            case "ambiguous": p.secondPage = true
            case "left": p.route = "home"
            case "canceled": permitted = false
            case "replacedPlayer": p.playback = false
            default: break
            }
            await operation.value
            require(replies == [.unconfirmed] && p.exits == 0 && p.application?.exits == 0 && p.starts == 0,
                    "no deferred action after a changed or invalid request: " + mode)
            if ["selection", "target", "ambiguous", "left", "replacedPlayer"].contains(mode) {
                require(initialGeneration != delayed.stopGeneration, "invalidate the original owner request: " + mode)
            }
            delayed.close()
        }
        let abandoned = try instance()
        abandoned.pipe.route = "stream"
        abandoned.start()
        require(await wait(2) { abandoned.info.ready }, "prepare owner cancellation during exit")
        var valid = true, canceledExit = [StreamLink.StopResult]()
        await abandoned.stopForOwner(generation: abandoned.stopGeneration, authorized: { valid }) { canceledExit.append($0) }
        valid = false
        require(await wait(1) { canceledExit == [.unconfirmed] } && abandoned.pipe.exits == 1 &&
                abandoned.pipe.application?.exits == 0, "a departed owner cannot cause a late app exit")
        abandoned.close()
        for route in ["stream","home","xcloud"] {
            let managed = try instance()
            let transport = managed.pipe
            transport.route = route
            managed.start()
            require(await wait(2) { managed.info.phase == (route == "stream" ? "ready" : "waiting") }, "managed " + route)
            transport.installation.active = false
            managed.pause()
            var reports = [StreamLink.StopResult]()
            await managed.stopForOwner(generation: managed.stopGeneration, authorized: { true }) { reports.append($0) }
            var duplicate: StreamLink.StopResult?
            await managed.stopForOwner(generation: managed.stopGeneration, authorized: { true }) { duplicate = $0 }
            require(duplicate == .unconfirmed && reports.isEmpty, "duplicate request does not start a second shutdown")
            require(await wait(4) { transport.application?.exits == 1 } && reports.isEmpty &&
                    transport.exits == (route == "stream" ? 1 : 0) && transport.starts == 0,
                    "wait for child exit after stable list without launch or activation: " + route)
            transport.onExit?()
            transport.onExit?()
            require(reports == [route == "stream" ? .disconnected : .quitFromList], "one acknowledgment only after exit: " + route)
        }
        for mode in ["replaced","switched","ambiguous","refused","exitDenied","unexpectedExit","newStream","otherPage"] {
            let child = try instance()
            let transport = child.pipe
            transport.route = mode == "otherPage" ? "settings" : "stream"
            child.start()
            require(await wait(2) { child.info.phase == (mode == "otherPage" ? "waiting" : "ready") }, "prepare refusal: " + mode)
            if mode == "replaced" { transport.pageID = "new" }
            if mode == "switched" { transport.query = "?serverid=beta" }
            if mode == "ambiguous" { transport.secondPage = true }
            if mode == "refused" { transport.acceptsClose = false }
            if mode == "exitDenied" { transport.application?.acceptsExit = false }
            var reports = [StreamLink.StopResult]()
            await child.stopForOwner(generation: child.stopGeneration, authorized: { true }) { reports.append($0) }
            if mode == "unexpectedExit" { transport.onExit?() }
            if mode == "newStream" {
                let first = transport.scans
                require(await wait(2) { transport.scans > first }, "first exit observation")
                transport.route = "stream"
            }
            require(await wait(4) { reports == [.unconfirmed] } &&
                    transport.application?.exits == (mode == "exitDenied" ? 1 : 0) && transport.starts == 0,
                    "never claim closure without a verified exit: " + mode)
            if ["replaced","switched","ambiguous","otherPage"].contains(mode) {
                require(transport.exits == 0, "no disconnect on unrelated page: " + mode)
            }
            child.close()
        }
        let one = try instance()
        one.requestSignInStart(script:"fixtureStart", authorized:{ true })
        one.start()
        require(await wait(2) { one.pipe.scans >= 3 } && one.pipe.starts == 1, "one command makes at most one accepted start attempt")
        one.pipe.route = "stream"
        require(await wait(2) { one.info.ready } && !one.startingConsole, "stream arrival consumes start intent")
        let firstGeneration = one.sessionGeneration
        require(await one.beginAccount(1, firstGeneration) == .ready, "new console can begin read-only checks")
        require(await one.accountStep(.guide,1,firstGeneration) == .refresh && one.pipe.accountSteps == 0,
                "do not send Guide during initial gamepad registration")
        require(await one.accountStep(.guide,1,firstGeneration + 1) == .stopped && one.pipe.accountSteps == 0,
                "startup refresh validates the current session before proceeding")
        try? await Task.sleep(nanoseconds: 1_300_000_000)
        require(await one.accountStep(.guide,1,firstGeneration) == .sent && one.pipe.accountSteps == 1,
                "settled player receives exactly one requested Guide")
        one.endAccount(1,firstGeneration)
        one.pipe.gameReplies = ["wait", "wait", true]
        require(await one.beginApex(2,firstGeneration) && one.pipe.gameStarts == 3 &&
                one.pipe.gameSteps == 0 && one.pipe.starts == 1, "APEX waits for its existing player without sending a key")
        one.endAccount(2,firstGeneration)
        one.pipe.gameReplies = ["wait",true]
        require(await one.beginGameQuit(3,firstGeneration) && one.pipe.gameStarts == 5 &&
                one.pipe.gameSteps == 0, "Quit waits for pending frames in the same session")
        one.endAccount(3,firstGeneration)
        one.pipe.gameReplies = [false,true]
        require(await !one.beginGameQuit(4,firstGeneration) && one.pipe.gameStarts == 6,
                "a rejected session cannot be retried")
        one.endAccount(4,firstGeneration)
        one.pipe.gameReplies = ["wait",true]
        let canceledGame = Task { @MainActor in await one.beginApex(5,firstGeneration) }
        require(await wait(1) { one.pipe.gameStarts == 7 }, "opened one cancelable game readiness probe")
        canceledGame.cancel()
        require(await !canceledGame.value && one.pipe.gameStarts == 7 && one.pipe.gameSteps == 0,
                "no second readiness probe after cancellation")
        one.endAccount(5,firstGeneration)
        require(await !one.beginGameQuit(6,firstGeneration+1) && one.pipe.gameStarts == 7,
                "wrong session cannot inherit pending game operations")
        one.close()
        let background = try instance()
        background.pipe.installation.active = false
        background.requestSignInStart(script:"fixtureStart", authorized:{ true })
        background.start()
        require(await wait(2) { background.pipe.starts == 1 }, "one verified background start, no activation")
        background.pipe.route = "stream"
        require(await wait(2) { background.info.canNavigate } && !background.info.toolsAvailable &&
                !background.foreground, "background console eligible for navigation only")
        let original = background.sessionGeneration
        require(await background.beginAccount(3, original) == .ready, "owner request can begin off foreground")
        background.send(["A":1])
        let deniedImage = await background.copyFrame(generation: original, available:{ true })
        require(deniedImage == nil && background.pipe.captures == 0 && background.pipe.manualPresses == 0,
                "no general screenshot or manual pad while inactive")
        require(await background.accountStep(.down,3,original) == .sent, "verified step stays inside its session")
        background.pipe.blocked = true
        require(await wait(1) { !background.info.canNavigate }, "background obstruction invalidates permission")
        require(await background.accountStep(.down,3,original) == .stopped && background.pipe.accountCalls == 2,
                "no action after the menu becomes obstructed")
        background.pipe.blocked = false
        require(await wait(1) { background.info.canNavigate }, "unchanged valid player becomes available")
        background.pipe.holdStatus = true
        require(await wait(2) { !background.info.canNavigate }, "lost heartbeat cancels a background operation")
        background.close()
        for route in ["home","xcloud"] {
            let blocked = try instance()
            blocked.pipe.route = route
            blocked.pipe.startAnswer = "choose"
            blocked.requestSignInStart(script:"fixtureStart", authorized:{ true })
            blocked.start()
            require(await wait(2) { blocked.startIssue != nil } &&
                (route == "home" ? blocked.startIssue == .ambiguous : blocked.startIssue == .cloud && blocked.pipe.scripts == 0),
                "refuse ambiguous console or cloud library: " + route)
            blocked.close()
        }
        let staleIntent = try instance()
        staleIntent.requestSignInStart(script:"fixtureStart", authorized:{ false })
        staleIntent.start()
        require(await wait(2) { staleIntent.pipe.scans >= 2 } && staleIntent.pipe.attachments == 0, "canceled bot cannot attach to home")
        staleIntent.close()
        var intent = SignInStart(script:"test", deadline:108, authorized:{ true })
        intent.received("configured", now:100)
        require(!intent.allowConfigured(102.49) && intent.allowConfigured(102.5) && !intent.current(108), "bounded preference grace period")
        intent.received(nil,now:103)
        require(!intent.current(104) && intent.issue == .failed, "unacknowledged launch cannot be retried")
    }
}
#endif
