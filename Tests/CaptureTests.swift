import AppKit
import Foundation

private let english = KeyboardSource(id: "test.complex-layout.42", bundle: "test.keyboard", selectable: true)
private let weType = KeyboardSource(id: "test.mode.pinyin", bundle: "com.tencent.inputmethod.wetype", selectable: true)
private let other = KeyboardSource(id: "test.third-source", bundle: "test.keyboard", selectable: true)

private final class TestSources: SourceSwitching {
    var source: KeyboardSource? = english
    var workerFixture = false
    var enabled = true
    var missedReads = 0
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
        if missedReads > 0 { missedReads -= 1; return nil }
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
    var transientFailure = false
    func prepare(_ id: String) async -> Bool {
        started.append(id)
        if transientFailure { transientFailure = false; return false }
        return allowed
    }
    func finish(restored: Bool) { results.append(restored) }
}

@MainActor private final class FakeBoard: TransferClipboard {
    var writes = 0
    var changeCount = 17
    var invalid = 0
    var error = false
    var verified = true
    var onWrite: (() -> Void)?
    var posted: [UInt8] = []
    var textWrites = 0
    var expirations = 0
    var invalidImage = false
    var onPrepare: (() -> Void)?
    func prepare(_ png: Data) -> NSPasteboardItem? {
        onPrepare?()
        guard !invalidImage else { return nil }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        return item
    }
    func put(_ item: NSPasteboardItem, replacing token: Int) -> Int? {
        guard changeCount == token else { return nil }
        writes += 1
        onWrite?()
        if error { return nil }
        if let byte = item.data(forType: .png)?.first { posted.append(byte) }
        if item.types.contains(.string) { textWrites += 1 }
        changeCount += 1
        return changeCount
    }
    func containsImage(_ token: Int) -> Bool {
        if invalid > 0 { invalid -= 1; return false }
        return changeCount == token && verified
    }
    func containsText(_ token: Int) -> Bool {
        if invalid > 0 { invalid -= 1; return false }
        return token == changeCount && textWrites > 0 && verified
    }
    func clearTextIfOwned(_ token: Int) {
        if containsText(token) { expirations += 1; changeCount += 1 }
    }
}

@MainActor private final class Fixture {
    let sources = TestSources()
    let guardian = FakeGuard()
    let board = FakeBoard()
    var frames = 0
    var copiedWhileActive = false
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
        return await withCheckedContinuation { continuation in
            let accepted = capture.submit(available: { self.available }, frame: {
                self.frames += 1
                self.sources.events.append("capture")
                self.duringFrame?()
                return self.output
            }, completion: { continuation.resume(returning: $0) })
            if !accepted { continuation.resume(returning: CaptureResult(.busy)) }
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
        alarm(45) // A queue regression should fail, never hang the test suite.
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
            check(f.sources.seenCurrent && f.copiedWhileActive, "activation must be observed before paste")
            check(f.frames == 1 && f.board.writes == 1, "only one capture and one image write")
            check(f.sources.selections == [weType.id, english.id] && f.sources.source == english, "exact original ID restored")
            check(f.intervals.filter { $0 == 250 }.count == 12, "three-second observation period")
            let phases = f.sources.events.filter { !$0.hasPrefix("read.") }
            check(phases == ["capture", "find", "select." + weType.id, "paste", "select." + english.id], "strict transaction order")
            check(f.sources.events.prefix(2).elementsEqual(["capture","read." + english.id]), "frame is fixed before any input source operation")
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
            case "guard": f.guardian.allowed = false; expected = .recovery
            case "denied": f.sources.denied = true; expected = .switching
            case "false-success": f.sources.blocked = 10; expected = .switching
            default: f.available = false; expected = .interrupted
            }
            check(await f.run() == CaptureResult(expected), mode + " fails safely")
            check(f.frames == (mode == "inactive" ? 0 : 1) && f.board.writes == 0, mode + " no unauthorized write")
            if expected == .switching { check(f.sources.selections.count == 3, "bounded retries") }
            else { check(f.sources.selections.isEmpty, "no source change on preflight failure") }
        }
        do {
            let f = Fixture()
            f.sources.blocked = 1
            f.sources.refused = 1
            check(await f.run() == CaptureResult(.copied) && f.copiedWhileActive, "transient failures recover only after a positive read")
            check(f.sources.selections == [weType.id, weType.id, weType.id, english.id], "switch retry count")
        }
        // Single-read failures observed in the earlier transaction. A missing
        // value can recover; an actual different source is never a match.
        for mode in ["first", "watcher", "before-write", "observation", "last-types", "slow-types"] {
            let f = Fixture()
            switch mode {
            case "first": f.sources.missedReads = 2
            case "watcher": f.guardian.transientFailure = true
            case "before-write": f.board.onPrepare = { [unowned f] in f.sources.missedReads = 1 }
            case "observation": f.onPause = { [unowned f] ms in
                if ms == 250 && f.intervals.filter({ $0 == 250 }).count == 6 { f.sources.missedReads = 1 }
            }
            case "last-types": f.onPause = { [unowned f] ms in
                if ms == 250 && f.intervals.filter({ $0 == 250 }).count == 12 { f.board.invalid = 2 }
            }
            default: f.board.invalid = 5
            }
            check(await f.run() == CaptureResult(.copied), mode + " recovers")
            check(f.frames == 1 && f.board.writes == 1 && f.copiedWhileActive, mode + " single verified write")
            check(f.sources.selections == [weType.id, english.id] && f.intervals.filter { $0 == 250 }.count == (mode == "slow-types" ? 13 : 12),
                  mode + " exact restoration after full wait")
            if mode == "watcher" { check(f.guardian.started == [english.id, english.id], "retry the guard once") }
        }
        for mode in ["new-copy", "new-copy-during-encode", "invalid-image", "nil-at-commit",
                     "switched-at-commit", "blur-at-commit", "copy-at-commit", "cancel-at-commit"] {
            let f = Fixture()
            var expected: CaptureOutcome = .interrupted
            switch mode {
            case "new-copy": f.duringFrame = { [unowned f] in f.board.changeCount += 1 }; expected = .newerCopy
            case "new-copy-during-encode":
                f.board.onPrepare = { [unowned f] in f.board.changeCount += 1 }; expected = .newerCopy
            case "invalid-image": f.board.invalidImage = true; expected = .invalidImage
            case "nil-at-commit":
                f.onPause = { [unowned f] ms in if ms == 100 { f.sources.missedReads = 4 } }; expected = .switching
            case "switched-at-commit":
                f.onPause = { [unowned f] ms in if ms == 100 { f.sources.source = other } }; expected = .switching
            case "copy-at-commit":
                f.onPause = { [unowned f] ms in if ms == 100 { f.board.changeCount += 1 } }; expected = .newerCopy
            case "cancel-at-commit":
                f.onPause = { [unowned f] ms in if ms == 100 { f.capture.cancel() } }
            default: f.board.onPrepare = { [unowned f] in f.available = false }
            }
            check(await f.run() == CaptureResult(expected), mode + " reports the stopping point")
            check(f.frames == 1 && f.board.writes == 0 && f.sources.source == english,
                  mode + " prevents re-capture and paste, restores original")
        }
        do {
            let f = Fixture()
            f.sources.source = weType
            f.onPause = { [unowned f] ms in
                if ms == 250 && f.intervals.filter({ $0 == 250 }).count == 12 { f.board.verified = false }
                if ms == 60 { f.board.changeCount += 1 }
            }
            check(await f.run() == CaptureResult(.clipboardChanged) && f.board.writes == 1,
                  "new copy during final metadata retries is preserved")
        }
        for mode in ["video", "paste", "focus", "cancel", "source", "clipboard", "miss", "transient", "interrupted", "restoration", "quit"] {
            let f = Fixture()
            var expected: CaptureOutcome = .copied
            switch mode {
            case "video": f.output = nil; expected = .unavailable
            case "paste": f.board.error = true; expected = .write
            case "focus": f.duringFrame = { [unowned f] in f.available = false }; expected = .interrupted
            case "cancel": f.duringFrame = { [unowned f] in f.capture.cancel() }; expected = .interrupted
            case "source": f.onPause = { [unowned f] ms in if ms == 100 { f.sources.source = other } }; expected = .switching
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
        for conflict in [false, true] {
            let f = Fixture()
            var shots: [Int] = []
            var images: [Data] = []
            var results: [CaptureResult] = []
            var releases: CheckedContinuation<Void, Never>?
            for number in 1...4 {
                let accepted = f.capture.submit(available: { true }, frame: {
                    shots.append(number)
                    if number == 1 { await withCheckedContinuation { releases = $0 } }
                    return Data([UInt8(number)])
                }, verifiedImage: { images.append($0) }, completion: { results.append($0) })
                check(accepted == (number <= 3), "bounded three-shot queue")
            }
            while shots.count < 3 { await Task.yield() }
            check(shots.sorted() == [1, 2, 3] && f.board.writes == 0 && f.sources.selections.isEmpty,
                  "all shutters run immediately even if the first image is not encoded yet")
            check(f.capture.count == 3, "pending count includes encoding, queued and active shots")
            if conflict {
                f.onPause = { [unowned f] ms in if ms == 250 { f.board.changeCount += 1 } }
            }
            releases?.resume()
            while results.count < 3 { await Task.yield() }
            check(images == [Data([1]),Data([2]),Data([3])], "each verified original survives clipboard changes exactly once")
            let expected: [CaptureOutcome] = conflict ? [.clipboardChanged, .newerCopy, .newerCopy] : [.copied, .copied, .copied]
            check(results.map { $0.outcome } == expected && f.board.posted == (conflict ? [1] : [1, 2, 3]),
                  "independent frames are delivered in order and never overwrite a user copy")
            check(results.allSatisfy { $0.restored } && !f.capture.busy && f.sources.source == english,
                  "burst completed and original input mode restored")
            if !conflict { check(f.intervals.filter { $0 == 250 }.count == 36, "each queued frame has a full observation window") }
        }
        do {
            let f = Fixture()
            var results = [CaptureResult]()
            var captured: [Int] = []
            var second = false
            f.onPause = { [unowned f] ms in
                if ms == 250 && !second {
                    second = true
                    check(f.capture.submit(available: { true }, frame: {
                        captured.append(f.board.writes)
                        return Data([8])
                    }, completion: { results.append($0) }), "shot accepted during sync wait")
                }
            }
            f.capture.submit(available: { true }, frame: { Data([7]) }, completion: { results.append($0) })
            while results.count < 2 { await Task.yield() }
            check(captured == [1] && f.board.posted == [7, 8] && results.allSatisfy { $0 == CaptureResult(.copied) },
                  "a shot taken while syncing starts immediately and keeps its own pixels")
        }
        for mode in ["unrestored", "shutdown", "session-ended"] {
            let f = Fixture()
            var results: [CaptureResult] = []
            f.sources.preventRestore = mode == "unrestored"
            f.onPause = { [unowned f] ms in
                if ms == 250 {
                    if mode == "shutdown" { f.capture.shutdown() }
                    if mode == "session-ended" { f.available = false }
                }
            }
            for number in 0...2 {
                f.capture.submit(available: { f.available }, frame: { Data([UInt8(number)]) },
                                 completion: { results.append($0) })
            }
            while results.count < 3 { await Task.yield() }
            check(results.dropFirst().allSatisfy { $0.outcome == .interrupted } && f.board.writes == 1,
                  mode + " invalidates remaining queued images")
            check(!f.capture.busy && f.guardian.started.count == 1,
                  mode + " cannot start another input-source transaction")
            if mode == "unrestored" {
                check(!results[0].restored && f.guardian.results == [false], "restore failure remains visible")
            } else { check(f.sources.source == english, mode + " restores the specific input source") }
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
        await codeTransfers()
        try await clipboard()
        print("PASS capture, restoration and named pasteboard assertions: \(checks)")
    }

    static func codeTransfers() async {
        let code = DeviceCode("TEST 1234")!
        for mode in ["normal", "active", "delay", "stale", "missing", "refused", "write", "focus",
                     "changed", "metadata", "restore", "cancel", "switch", "guardian", "interrupt"] {
            let f = Fixture()
            let initialVersion = f.capture.clipboardVersion
            var expected: CaptureOutcome = .copied
            switch mode {
            case "active": f.sources.source = weType
            case "delay": f.sources.switchDelay = 2; f.board.invalid = 2
            case "stale": f.board.changeCount += 1; expected = .newerCopy
            case "missing": f.sources.enabled = false; expected = .missing
            case "refused": f.sources.blocked = 3; expected = .switching
            case "write": f.board.error = true; expected = .write
            case "focus": f.available = false; expected = .interrupted
            case "changed": f.onPause = { [unowned f] ms in if ms == 250 { f.board.changeCount += 1 } }; expected = .clipboardChanged
            case "metadata": f.board.verified = false; expected = .unconfirmed
            case "restore": f.sources.preventRestore = true
            case "cancel": f.onPause = { [unowned f] ms in if ms == 100 { f.capture.cancel() } }; expected = .interrupted
            case "switch": f.onPause = { [unowned f] ms in if ms == 100 { f.sources.source = other } }; expected = .switching
            case "guardian": f.guardian.allowed = false; expected = .recovery
            case "interrupt": f.onPause = { [unowned f] ms in if ms == 80 { f.available = false } }; expected = .interrupted
            default: break
            }
            f.board.onWrite = { [unowned f] in
                check(f.sources.source?.isWeType == true && f.sources.seenCurrent, "verified activation before publishing code")
            }
            var completed: CaptureResult?
            check(f.capture.submitCode(code, replacing:initialVersion, available:{ f.available }, completion:{ completed = $0 }),
                  "accepted explicit code operation")
            check(f.capture.syncingCode && f.capture.count == 0 &&
                  !f.capture.submitCode(code, replacing:initialVersion, available:{ true }, completion:{ _ in }),
                  "one code at a time, separate from capture count")
            while completed == nil { await Task.yield() }
            check(completed == CaptureResult(expected, restored: mode != "restore"), "text outcome: " + mode)
            check(f.frames == 0 && f.board.posted.isEmpty && f.board.writes <= 1, "code never requests pixels or reposts")
            if mode != "restore" { check(f.sources.source == (mode == "active" ? weType : english), "exact code input mode restored") }
            if mode == "active" { check(f.guardian.started.isEmpty && f.sources.selections.isEmpty, "WeType already active") }
            if expected == .copied {
                check(f.board.textWrites == 1 && f.intervals.filter { $0 == 250 }.count == 12, "full WeType observation window")
            } else if ![.unconfirmed, .clipboardChanged].contains(expected) {
                check(f.board.textWrites == 0, "no code publication on precondition failure")
            }
            f.capture.expireCode()
            check(f.board.expirations == (expected == .copied ? 1 : 0), "only expire owned text")
        }
        for codeFirst in [false,true] {
            let f = Fixture()
            var results: [CaptureResult] = []
            for isCode in [codeFirst,!codeFirst] {
                if isCode {
                    f.capture.submitCode(code, replacing:f.capture.clipboardVersion, available:{ true }, completion:{ results.append($0) })
                } else {
                    f.capture.submit(available:{ true }, frame:{ Data([23]) }, completion:{ results.append($0) })
                }
            }
            check(f.capture.count == 1 && f.capture.syncingCode, "independent progress indicators")
            while results.count < 2 { await Task.yield() }
            check(results.allSatisfy { $0 == CaptureResult(.copied) } && f.board.textWrites == 1 && f.board.posted == [23] &&
                  f.intervals.filter { $0 == 250 }.count == 24 && f.guardian.results == [true,true],
                  "images and codes share a serialized queue, both orders")
            f.capture.shutdown()
            check(f.board.expirations == (codeFirst ? 0 : 1), "shutdown keeps a subsequent image")
        }
    }

    static func clipboard() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let service = TransferPasteboard(board)
        let sources = TestSources()
        let pipeline = CaptureCoordinator(sources:sources, clipboard:service, guardian:FakeGuard(), pause:{ _ in await Task.yield() })
        let code = DeviceCode("TEST 1234")!
        for replaced in [false, true] {
            var completed: CaptureResult?
            pipeline.submitCode(code, replacing:service.changeCount, available:{ true }, completion: { completed = $0 })
            while completed == nil { await Task.yield() }
            check(completed == CaptureResult(.copied) && board.string(forType:.string) == code.value &&
                  !service.containsImage(service.changeCount), "private pasteboard receives eight plain characters and no pixels")
            if replaced { board.clearContents(); board.setString("user-owned", forType:.string) }
            pipeline.expireCode()
            check(board.string(forType:.string) == (replaced ? "user-owned" : nil), "private pasteboard expiry respects new copy")
        }
        let old = board.changeCount
        check(await service.prepare(Data([1, 2, 3])) == nil && board.changeCount == old, "invalid image cannot clear board")
        let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 18, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        pixels.setColor(NSColor(deviceRed: 0.1, green: 0.9, blue: 0.3, alpha: 1), atX: 17, y: 9)
        let png = pixels.representation(using: .png, properties: [:])!
        guard let item = await service.prepare(png), let token = service.put(item, replacing: old) else { fatalError("named board write") }
        check(service.containsImage(token) && board.data(forType: .png) == png, "PNG bytes preserved exactly")
        check(board.data(forType: .tiff)?.isEmpty == false, "TIFF representation")
        let image = NSBitmapImageRep(data: board.data(forType: .png)!)
        check(image?.pixelsWide == 32 && image?.pixelsHigh == 18 && (image?.colorAt(x: 17, y: 9)?.greenComponent ?? 0) > 0.5,
              "actual pixel roundtrip")
        board.clearContents()
        check(!service.containsImage(token), "user replacement detected")
        let newer = NSPasteboardItem()
        newer.setString("offline-test", forType: .string)
        check(board.writeObjects([newer]), "independent copy on private pasteboard")
        let changed = board.changeCount
        check(service.put(item, replacing: token) == nil && board.changeCount == changed &&
              board.string(forType: .string) == "offline-test", "stale transaction cannot replace a newer copy")
        for _ in 0..<24 {
            let generation = board.changeCount
            guard let next = await service.prepare(png), let posted = service.put(next, replacing: generation) else {
                fatalError("repeated private board posting")
            }
            check(service.containsImage(posted) && board.data(forType: .png) == png,
                  "repeated real writes retain the generation and PNG data")
        }
    }
}
