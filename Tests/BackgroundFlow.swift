// Compile with the fake PrivatePipe from FlowTests. The controller's actual
// application delegate runs, but no real owner socket, app or TIS is used.
import AppKit

final class FloorpLink: @unchecked Sendable {
    enum Operation { case signIn, stop, screenshot, upload, gameQuit, whitelist, logout }
    var progress = [TaskProgress]()
    func report(_ update: TaskProgress) { progress.append(update) }
    func offerProfiles(_ proposal: ProfileReview) -> Bool { false }
    func readProfileChoice(_ proposal: ProfileReview) -> ProfileReview.Choice? { .cancel }
    func profilesFinished(_ result: ProfileResult) { fatalError("Unexpected profile action") }
    enum Failure { case busy, missing, external, launch, selectConsole, cloud, timeout, mapping, connection,
                        interrupted, menu, login, restriction, vision, transfer, restore, video, canceled, disconnect, noStream, gameUnconfirmed, apexBlocked }
    enum GameReply { case closed, noneRunning, apexClosed }
    func gameFinished(_ status:GameReply) {fatalError("Unexpected game action")}
    enum StopReply { case stopped, quit, idle }
    static let request = FloorpLink()
    static var game: FloorpLink?
    static var shot: FloorpLink?
    static var received: [(Data, Bool)] = []
    static func ticketPending(operation: Operation = .signIn) -> Bool {
        operation == .gameQuit ? game?.alive == true : operation == .screenshot ? shot?.alive == true : operation == .signIn && request.alive
    }
    static func take(_ operation: Operation = .signIn) -> FloorpLink? {
        operation == .gameQuit ? game : operation == .screenshot ? shot : operation == .signIn ? request : nil
    }
    static func shareScreenshot(_ png: Data, result: CaptureResult, caller: FloorpLink?) async -> ScreenshotDelivery {
        precondition(result.outcome == .copied && result.restored)
        if let caller {
            precondition(caller === shot && caller.operation == .screenshot && caller.alive)
            caller.alive = false
        }
        received.append((png, caller != nil))
        return .sent
    }
    var operation = Operation.signIn
    var alive = true
    var outputs = 0
    var refusedIdle = false
    func fail(_ reason: Failure) {
        if operation == .gameQuit && reason == .interrupted { alive=false; return }
        if (operation == .screenshot || operation == .gameQuit) && reason == .noStream { refusedIdle = true; alive = false; return }
        print("FAIL background request", reason); exit(1)
    }
    func stopped(_ reply: StopReply) { fatalError("Unexpected disconnect") }
    func deliver(_ code: DeviceCode, result: CaptureResult) {
        precondition(alive && code == DeviceCode("TEST1234") && result.outcome == .copied && result.restored)
        outputs += 1
        alive = false
    }
}

private struct FixtureSources: SourceSwitching {
    func current() -> KeyboardSource? {
        KeyboardSource(id:"test",bundle:"com.tencent.inputmethod.wetype",selectable:true)
    }
    func weType() -> KeyboardSource? { current() }
    func select(_ id: String) -> Bool { fatalError("Unexpected system input change") }
}
@MainActor private final class FixtureGuard: RestorationGuard {
    func prepare(_ id: String) async -> Bool { false }
    func finish(restored: Bool) {}
}

@main @MainActor enum BackgroundFlow {
    static func sample() -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1280,pixelsHigh:720,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)!
        NSColor(calibratedWhite:0.09,alpha:1).setFill()
        NSRect(x:0,y:0,width:1280,height:720).fill()
        func draw(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
            let a: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:size,weight:.medium),
                .foregroundColor:NSColor.white, .kern: size == 31 ? 5 : 0]
            (text as NSString).draw(at: NSPoint(x:x,y:720-y-(text as NSString).size(withAttributes:a).height/2),withAttributes:a)
        }
        draw("Microsoft   XBOX",50,130,20); draw("登录",50,193,41); draw("电子邮件或电话号码",64,272,18)
        draw("www.microsoft.com/link",928,290,23); draw("输入此代码",937,336,18); draw("TEST1234",938,377,31)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.92])!
    }

    static func main() async {
        let ns = NSApplication.shared
        ns.setActivationPolicy(.accessory)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let queue = CaptureCoordinator(sources:FixtureSources(),clipboard:TransferPasteboard(board),guardian:FixtureGuard())
        let controller = ControllerApp(transfers:queue)
        let login = sample()
        controller.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
        defer { controller.applicationWillTerminate(Notification(name:NSApplication.willTerminateNotification)) }
        // Include cold Vision model loading on slower machines.
        let end = ProcessInfo.processInfo.systemUptime + 90
        var switchedDuringTransfer = false
        var sawIndicator = false
        var lastPhase = ""
        while FloorpLink.request.outputs == 0 && ProcessInfo.processInfo.systemUptime < end {
            try? await Task.sleep(nanoseconds:40_000_000)
            let phase = controller.link?.info.phase ?? "awaiting fixture"
            if phase != lastPhase { print("Simulated player:",phase); fflush(stdout); lastPhase = phase }
            guard let link = controller.link else { continue }
            let pipe = link.pipe
            if pipe.loginImage == nil { pipe.loginImage = login }
            if pipe.starts == 1 { pipe.route = "stream" }
            let menu = NSMenu()
            controller.menuNeedsUpdate(menu)
            if menu.items.first?.title == "停止获取登录码" || menu.items.first?.title == "Stop sign-in request" { sawIndicator = true }
            if queue.syncingCode { switchedDuringTransfer = true }
            controller.activeChanged()
            precondition(!link.foreground && !controller.panel.isVisible && !controller.panel.showingCode)
        }
        guard let pipe = controller.link?.pipe, pipe.starts == 1, pipe.images == 2, pipe.manualPresses == 0,
              sawIndicator, switchedDuringTransfer, FloorpLink.request.outputs == 1,
              board.string(forType:.string) == "TEST1234" else {
            print("FAIL isolated background flow", lastPhase,
                  controller.link?.pipe.starts ?? -1, controller.link?.pipe.images ?? -1,
                  sawIndicator, switchedDuringTransfer, FloorpLink.request.outputs)
            exit(1)
        }
        print("PASS AppKit owner request, background start, two Vision frames, focus changes during transfer, one local reply")

        // Exercise the toolbar path separately. The simulated player alone
        // qualifies for foreground status, without activating any real app.
        // The panel is transparent during this one test message.
        guard let link = controller.link else { fatalError("Lost fixture") }
        controller.panel.alphaValue = 0
        pipe.installation.active = true
        let toolbarDeadline = ProcessInfo.processInfo.systemUptime + 5
        while !controller.panel.isVisible && ProcessInfo.processInfo.systemUptime < toolbarDeadline {
            try? await Task.sleep(nanoseconds:25_000_000)
        }
        precondition(link.foreground && controller.panel.isVisible && link.info.ready)
        board.clearContents()
        controller.padPage.message?("addAccount", 0)
        pipe.installation.active = false
        controller.activeChanged()
        let manualDeadline = ProcessInfo.processInfo.systemUptime + 24
        var copiedWhileInactive = false
        while ProcessInfo.processInfo.systemUptime < manualDeadline {
            try? await Task.sleep(nanoseconds:40_000_000)
            precondition(!link.foreground && !controller.panel.isVisible && !controller.panel.showingCode)
            if queue.syncingCode { copiedWhileInactive = true }
            if copiedWhileInactive && !queue.busy { break }
        }
        precondition(copiedWhileInactive && !queue.busy && pipe.images == 4 && pipe.starts == 1 &&
                     pipe.manualPresses == 0 && FloorpLink.request.outputs == 1 &&
                     board.string(forType:.string) == "TEST1234")
        print("PASS Toolbar request followed by immediate blur, two more Vision frames, local clipboard only")

        // A stop from the status menu must retire this specific operation
        // before the first asynchronous frame can be requested.
        pipe.installation.active = true
        let cancelDeadline = ProcessInfo.processInfo.systemUptime + 5
        while !controller.panel.isVisible && ProcessInfo.processInfo.systemUptime < cancelDeadline {
            try? await Task.sleep(nanoseconds:25_000_000)
        }
        precondition(link.foreground && controller.panel.isVisible)
        board.clearContents()
        controller.padPage.message?("addAccount", 1)
        pipe.installation.active = false
        controller.activeChanged()
        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)
        guard let stop = menu.items.first, let action = stop.action,
              stop.title == "停止获取登录码" || stop.title == "Stop sign-in request" else {
            fatalError("Missing menu cancellation")
        }
        precondition(NSApp.sendAction(action, to:stop.target, from:stop))
        try? await Task.sleep(nanoseconds:400_000_000)
        controller.menuNeedsUpdate(menu)
        precondition(!menu.items.contains(where: { $0.action == action }) && pipe.images == 4 &&
                     !queue.busy && board.string(forType:.string) == nil && FloorpLink.request.outputs == 1)
        print("PASS Menu cancellation after blur prevents further reads, copies or replies")
        let bitmap = NSBitmapImageRep(data:login)!
        let png = bitmap.representation(using:.png,properties:[:])!
        pipe.bytes = png
        func requestShot() -> FloorpLink {
            let caller = FloorpLink()
            caller.operation = .screenshot
            FloorpLink.shot = caller
            controller.checkInstallation()
            return caller
        }
        func waitUntil(_ done: () -> Bool) async {
            let end = ProcessInfo.processInfo.systemUptime + 12
            while !done() && ProcessInfo.processInfo.systemUptime < end {
                try? await Task.sleep(nanoseconds:30_000_000)
            }
            precondition(done())
        }
        let priorActions = pipe.accountCalls
        let remote = requestShot()
        await waitUntil { FloorpLink.received.count == 1 }
        precondition(!remote.alive && !remote.refusedIdle && pipe.ownerCaptures == 1 &&
                     FloorpLink.received[0].1 && FloorpLink.received[0].0 == png &&
                     board.data(forType:.png) == png && pipe.accountCalls == priorActions && !link.foreground)
        print("PASS one hidden stream frame goes to both the isolated pasteboard and the owner request")
        pipe.installation.active = true
        await waitUntil { controller.panel.isVisible && link.info.ready }
        board.clearContents()
        controller.padPage.message?("capture",2)
        await waitUntil { FloorpLink.received.count == 2 }
        precondition(!FloorpLink.received[1].1 && FloorpLink.received[1].0 == png &&
                     board.data(forType:.png) == png && pipe.captures == 2 && pipe.ownerCaptures == 1 &&
                     pipe.accountCalls == priorActions && pipe.manualPresses == 0 && pipe.starts == 1)
        print("PASS manual capture transfers the same PNG without an owner command or navigation")
        func requestGameQuit() -> FloorpLink {
            let caller = FloorpLink()
            caller.operation = .gameQuit
            FloorpLink.game = caller
            controller.checkInstallation()
            return caller
        }
        // A request with the original in the background must be cancelable
        // without taking focus or falling through to the /stop command.
        pipe.installation.active = false
        controller.activeChanged()
        await waitUntil { !link.foreground && !controller.panel.isVisible }
        let game = requestGameQuit()
        await waitUntil { pipe.gameStarts == 1 }
        precondition(game.progress == [.findingGame])
        print("PASS the active game task reports progress before cancellation")
        let gameMenu = NSMenu()
        controller.menuNeedsUpdate(gameMenu)
        guard let cancel = gameMenu.items.first, let cancelAction = cancel.action,
              cancel.title == "停止退出游戏操作" || cancel.title == "Cancel game navigation" else {
            fatalError("Missing game cancellation")
        }
        precondition(NSApp.sendAction(cancelAction, to:cancel.target, from:cancel))
        await waitUntil { !game.alive }
        precondition(!game.refusedIdle && pipe.exits == 0 && pipe.starts == 1 && pipe.gameSteps == 0)
        print("PASS one background quit request cancels separately without launching or disconnecting")
        let before = board.changeCount
        pipe.route = "home"; pipe.playback = false
        await waitUntil { link.info.phase == "waiting" }
        let home = requestShot()
        await waitUntil { !home.alive }
        precondition(home.refusedIdle && pipe.starts == 1 && pipe.captures == 2 && board.changeCount == before)
        let gameHome = requestGameQuit()
        await waitUntil { !gameHome.alive }
        precondition(gameHome.progress.isEmpty && gameHome.refusedIdle && pipe.gameStarts == 1 && pipe.exits == 0)
        pipe.onExit?()
        let gameIdle = requestGameQuit()
        await waitUntil { !gameIdle.alive }
        precondition(gameIdle.refusedIdle && controller.link == nil && pipe.gameStarts == 1 && pipe.gameSteps == 0)
        print("PASS quit on an idle or closed player never starts video or sends an input")
        let idle = requestShot()
        await waitUntil { !idle.alive }
        precondition(idle.refusedIdle && controller.link == nil && pipe.starts == 1 &&
                     board.changeCount == before && FloorpLink.received.count == 2)
        print("PASS neither an idle player nor a closed one is started by the screenshot command")
    }
}
