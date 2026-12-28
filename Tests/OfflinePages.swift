import AppKit
import WebKit
import Foundation

// The app scheme is served entirely in memory. This is a test page, not the
// official app or a browser tab. Supplying focus on the fixture avoids taking
// over the user's active application. No system pasteboard is touched.
final class PageFixture: NSObject, WKURLSchemeHandler {
    let payload: Data
    init(js: String) {
        let html = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; media-src blob:; connect-src 'none'">
        </head><body><div id="root"></div><script>
        document.hasFocus = () => true;
        Object.defineProperty(document, "hidden", {value:false});
        window.onerror = (message) => { window.fixtureError = String(message).slice(0,160) };
        </script><script>\(js.replacingOccurrences(of: "</script", with: "<\\/script"))</script></body></html>
        """
        payload = Data(html.utf8)
    }
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.scheme == "app", url.host == "." else { return }
        task.didReceive(URLResponse(url: url, mimeType: "text/html", expectedContentLength: payload.count, textEncodingName: "utf-8"))
        task.didReceive(payload)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

// Even if the user changes input sources mid-test, this adapter has no
// ability to select one. This optional branch uses only a unique pasteboard.
struct ReadOnlySources: SourceSwitching {
    func current() -> KeyboardSource? { SystemSources().current() }
    func weType() -> KeyboardSource? { nil }
    func select(_ id: String) -> Bool { fatalError("Test must not select any input source") }
}

// The dense-frame fixture always runs, regardless of the user's input method.
struct SimulatedWeType: SourceSwitching {
    func current() -> KeyboardSource? {
        KeyboardSource(id: "fixture.pinyin", bundle: "com.tencent.inputmethod.wetype", selectable: true)
    }
    func weType() -> KeyboardSource? { nil }
    func select(_ id: String) -> Bool { fatalError("Fixture cannot switch system input") }
}

@MainActor final class ReadOnlyGuard: RestorationGuard {
    func prepare(_ id: String) async -> Bool { false }
    func finish(restored: Bool) {}
}

@main @MainActor final class OfflinePages {
    static func check(_ good: Bool, _ name: String) {
        if !good { print("FAIL", name); exit(1) }
        print("PASS", name)
    }
    static func snapshot(_ view: WKWebView, id: Int) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            view.callAsyncJavaScript("""
                shutter.started = performance.now();
                const image = fixtureLink.capture(id);
                shutter.immediate = shutter.draws;
                return await image;
                """, arguments: ["id": id], in: nil, in: .page) { result in
                switch result {
                case .success(let value): continuation.resume(returning: value as? Int ?? 0)
                case .failure(let error): continuation.resume(throwing: error)
                }
            }
        }
    }

    static func frozenImage(_ view: WKWebView, id: Int) async -> Data? {
        guard let size = try? await snapshot(view, id: id), var buffer = FrameBuffer(length: size) else { return nil }
        while !buffer.complete {
            guard let part = try? await view.evaluateJavaScript("fixtureLink.nextFramePart(\(id))") as? String,
                  buffer.append(part) else { return nil }
        }
        return buffer.image
    }

    static func captureImage(_ view: WKWebView, _ capture: CaptureCoordinator, id: Int) async -> CaptureResult {
        await withCheckedContinuation { continuation in
            let accepted = capture.submit(available: { true }, frame: { await frozenImage(view, id: id) },
                                          completion: { continuation.resume(returning: $0) })
            if !accepted { continuation.resume(returning: CaptureResult(.busy)) }
        }
    }

    static func burst(_ view: WKWebView) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let capture = CaptureCoordinator(sources: SimulatedWeType(), clipboard: TransferPasteboard(board),
                                         guardian: ReadOnlyGuard())
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                guard (try? await view.evaluateJavaScript("fixtureLink.status(false)?.ready === true")) as? Bool == true
                    else { return false }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            return true
        }
        defer { heartbeat.cancel() }
        var received = [Int]()
        var frozen = 0
        let start = ProcessInfo.processInfo.systemUptime
        for index in 0...2 {
            _ = try await view.evaluateJavaScript("mark(\(index)); true")
            var reached = false
            for attempt in 0..<100 {
                if (try? await view.evaluateJavaScript("markerReady()")) as? Bool == true { reached = true; break }
                if attempt % 10 == 9 { _ = try await view.evaluateJavaScript("mark(\(index)); true") }
                try await Task.sleep(nanoseconds: 15_000_000)
            }
            guard reached else { check(false, "Synthetic video changed to the requested color"); return }
            let accepted = capture.submit(available: { true }, frame: {
                let image = await frozenImage(view, id: 10 + index)
                frozen += 1
                return image
            }, completion: { result in
                guard result == CaptureResult(.copied), let png = board.data(forType: .png),
                      let sample = NSBitmapImageRep(data: png)?.colorAt(x: 50, y: 80)?.usingColorSpace(.deviceRGB) else {
                    received.append(-1); return
                }
                received.append(sample.blueComponent > 0.7 ? 1 : sample.greenComponent > 0.6 ? 2 : 0)
            })
            guard accepted else { check(false, "Burst accepted"); return }
            for _ in 0..<100 where frozen == index { try await Task.sleep(nanoseconds: 5_000_000) }
        }
        check(frozen == 3 && capture.count == 3 && received.isEmpty,
              "All three changing video frames are frozen before the first sync wait ends")
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("Timing: three changing 320x180 frames frozen in", Int(elapsed * 1000), "ms including fixture video changes")
        for _ in 0..<660 where received.count < 3 { try await Task.sleep(nanoseconds: 25_000_000) }
        check(received == [0, 1, 2] && !capture.busy && ProcessInfo.processInfo.systemUptime - start >= 8.9,
              "Red, blue and yellow captured frames arrive in order, each with a full three-second wait")
        heartbeat.cancel()
        check(await heartbeat.value, "Game bridge stays responsive throughout a three-shot queue")
    }

    static func denseFrames(_ view: WKWebView) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let capture = CaptureCoordinator(sources: SimulatedWeType(), clipboard: TransferPasteboard(board),
                                         guardian: ReadOnlyGuard())
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                guard (try? await view.evaluateJavaScript("fixtureLink.status(false)?.ready === true")) as? Bool == true
                    else { return false }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            return true
        }
        defer { heartbeat.cancel() }
        for trial in 0..<3 {
            if trial == 0 { _ = try await view.evaluateJavaScript("gap(); true") }
            let previous = board.changeCount
            let result = await captureImage(view, capture, id: trial + 1)
            let immediate = try await view.evaluateJavaScript("shutter.immediate === shutter.draws") as? Bool
            let delay = (try await view.evaluateJavaScript("shutter.delay")) as? Double ?? -1
            if trial == 0 {
                check(immediate == false && delay >= 24, "Two unavailable video reads recover on the same live bridge")
            } else {
                check(immediate == true, "Full HD shutter draws in the same JS turn, before encoding or WeType")
                print("Timing: draw starts", String(format: "%.2f", delay), "ms after fixture bridge invocation")
            }
            let png = board.data(forType: .png) ?? Data()
            let image = NSBitmapImageRep(data: png)
            let marker = image?.colorAt(x: 40, y: 40)?.usingColorSpace(.deviceRGB)
            check(result == CaptureResult(.copied) && previous != board.changeCount && png.count > 3 * 1024 * 1024 &&
                  image?.pixelsWide == 1920 && image?.pixelsHigh == 1080 && (marker?.redComponent ?? 0) > 0.7 &&
                  (marker?.greenComponent ?? 1) < 0.3 && board.availableType(from: [.tiff]) == .tiff,
                  "Full HD video, multi-part PNG and private pasteboard round trip \(trial + 1)")
        }
        heartbeat.cancel()
        check(await heartbeat.value, "Large frames preserve WebKit session heartbeats")
    }
    static func account(_ view: WKWebView) async throws {
        func query(_ script: String) async throws -> Bool {
            try await withCheckedThrowingContinuation { continuation in
                view.callAsyncJavaScript(script, arguments:[:], in:nil, in:.page) { result in
                    continuation.resume(with: result.map { $0 as? Bool == true })
                }
            }
        }
        let cold = try await query("""
          const lookup = window.XStreaming.send;
          try {
            window.XStreaming.send = async () => undefined;
            const first = await fixtureLink.beginAccount(4);
            document.hasFocus = () => false;
            window.dispatchEvent(new Event("blur"));
            const status = fixtureLink.status(false);
            if (!status.accountReady || status.ready || status.usable || fixtureLink.apply({A:1})) return false;
            window.XStreaming.send = async (...args) => ({...await lookup(...args), playerState: "pending"});
            const second = await fixtureLink.beginAccount(4);
            return first === "wait" && second === "wait" && fixtureLink.accountFrame(4) == null
              && !(await fixtureLink.accountStep(4, 0, 0));
          } finally { window.XStreaming.send = lookup; }
        """)
        check(cold, "Switching apps during startup keeps the request pending with manual controls disabled")
        let attached = try await query("return await fixtureLink.beginAccount(4)")
        check(attached, "Compiled bridge verifies a single offline React console session")
        var frames: [Data] = []
        var metrics: [String] = []
        for _ in 0..<25 {
            try await Task.sleep(nanoseconds: 85_000_000)
            let data = try await view.evaluateJavaScript("fixtureLink.status(false); fixtureLink.accountFrame(4)") as? String
            if metrics.count < 5 {
                if let state = try await view.evaluateJavaScript("""
                    (()=>{
                      const video=document.querySelector("video");
                      try {
                        const item=new VideoFrame(video);
                        const snapshot=[video.currentTime,item.timestamp,item.displayWidth].join("/");
                        item.close();return snapshot;
                      } catch (e) { return e.name; }
                    })()
                    """) as? String { metrics.append(state) }
            }
            if let data, let bytes = Data(base64Encoded:data) { frames.append(bytes) }
            if frames.count == 2 { break }
        }
        let valid = try await query("return await fixtureLink.accountValid(4)")
        if frames.count != 2 { print("Offline video clock/timestamp/width:",metrics, "frames",frames.count) }
        check(valid && frames.count == 2, "Two fresh sign-in frames after focus loss in the compiled bridge")
        let stopped = try await view.evaluateJavaScript("fixtureLink.endAccount(4); fixtureLink.accountFrame(4) === null")
        check(stopped as? Bool == true, "No further account frames after release")
        _ = try await view.evaluateJavaScript("fixtureLink.dispose(); true")
        var consensus = CodeConsensus()
        var result: DeviceCode?
        for frame in frames {
            let reading = try GuideImage(frame)?.read(checkLogin:true)
            result = consensus.accept(reading?.code)
        }
        guard let code = result, code == DeviceCode("TEST1234") else { check(false, "Vision corroborates the offline fixture"); return }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let pipeline = CaptureCoordinator(sources:SimulatedWeType(), clipboard:TransferPasteboard(board), guardian:ReadOnlyGuard())
        var outcome: CaptureResult?
        pipeline.submitCode(code, replacing:board.changeCount, available:{ true }, completion:{ outcome = $0 })
        for _ in 0..<150 where outcome == nil { try await Task.sleep(nanoseconds: 40_000_000) }
        check(outcome == CaptureResult(.copied) && board.string(forType:.string) == code.value,
              "Generated video to Vision to isolated plain text through the same WeType queue")
        pipeline.expireCode()
        check(board.string(forType:.string) == nil, "Transient test code cleared")
    }

    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let fixture = PageFixture(js: try String(contentsOfFile: "build/offline-page.js", encoding: .utf8))
        let assets = ProcessInfo.processInfo.environment["XSC_TEST_ASSETS"] ?? "build/web"
        check(!FileManager.default.fileExists(atPath: assets + "/home.js"), "Legacy automatic-launch script absent")
        let command = try String(contentsOfFile: assets + "/signin-start.js", encoding: .utf8)
        let stream = try String(contentsOfFile: assets + "/stream.js", encoding: .utf8)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.setURLSchemeHandler(fixture, forURLScheme: "app")
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 540), configuration: config)
        let window = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = view
        window.ignoresMouseEvents = true
        window.alphaValue = 0.001
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for path in ["home/", "xcloud/", "stream/?bar", "stream/?idle", "stream/?bar&dense",
                     "stream/?serverid=AABBCCDDEEFF", "stream/?owner&bar", "stream/?owner&idle"] {
            let target = "app://./zh/" + path
            view.load(URLRequest(url: URL(string: target)!))
            var ready = false
            for _ in 0..<90 {
                try await Task.sleep(nanoseconds: 50_000_000)
                if (try? await view.evaluateJavaScript("location.href === '\(target)' && !!window.counters")) as? Bool == true {
                    ready = true; break
                }
            }
            if !ready { print("Fixture error", (try? await view.evaluateJavaScript("window.fixtureError || location.pathname")) ?? "") }
            check(ready, "Non-network React fixture " + path)
            if path == "home/" || path == "xcloud/" {
                let inert = try await view.evaluateJavaScript("(" + stream + ") === null && counters.starts === 0 && counters.prefs === 0")
                check(inert as? Bool == true && view.url?.absoluteString == target, "No start, navigation or preference changes on " + path)
                let result = try await view.evaluateJavaScript("document.hasFocus = () => false; (" + command + ")(true)")
                let counts = try await view.evaluateJavaScript("[counters.starts, counters.prefs]") as? [Int]
                if path == "home/" {
                    check(result as? String == "started" && counts == [1, 0], "Explicit command uses the single primary action, never the preference")
                } else {
                    check(result as? String == "cancel" && counts == [0, 0], "Command cannot start through the cloud library")
                }
                continue
            }
            var videoReady = false
            for _ in 0..<80 {
                if (try? await view.evaluateJavaScript("document.querySelector('video').readyState >= 2")) as? Bool == true {
                    videoReady = true; break
                }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            if !videoReady { print("Fixture error", (try? await view.evaluateJavaScript("window.fixtureError || document.querySelector('video').readyState")) ?? "") }
            check(videoReady, "Synthetic MediaStream supplies a decoded frame")
            let connected = try await view.evaluateJavaScript("window.fixtureLink = " + stream + "; !!window.fixtureLink?.status(false).ready")
            check(connected as? Bool == true, "Production stream bridge discovers the React player")
            if path.contains("owner") {
                let gated = try await view.evaluateJavaScript("""
                    const curtain = document.createElement('div');
                    curtain.className = 'loading'; document.body.append(curtain);
                    const held = fixtureLink.status(false).ownerStop === 'loading' && !fixtureLink.disconnect(true);
                    curtain.remove();
                    held && !counters.disconnect && !counters.fallback
                    """)
                check(gated as? Bool == true, "The original loading screen blocks early owner disconnect")
                let paused = try await view.evaluateJavaScript("""
                    document.hasFocus = () => false;
                    fixtureLink.status(false).ownerStop === 'ready' && !fixtureLink.status(false).usable && !fixtureLink.apply({A:1}) &&
                    !fixtureLink.disconnect() && !counters.disconnect && !counters.fallback
                    """)
                check(paused as? Bool == true, "Background play keeps manual controls inactive")
                let once = try await view.evaluateJavaScript("fixtureLink.disconnect(true) && !fixtureLink.disconnect(true)")
                check(once as? Bool == true, "Explicit private stop can leave the same live background player once")
                let expected = path.contains("bar") ? "counters.disconnect === 1 && !counters.fallback" :
                    "counters.fallback === 1 && !counters.disconnect"
                let clean = try await view.evaluateJavaScript("!counters.power && !counters.starts && !counters.prefs && " + expected)
                check(clean as? Bool == true, "Owner stop never launches, changes preferences or powers off")
                _ = try await view.evaluateJavaScript("fixtureLink.dispose(); true")
                continue
            }
            if path.contains("serverid=") { try await account(view); continue }
            if path.contains("dense") {
                try await denseFrames(view)
                _ = try await view.evaluateJavaScript("fixtureLink.dispose(); true")
                continue
            }
            let length = try await snapshot(view, id: 1)
            let encoded = try await view.evaluateJavaScript("fixtureLink.nextFramePart(1)") as? String ?? ""
            let data = Data(base64Encoded: encoded) ?? Data()
            let pixels = NSBitmapImageRep(data: data)
            check(length > 0 && encoded.utf8.count == length && pixels?.pixelsWide == 320 && pixels?.pixelsHigh == 180,
                  "Copied media dimensions independent of the 960×540 window")
            let left = pixels?.colorAt(x: 10, y: 80)?.usingColorSpace(.deviceRGB)
            let right = pixels?.colorAt(x: 310, y: 80)?.usingColorSpace(.deviceRGB)
            check((left?.redComponent ?? 0) > 0.7 && (right?.blueComponent ?? 0) > 0.7 &&
                  (left?.greenComponent ?? 1) < 0.3 && (right?.greenComponent ?? 1) < 0.3,
                  "Red and blue video pixels preserved beneath a solid green UI layer")
            let drained = try await view.evaluateJavaScript("fixtureLink.nextFramePart(1) === ''")
            check(drained as? Bool == true, "Frame was discarded after transferring")
            if path.contains("bar") { try await burst(view) }
            if path.contains("idle"), ReadOnlySources().current()?.isWeType == true {
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                let capture = CaptureCoordinator(sources: ReadOnlySources(), clipboard: TransferPasteboard(board), guardian: ReadOnlyGuard())
                // Match the production host's native heartbeat. WebKit can
                // throttle a page-local timer when the test panel is offscreen.
                let heartbeat = Task { @MainActor in
                    var ticks = 0
                    while !Task.isCancelled {
                        let active = try? await view.evaluateJavaScript("fixtureLink.status(false)?.ready === true") as? Bool
                        guard active == true else { return -1 }
                        ticks += 1
                        try? await Task.sleep(nanoseconds: 120_000_000)
                    }
                    return ticks
                }
                let start = ProcessInfo.processInfo.systemUptime
                let result = await captureImage(view, capture, id: 2)
                heartbeat.cancel()
                let ticks = await heartbeat.value
                check(ticks >= 12, "Native heartbeat keeps the same session ready during the clipboard wait")
                let delta = ProcessInfo.processInfo.systemUptime - start
                let copy = board.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) }
                check(result == CaptureResult(.copied) && delta >= 2.95 && copy?.pixelsWide == 320 && copy?.pixelsHigh == 180,
                      "Actual active WeType readback, real frame, private pasteboard and 3-second wait, no source change")
            }
            let disconnected = try await view.evaluateJavaScript("fixtureLink.disconnect() && !fixtureLink.disconnect()")
            check(disconnected as? Bool == true, "Disconnect can execute only once")
            let expected = path.contains("bar") ? "counters.disconnect === 1 && !counters.fallback" :
                "counters.fallback === 1 && !counters.disconnect"
            let safe = try await view.evaluateJavaScript("!counters.power && " + expected)
            check(safe as? Bool == true, "Normal stop callback, never power-off")
        }
        check(foreground == NSWorkspace.shared.frontmostApplication?.processIdentifier && !window.isKeyWindow,
              "Test panel never takes focus")
    }
}
