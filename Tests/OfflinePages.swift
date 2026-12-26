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

@MainActor final class ReadOnlyGuard: RestorationGuard {
    func prepare(_ id: String) async -> Bool { false }
    func finish(restored: Bool) {}
}

@main @MainActor final class OfflinePages {
    static func check(_ good: Bool, _ name: String) {
        if !good { print("FAIL", name); exit(1) }
        print("PASS", name)
    }
    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let fixture = PageFixture(js: try String(contentsOfFile: "build/offline-page.js", encoding: .utf8))
        let assets = ProcessInfo.processInfo.environment["XSC_TEST_ASSETS"] ?? "build/web"
        let home = try String(contentsOfFile: assets + "/home.js", encoding: .utf8)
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
        for path in ["home/", "stream/?bar", "stream/?idle"] {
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
            if path == "home/" {
                let answer = try await view.evaluateJavaScript(home + "(false)")
                check(answer as? String == "started", "Production home bridge finds the primary React onPress")
                let count = try await view.evaluateJavaScript("counters.starts === 1 && counters.prefs === 0")
                check(count as? Bool == true, "Only the Start stream action runs")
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
            let length = try await view.evaluateJavaScript("fixtureLink.capture()") as? Int ?? 0
            let encoded = try await view.evaluateJavaScript("fixtureLink.nextFramePart()") as? String ?? ""
            let data = Data(base64Encoded: encoded) ?? Data()
            let pixels = NSBitmapImageRep(data: data)
            check(length > 0 && encoded.utf8.count == length && pixels?.pixelsWide == 320 && pixels?.pixelsHigh == 180,
                  "Copied media dimensions independent of the 960×540 window")
            let left = pixels?.colorAt(x: 10, y: 80)?.usingColorSpace(.deviceRGB)
            let right = pixels?.colorAt(x: 310, y: 80)?.usingColorSpace(.deviceRGB)
            check((left?.redComponent ?? 0) > 0.7 && (right?.blueComponent ?? 0) > 0.7 &&
                  (left?.greenComponent ?? 1) < 0.3 && (right?.greenComponent ?? 1) < 0.3,
                  "Red and blue video pixels preserved beneath a solid green UI layer")
            let drained = try await view.evaluateJavaScript("fixtureLink.nextFramePart() === ''")
            check(drained as? Bool == true, "Frame was discarded after transferring")
            if path.contains("idle"), ReadOnlySources().current()?.isWeType == true {
                let board = NSPasteboard.withUniqueName()
                defer { board.releaseGlobally() }
                let capture = CaptureCoordinator(sources: ReadOnlySources(), clipboard: PasteboardImages(board), guardian: ReadOnlyGuard())
                // The production host also renews the heartbeat during the
                // sync wait. No virtual input is held.
                _ = try await view.evaluateJavaScript("window.localTimer = setInterval(() => fixtureLink.status(false), 120); true")
                let start = ProcessInfo.processInfo.systemUptime
                let result = await capture.run(available: { true }) { verified in
                    guard verified(), let size = try? await view.evaluateJavaScript("fixtureLink.capture()") as? Int,
                          var buffer = FrameBuffer(length: size) else { return nil }
                    while !buffer.complete {
                        guard verified(), let part = try? await view.evaluateJavaScript("fixtureLink.nextFramePart()") as? String,
                              buffer.append(part) else { return nil }
                    }
                    return buffer.image
                }
                _ = try await view.evaluateJavaScript("clearInterval(window.localTimer); true")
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
