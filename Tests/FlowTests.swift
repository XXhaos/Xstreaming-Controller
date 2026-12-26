// Compile in place of PrivatePipe.swift. This test owns no process, fd, real
// application or network connection. Every transport reply is manufactured.
import AppKit
import Foundation

typealias JSONObject = [String: Any]
enum PipeError: Error { case timedOut }

struct Installation {
    var active = true
    func matches(_ app: NSRunningApplication?) -> Bool { active }
}

final class FakePlayer {
    let processIdentifier: pid_t
    var exits = 0
    init(_ pid: pid_t) { processIdentifier = pid }
    func terminate() -> Bool { exits += 1; return true }
}

final class PrivatePipe {
    enum Method { case targets, attach, open, call, release, detach }
    typealias Reply = (Result<JSONObject, PipeError>) -> Void
    var onExit: (() -> Void)?
    let pid: pid_t
    var installation: Installation
    let application: FakePlayer?
    var route = "home"
    var starts = 0, visits = 0, exits = 0, captures = 0, forget = 0, chunkReads = 0
    var startup = ["wait","started"]
    var acceptsClose = true
    var missingReply = false
    var controls = true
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
            reply(.success(["targetInfos":[["type":"page", "targetId":"fixture", "url":"app://./en/" + route + "/"]]]))
        case .attach: reply(.success(["sessionId": "local-test"]))
        case .open:
            guard let code = params["expression"] as? String, session == "local-test" else { fatalError("bad fixture request") }
            if code.hasPrefix("fixtureHome") {
                visits += 1
                let action = startup.isEmpty ? "cancel" : startup.removeFirst()
                if action == "started" {
                    starts += 1
                    if !missingReply { route = "stream" }
                }
                if missingReply { reply(.failure(.timedOut)) }
                else { answer(action) }
            } else if code == "fixtureStream", route == "stream" {
                reply(.success(["result": ["objectId":"player-object"]]))
            } else { reply(.failure(.timedOut)) }
        case .call:
            let command = params["functionDeclaration"] as? String ?? ""
            guard session == "local-test" && params["objectId"] as? String == "player-object" else { fatalError("wrong object") }
            if command.contains("this.status") {
                if holdStatus { deferred = reply; return }
                if !playback { answer(NSNull()); return }
                answer(["ready":controls, "usable":true, "keys":controls ? ["A":"virtual"] : [:],
                        "x":0.0, "y":0.0, "width":1024.0, "height":640.0] as JSONObject)
            } else if command.contains("this.capture()") {
                captures += 1
                remaining = bytes.base64EncodedData()
                answer(remaining.count)
            } else if command.contains("this.nextFramePart()") {
                chunkReads += 1
                let part = remaining.prefix(FrameBuffer.part)
                let content = String(decoding: part, as: UTF8.self)
                remaining.removeFirst(part.count)
                answer(content)
            } else if command.contains("this.forgetFrame()") {
                forget += 1; remaining.removeAll(); answer(true)
            } else if command.contains("this.disconnect()") {
                exits += 1
                if acceptsClose { route = "home" }
                answer(acceptsClose)
            } else { answer(true) }
        case .release, .detach: reply(.success([:]))
        }
    }
    func shutdown(flush: Bool) { closed = flush }
}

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
        try StreamLink(installation: Installation(), script: "fixtureStream", home: "fixtureHome")
    }
    static func main() async throws {
        let link = try instance()
        let pipe = link.pipe
        guard pipe.pid > 0, NSScreen.screens.first != nil else {
            print("SKIP simulation requires a GUI login")
            return
        }
        link.requestConsole()
        link.start()
        require(await wait(4) { link.info.ready } && pipe.starts == 1 && pipe.visits == 2, "wait for console and start exactly once")
        pipe.bytes = Data(repeating: 252, count: 3_000_001)
        let epoch = link.sessionGeneration
        let denied = await link.copyFrame(generation: epoch, verified: { false })
        require(denied == nil && pipe.captures == 0, "no media request before input-source verification")
        let image = await link.copyFrame(generation: epoch, verified: { true })
        require(image == pipe.bytes && pipe.chunkReads > 5 && pipe.remaining.isEmpty && pipe.forget == 1, "large frame transfer and cleanup")
        let stopAt = pipe.chunkReads + 1
        let partial = await link.copyFrame(generation: epoch) { pipe.chunkReads < stopAt }
        require(partial == nil && pipe.remaining.isEmpty && pipe.forget == 2, "mid-transfer source change cancels and discards frame")
        pipe.controls = false
        require(await wait(1) { link.info.toolsAvailable && !link.info.ready }, "toolbar remains available without mapped input")
        pipe.holdStatus = true
        require(await wait(1) { pipe.deferred != nil }, "in-flight status fixture")
        link.disconnectAndQuit()
        link.disconnectAndQuit()
        pipe.deferred?(.failure(.timedOut))
        require(pipe.exits == 1 && pipe.application?.exits == 0, "disconnect happens once before quit")
        require(await wait(4) { pipe.application?.exits == 1 } && pipe.starts == 1, "exit follows stable return to home, no reconnection")
        let stale = await link.copyFrame(generation: epoch, verified: { true })
        require(stale == nil && pipe.captures == 2, "old session cannot capture after disconnect")
        link.close()
        require(pipe.closed, "flush and close simulation")
        let manual = try instance()
        manual.start()
        require(await wait(1) { manual.info.phase == "waiting" } && manual.pipe.visits == 0, "manual path cannot initiate a stream")
        manual.pipe.startup = ["choose"]
        manual.requestConsole()
        require(await wait(2) { manual.info.phase == "choosing" } && manual.pipe.starts == 0, "multiple consoles require user choice")
        manual.close()
        let silent = try instance()
        silent.pipe.startup = ["started", "started"]
        silent.pipe.missingReply = true
        silent.requestConsole()
        silent.start()
        require(await wait(2) { silent.info.phase == "waiting" } && silent.pipe.visits == 1 && silent.pipe.starts == 1, "lost reply never repeats Start stream")
        silent.close()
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
    }
}
