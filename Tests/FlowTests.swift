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
    var scans = 0, attachments = 0, scripts = 0, exits = 0, captures = 0, forget = 0, chunkReads = 0
    var seenIDs = Set<Int>()
    var acceptsClose = true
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
            scans += 1
            reply(.success(["targetInfos":[["type":"page", "targetId":"fixture", "url":"app://./en/" + route + "/"]]]))
        case .attach:
            attachments += 1
            reply(.success(["sessionId": "local-test"]))
        case .open:
            guard let code = params["expression"] as? String, session == "local-test" else { fatalError("bad fixture request") }
            scripts += 1
            if code == "fixtureStream", route == "stream" {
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
            } else if command.contains("this.capture(id)") {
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
        pipe.holdStatus = true
        require(await wait(1) { pipe.deferred != nil }, "in-flight status fixture")
        link.disconnectAndQuit()
        link.disconnectAndQuit()
        pipe.deferred?(.failure(.timedOut))
        require(pipe.exits == 1 && pipe.application?.exits == 0, "disconnect happens once before quit")
        require(await wait(4) { pipe.application?.exits == 1 } && pipe.attachments == 1 && pipe.scripts == 1, "exit follows stable return to home, no reconnection")
        let stale = await link.copyFrame(generation: epoch, available: { true })
        require(stale == nil && pipe.captures == 2, "old session cannot capture after disconnect")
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
    }
}
