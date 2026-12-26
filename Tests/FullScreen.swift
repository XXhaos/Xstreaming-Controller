import AppKit
import WebKit

typealias JSONObject = [String: Any]

// A separate, local AppKit process lends a full-screen Space to the test.
// No player, private pipe, live account, game or network is used.
@main
final class SpaceCheck: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow?
    var panel: GamepadPanel?
    var host: Process?
    var reply: Pipe?
    var finished = false
    var fullScreen = false
    let isHost = CommandLine.arguments.contains("--local-host")

    static func main() {
        let app = NSApplication.shared
        let delegate = SpaceCheck()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline:.now() + 14) { [weak self] in self?.finish(3) }
        if isHost { startHost() } else { startController() }
    }

    private func startHost() {
        let w = NSWindow(contentRect:NSRect(x:0,y:0,width:840,height:510),
            styleMask:[.titled,.resizable,.closable], backing:.buffered, defer:false)
        window = w
        w.title = "XStreaming Controller · Offline display test"
        w.backgroundColor = NSColor(srgbRed:0.09, green:0.15, blue:0.17, alpha:1)
        let label = NSTextField(labelWithString:"全屏显示测试  ·  本地离线窗口")
        label.textColor = .white
        label.font = .systemFont(ofSize:19,weight:.medium)
        label.sizeToFit()
        label.frame.origin = CGPoint(x:(840-label.frame.width)/2,y:245)
        label.autoresizingMask = [.minXMargin,.maxXMargin,.minYMargin,.maxYMargin]
        w.contentView?.addSubview(label)
        w.collectionBehavior = [.fullScreenPrimary]
        w.delegate = self
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.6) {
            if !w.styleMask.contains(.fullScreen) { w.toggleFullScreen(nil) }
            else { self.signal() }
        }
    }

    func windowDidEnterFullScreen(_ notification: Notification) { signal() }
    private func signal() {
        guard !fullScreen else { return }
        fullScreen = true
        FileHandle.standardOutput.write(Data([1]))
        DispatchQueue.main.asyncAfter(deadline:.now()+5) { self.finish(0) }
    }

    private func startController() {
        let content = NSView(frame:NSRect(x:0,y:0,width:480,height:320))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.08).cgColor
        let button = NSButton(title:"A",target:nil,action:nil)
        button.frame = NSRect(x:50,y:45,width:78,height:58)
        content.addSubview(button)
        panel = GamepadPanel(content:content)
        let process = Process()
        host = process
        let report = Pipe()
        reply = report
        process.standardOutput = report
        process.executableURL = URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL
        process.arguments = ["--local-host"]
        report.fileHandleForReading.readabilityHandler = { [weak self] file in
            let bytes = file.availableData
            file.readabilityHandler = nil
            if bytes.first == 1 {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.4) { self?.showOverlay() }
            }
        }
        do { try process.run() }
        catch { print("Local test host failed to launch"); finish(2) }
    }

    private func showOverlay() {
        guard let screen = NSScreen.main, let panel else { finish(4);return }
        panel.present(in:screen.frame)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.75) { self.inspect() }
    }

    private func inspect() {
        guard let panel, let host, host.isRunning else { finish(5);return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == host.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [JSONObject] ?? []
        let a = windows.firstIndex { $0[kCGWindowNumber as String] as? Int == panel.windowNumber }
        let b = windows.firstIndex {
            guard let pid = $0[kCGWindowOwnerPID as String] as? Int32, pid == host.processIdentifier,
                  let rect = $0[kCGWindowBounds as String] as? [String:Double] else { return false }
            return (rect["Height"] ?? 0) > 400
        }
        let ordered = (a ?? Int.max) < (b ?? -1)
        let visible = panel.isOnActiveSpace && panel.occlusionState.contains(.visible) && panel.isVisible
        let doesNotActivate = !panel.isMainWindow && !panel.isKeyWindow && front
        let frameMatches = panel.frame.equalTo(NSScreen.main?.frame ?? .zero)
        print("Offline native full-screen check: visible=\(visible) inFront=\(ordered) focusPreserved=\(doesNotActivate) screenBounds=\(frameMatches)")
        panel.dismiss()
        finish(visible && ordered && doesNotActivate && frameMatches ? 0 : 1)
    }

    private func finish(_ status: Int32) {
        guard !finished else { return }
        finished = true
        panel?.dismiss()
        if let host, host.isRunning {
            host.terminate()
            host.waitUntilExit()
        }
        fflush(stdout)
        exit(status)
    }
}
