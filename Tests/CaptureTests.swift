import AppKit
import Foundation

private let english = KeyboardSource(id: "test.complex-layout.42", bundle: "test.keyboard", selectable: true)
private let weType = KeyboardSource(id: "test.mode.pinyin", bundle: "com.tencent.inputmethod.wetype", selectable: true)
private let other = KeyboardSource(id: "test.third-source", bundle: "test.keyboard", selectable: true)

private final class TestSources: SourceSwitching {
    var source: KeyboardSource? = english
    var workerFixture = false
    var enabled = true
    var switchDelay = 0
    var restoreDelay = 0
    var reads = 0
    var selections = [String]()
    var pending: KeyboardSource?
    var denied = false
    var blocked = 0
    var preventRestore = false
    var refused = 0
    var seenCurrent = false
    var events = [String]()
    func current() -> KeyboardSource? {
        if workerFixture && events.count == 1 { source = weTypeMode }
        if let pending {
            if reads > 0 { reads -= 1 }
            else { source = pending; self.pending = nil }
        }
        if source?.isWeType == true { seenCurrent = true }
        events.append("read." + (source?.id ?? "none"))
        return source
    }
    func weType() -> KeyboardSource? { events.append("find"); return enabled ? weTypeMode : nil }
    private var weTypeMode: KeyboardSource {
        KeyboardSource(id: "test.mode.pinyin", bundle: "com.tencent.inputmethod.wetype", selectable: true)
    }
    func select(_ id: String) -> Bool {
        events.append("select." + id)
        selections.append(id)
        if id == weTypeMode.id {
            if denied { return false }
            if refused > 0 { refused -= 1; return false }
            if blocked > 0 { blocked -= 1; return true }
            pending = weTypeMode
            reads = switchDelay
        } else {
            guard !preventRestore, id == english.id else { return false }
            pending = english
            reads = restoreDelay
        }
        return true
    }
}

@MainActor private final class FakeGuard: RestorationGuard {
    var started: [String] = []
    var results: [Bool] = []
    var allowed = true
    func prepare(_ id: String) async -> Bool { started.append(id); return allowed }
    func finish(restored: Bool) { results.append(restored) }
}

@MainActor private final class FakeBoard: ImageClipboard {
    var writes = 0
    var changeCount = 17
    var invalid = 0
    var error = false
    var verified = true
    var onWrite: (() -> Void)?
    func put(_ png: Data) -> Int? {
        writes += 1
        onWrite?()
        if error { return nil }
        changeCount += 1
        return changeCount
    }
    func containsImage(_ token: Int) -> Bool {
        if invalid > 0 { invalid -= 1; return false }
        return changeCount == token && verified
    }
}

@MainActor private final class Fixture {
    let sources = TestSources()
    let guardian = FakeGuard()
    let board = FakeBoard()
    var frames = 0
    var copiedWhileActive = false
    var verifiedAtCapture = false
    var available = true
    var output: Data? = Data([42])
    var duringFrame: (() -> Void)?
    var onPause: ((Int) -> Void)?
    var intervals = [Int]()
    lazy var capture = CaptureCoordinator(sources: sources, clipboard: board, guardian: guardian, pause: { [unowned self] ms in
        self.intervals.append(ms)
        self.onPause?(ms)
        await Task.yield()
    })
    func run() async -> CaptureResult {
        board.onWrite = { [unowned self] in
            self.copiedWhileActive = self.sources.source?.isWeType == true
            self.sources.events.append("paste")
        }
        return await capture.run(available: { self.available }) { verified in
            self.frames += 1
            self.verifiedAtCapture = self.sources.seenCurrent && verified()
            self.sources.events.append("capture")
            self.duringFrame?()
            return self.output
        }
    }
}

@main @MainActor enum CaptureTests {
    static var checks = 0
    static func check(_ ok: Bool, _ title: String) {
        checks += 1
        guard ok else { fatalError("FAIL " + title) }
    }

    static func main() async throws {
        if CommandLine.arguments.dropFirst().elementsEqual([InputRestorer.flag]) {
            let mock = TestSources()
            mock.workerFixture = true
            let code = InputRestorer.run(sources: mock)
            // Encode whether a real child ran its cleanup on the mock.
            exit(code == 0 && mock.selections == [english.id] ? 17 : code)
        }
        signal(SIGPIPE, SIG_IGN)
        for clean in [true, false] {
            let guardian = InputRestorer()
            check(await guardian.prepare(english.id), "child handshakes using two private pipes")
            guard let worker = guardian.worker else { fatalError("missing helper") }
            guardian.finish(restored: clean)
            for _ in 0..<100 where worker.isRunning { try await Task.sleep(nanoseconds: 30_000_000) }
            check(!worker.isRunning && worker.terminationStatus == (clean ? 0 : 17),
                  clean ? "clean exit disarms real child" : "real EOF restores exactly once on simulated sources")
        }
        let mismatch = InputRestorer()
        check(!(await mismatch.prepare(other.id)), "guardian rejects a different source snapshot")
        // This smoke check only reads the current source and enabled-mode list.
        // Every selection below runs on TestSources, never the user's session.
        let real = SystemSources()
        let saved = real.current()
        let enabled = real.weType()
        if let enabled { check(enabled.selectable && enabled.isWeType, "WeType mode is selectable") }
        print("Read-only TIS probe: current ID available=\(saved?.id.isEmpty == false), enabled WeType mode=\(enabled != nil)")
        do {
            let f = Fixture()
            f.sources.switchDelay = 4
            f.sources.restoreDelay = 1
            let result = await f.run()
            check(result == CaptureResult(.copied), "success")
            check(f.guardian.started == [english.id] && f.guardian.results == [true], "recovery is armed before switching and disarmed after verification")
            check(f.verifiedAtCapture && f.copiedWhileActive, "activation must be observed at capture and paste")
            check(f.frames == 1 && f.board.writes == 1, "only one capture and one image write")
            check(f.sources.selections == [weType.id, english.id] && f.sources.source == english, "exact original ID restored")
            check(f.intervals.filter { $0 == 250 }.count == 12, "three-second observation period")
            let phases = f.sources.events.filter { !$0.hasPrefix("read.") }
            check(phases == ["find", "select." + weType.id, "capture", "paste", "select." + english.id], "strict transaction order")
            check(f.sources.events.first == "read." + english.id, "record original first")
        }
        do {
            let f = Fixture()
            f.sources.source = weType
            f.sources.enabled = false
            check(await f.run() == CaptureResult(.copied), "already in WeType")
            check(f.sources.selections.isEmpty && f.guardian.started.isEmpty && f.sources.source == weType, "no redundant switch or watcher")
            check(f.intervals.reduce(0,+) == 3000, "already-active WeType still waits")
            f.output = nil
            check(await f.run() == CaptureResult(.unavailable) && f.sources.selections.isEmpty, "failure leaves WeType active")
        }
        for mode in ["missing", "no-current", "not-selectable", "guard", "denied", "false-success", "inactive"] {
            let f = Fixture()
            var expected: CaptureOutcome = .unknown
            switch mode {
            case "missing": f.sources.enabled = false; expected = .missing
            case "no-current": f.sources.source = nil
            case "not-selectable": f.sources.source = KeyboardSource(id: "no-restore", bundle: "fixture", selectable: false)
            case "guard": f.guardian.allowed = false
            case "denied": f.sources.denied = true; expected = .switching
            case "false-success": f.sources.blocked = 10; expected = .switching
            default: f.available = false; expected = .interrupted
            }
            check(await f.run() == CaptureResult(expected), mode + " fails safely")
            check(f.frames == 0 && f.board.writes == 0, mode + " no unauthorized capture")
            if expected == .switching { check(f.sources.selections.count == 3, "bounded retries") }
            else { check(f.sources.selections.isEmpty, "no source change on preflight failure") }
        }
        do {
            let f = Fixture()
            f.sources.blocked = 1
            f.sources.refused = 1
            check(await f.run() == CaptureResult(.copied) && f.verifiedAtCapture, "transient failures recover only after a positive read")
            check(f.sources.selections == [weType.id, weType.id, weType.id, english.id], "switch retry count")
        }
        for mode in ["video", "paste", "focus", "cancel", "source", "clipboard", "miss", "transient", "interrupted", "restoration", "quit"] {
            let f = Fixture()
            var expected: CaptureOutcome = .copied
            switch mode {
            case "video": f.output = nil; expected = .unavailable
            case "paste": f.board.error = true; expected = .write
            case "focus": f.duringFrame = { [unowned f] in f.available = false }; expected = .interrupted
            case "cancel": f.duringFrame = { [unowned f] in f.capture.cancel() }; expected = .interrupted
            case "source": f.duringFrame = { [unowned f] in f.sources.source = other }; expected = .switching
            case "clipboard": f.onPause = { [unowned f] ms in if ms == 250 { f.board.changeCount += 1 } }; expected = .clipboardChanged
            case "miss": f.board.verified = false; expected = .unconfirmed
            case "transient": f.board.invalid = 2
            case "interrupted": f.onPause = { [unowned f] ms in if ms == 250 { f.sources.source = other } }; expected = .unconfirmed
            case "restoration": f.sources.preventRestore = true
            default: f.duringFrame = { [unowned f] in f.capture.shutdown() }; expected = .interrupted
            }
            let result = await f.run()
            check(result == CaptureResult(expected, restored: mode != "restoration"), mode + " reports correct result")
            if mode == "restoration" { check(f.guardian.results == [false], "failed restore leaves recovery enabled") }
            else { check(f.sources.source == english, mode + " restores original source") }
            check(f.board.writes <= 1, mode + " never rewrites a newer copy")
            if ["focus", "cancel", "video", "source", "quit"].contains(mode) { check(f.board.writes == 0, mode + " no paste") }
            check(!f.capture.busy, mode + " clears busy state")
        }
        do {
            let f = Fixture()
            f.sources.source = weType
            let primary = await f.capture.run(available: { true }) { _ in
                let second = await f.run()
                check(second.outcome == .busy && f.frames == 0, "no overlapping transaction")
                return Data([1])
            }
            check(primary == CaptureResult(.copied) && f.board.writes == 1, "only first transaction writes")
        }
        do {
            let s = TestSources()
            s.source = weType
            check(InputRestorer.recover(english, with: s, wait: {}) && s.source == english, "recovery after parent death")
            s.source = other
            check(!InputRestorer.recover(english, with: s, wait: {}) && s.source == other, "recovery does not override a later deliberate source")
            s.source = english
            s.selections.removeAll()
            check(InputRestorer.recover(english, with: s, wait: {}) && s.selections.isEmpty, "no recovery on clean completion")
        }
        try clipboard()
        print("PASS capture, restoration and named pasteboard assertions: \(checks)")
    }

    static func clipboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let service = PasteboardImages(board)
        let old = board.changeCount
        check(service.put(Data([1, 2, 3])) == nil && board.changeCount == old, "invalid image cannot clear board")
        let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 18, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        pixels.setColor(NSColor(deviceRed: 0.1, green: 0.9, blue: 0.3, alpha: 1), atX: 17, y: 9)
        let png = pixels.representation(using: .png, properties: [:])!
        guard let token = service.put(png) else { fatalError("named board write") }
        check(service.containsImage(token) && board.data(forType: .png) == png, "PNG bytes preserved exactly")
        check(board.data(forType: .tiff)?.isEmpty == false, "TIFF representation")
        let image = NSBitmapImageRep(data: board.data(forType: .png)!)
        check(image?.pixelsWide == 32 && image?.pixelsHigh == 18 && (image?.colorAt(x: 17, y: 9)?.greenComponent ?? 0) > 0.5,
              "actual pixel roundtrip")
        board.clearContents()
        check(!service.containsImage(token), "user replacement detected")
    }
}
