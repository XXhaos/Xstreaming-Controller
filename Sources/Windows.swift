import AppKit
import WebKit

final class ControllerWebView: WKWebView {
    var isOverlay = false
    override var acceptsFirstResponder: Bool { !isOverlay && super.acceptsFirstResponder }
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

final class LocalView: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let view: ControllerWebView
    let overlay: Bool
    private let page: URL
    var message: ((String, Any?) -> Void)?
    var recovered: (() -> Void)?
    var ready = false

    init(overlay: Bool) {
        self.overlay = overlay
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let resource = Bundle.main.resourceURL!.appendingPathComponent("index.html")
        page = resource
        view = ControllerWebView(frame: .zero, configuration: config)
        super.init()
        view.isOverlay = overlay
        view.navigationDelegate = self
        view.underPageBackgroundColor = .clear
        view.setValue(false, forKey: "drawsBackground")
        view.allowsMagnification = false
        view.allowsBackForwardNavigationGestures = false
        view.configuration.userContentController.add(self, name: "controller")
    }

    func load() {
        ready = false
        let url = overlay ? URL(string: page.absoluteString + "#overlay")! : page
        view.loadFileURL(url, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView === view,
              let url = message.frameInfo.request.url, url.isFileURL, url.path == page.path,
              let body = message.body as? JSONObject, let type = body["type"] as? String else { return }
        if type == "ready" { ready = true }
        self.message?(type, body["value"])
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        decisionHandler(url?.isFileURL == true && url?.path == page.path && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        recovered?()
        load()
    }

    func update(_ model: JSONObject) {
        guard ready else { return }
        view.callAsyncJavaScript("window.controllerUpdate(model)", arguments: ["model": model], in: nil, in: .page) { _ in }
    }

    func reset() {
        if ready { view.evaluateJavaScript("window.controllerReset()") }
    }
}

/// This read-only result lives in the nonactivating AppKit panel. It is
/// never serialized to a page model, script message, menu or notification.
private final class LoginBadge: NSView {
    private let digits = NSTextField(labelWithString: "")
    let status = NSTextField(wrappingLabelWithString: "")
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(code: DeviceCode, caption: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.backgroundColor = NSColor(srgbRed: 0.05, green: 0.10, blue: 0.10, alpha: 0.96).cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(0.21).cgColor
        layer?.borderWidth = 1
        let label = NSTextField(labelWithString: caption)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .init(white: 0.92, alpha: 1)
        digits.font = .monospacedSystemFont(ofSize: 28, weight: .semibold)
        digits.textColor = .init(srgbRed: 0.67, green: 1, blue: 0.77, alpha: 1)
        digits.stringValue = code.value
        status.font = .systemFont(ofSize: 12)
        status.textColor = .init(white: 0.84, alpha: 1)
        status.preferredMaxLayoutWidth = 242
        for field in [label, digits, status] {
            field.isSelectable = false
            field.alignment = .center
            field.translatesAutoresizingMaskIntoConstraints = false
            addSubview(field)
            field.centerXAnchor.constraint(equalTo: centerXAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            digits.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 2),
            status.topAnchor.constraint(equalTo: digits.bottomAnchor, constant: 2),
            status.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            status.widthAnchor.constraint(equalTo: widthAnchor, constant: -20)
        ])
    }
    required init?(coder: NSCoder) { nil }
    func clear() { digits.stringValue = ""; removeFromSuperview() }
}

/// The panel never takes the keyboard or activates Controller. Ignore clicks
/// outside the visible hit regions; hold capture until a drag really ends.
final class GamepadPanel: NSPanel {
    private var badge: LoginBadge?
    private var expiration: Timer?
    var showingCode: Bool { badge != nil }
    var codeCleared: (() -> Void)?

    func showCode(_ code: DeviceCode, caption: String, status: String, duration: TimeInterval = 45) {
        clearCode()
        guard isVisible, let contentView, contentView.bounds.width >= 202 else { return }
        let card = LoginBadge(code: code, caption: caption)
        card.status.stringValue = status
        badge = card
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 48),
            card.widthAnchor.constraint(equalToConstant: min(262, contentView.bounds.width - 10)),
            card.centerXAnchor.constraint(equalTo: contentView.centerXAnchor)
        ])
        let timer = Timer(timeInterval: min(45, duration), repeats: false) { [weak self, weak card] _ in
            Task { @MainActor in
                guard let self, self.badge === card else { return }
                self.clearCode()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        expiration = timer
    }

    func codeStatus(_ message: String) { badge?.status.stringValue = message }

    func clearCode() {
        guard let badge else { return }
        expiration?.invalidate()
        expiration = nil
        badge.clear()
        self.badge = nil
        codeCleared?()
    }

    private var regions: [CGRect] = []
    private var hover: Timer?
    private var dragging = false
    private var lastMouseActivity: TimeInterval = 0
    private var sawPressedButton = false
    var mouseBegan: (() -> Void)?
    var mouseEnded: (() -> Void)?
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }

    init(content: NSView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 960, height: 540),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
        level = .floating
        // The full-screen owner is a different process. Joining that Space
        // alone does not opt a window into another app's Stage Manager set.
        collectionBehavior = [.canJoinAllApplications, .canJoinAllSpaces,
                              .fullScreenAuxiliary, .ignoresCycle, .stationary]
        contentView = content
    }

    func receive(_ values: Any?) {
        guard let boxes = values as? [[Double]], boxes.count < 64 else { return }
        regions = boxes.compactMap { b in
            guard b.count == 4, b.allSatisfy({ $0.isFinite }), b[2] > 0, b[3] > 0, b[2] < 900, b[3] < 550 else { return nil }
            return CGRect(x: b[0], y: b[1], width: b[2], height: b[3])
        }
        updateHover()
    }

    private func updateHover() {
        guard isVisible else { return }
        if dragging {
            // AppKit can deliver a local trackpad click before the hardware
            // button mask changes. Never cut a live drag short on that sample.
            let hardwareDown = NSEvent.pressedMouseButtons & 3 != 0
            if hardwareDown { sawPressedButton = true }
            let stale = ProcessInfo.processInfo.systemUptime - lastMouseActivity > 0.45
            if !hardwareDown && (sawPressedButton || stale) {
                dragging = false
                mouseEnded?()
            }
        }
        guard !dragging else { return }
        let local = convertPoint(fromScreen: NSEvent.mouseLocation)
        let point = CGPoint(x: local.x, y: frame.height - local.y)
        let passThrough = !regions.contains { $0.contains(point) }
        if ignoresMouseEvents != passThrough { ignoresMouseEvents = passThrough }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            dragging = true
            sawPressedButton = NSEvent.pressedMouseButtons & 3 != 0
            mouseBegan?()
        }
        if dragging { lastMouseActivity = ProcessInfo.processInfo.systemUptime }
        super.sendEvent(event)
        if event.type == .leftMouseUp || event.type == .rightMouseUp {
            dragging = false
            mouseEnded?()
            updateHover()
        }
    }

    func present(in frame: CGRect) {
        if !self.frame.equalTo(frame) { setFrame(frame, display: true) }
        if !isVisible {
            orderFrontRegardless()
            updateHover()
            let timer = Timer(timeInterval: 1.0 / 90, repeats: true) { [weak self] _ in self?.updateHover() }
            RunLoop.main.add(timer, forMode: .common)
            hover = timer
        }
    }

    func dismiss() {
        clearCode()
        hover?.invalidate()
        hover = nil
        dragging = false
        ignoresMouseEvents = true
        if isVisible { orderOut(nil) }
    }
}
