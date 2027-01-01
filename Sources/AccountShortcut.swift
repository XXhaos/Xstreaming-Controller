import Foundation

/// Neither the UI nor the recognizer can submit a generic key or a command.
/// Each decision is tied to the current page and one observation.
struct GuideRoute {
    enum Decision: Equatable {
        case move(GuideStep)
        case confirm(Int)
        case wait
        case finish(AccountResult)
    }
    private(set) var last: GuideReading?
    private(set) var sent: GuideStep?
    private(set) var enteredPicker = false
    private(set) var openedNew = false
    private var previousConfirm: GuideReading?
    private var tabs = Set<GuidePage>()
    private var moves = 0
    private var misses = 0

    mutating func decide(_ reading: GuideReading) -> Decision {
        if reading.page == .signIn { return .wait }
        if reading.page == .blocked { return .finish(.blocked) }
        // Never make another input after choosing Add new. Even an error,
        // extra challenge, slow connection or consent prompt belongs to the user.
        if openedNew { return .wait }
        if let last, !reading.changed(from: last) { previousConfirm = nil; return .wait }
        if reading.page == .unknown {
            previousConfirm = nil
            misses += 1
            if last == nil && reading.focus == nil && misses >= 2 { return .move(.guide) }
            return .wait
        }
        if enteredPicker && reading.page != .picker { return .wait }
        if sent == .select && reading.page != .picker { return .wait }
        guard let focus = reading.focus, moves < 56 else { return .finish(.unclear) }
        switch reading.page {
        case .home, .people, .chats, .activity, .capture:
            guard !focus.picker, !tabs.contains(reading.page), tabs.count < 6,
                  last?.page != .profile && last?.page != .picker else { return .wait }
            return .move(.next)
        case .profile, .picker:
            let picker = reading.page == .picker
            guard focus.picker == picker else { return .wait }
            if picker { enteredPicker = true }
            if let row = reading.confirmedRow {
                defer { previousConfirm = reading }
                if let prior = previousConfirm, prior.page == reading.page, let y = prior.confirmedRow,
                   abs(row - y) < 4, !reading.changed(from: prior) { return .confirm(row) }
                return .wait
            }
            previousConfirm = nil
            if let target = reading.target {
                if focus.contains(target) { return .wait }
                if target < focus.top { return .move(.up) }
                if target > focus.bottom { return .move(.down) }
                return .wait
            }
            // A long list can scroll in place. Only step past a full-height
            // profile or a positively identified guest row. Never select it.
            if picker && (focus.bottom-focus.top >= 63 || reading.guest) { return .move(.down) }
            return .wait
        default: return .wait
        }
    }

    mutating func discardObservation() { previousConfirm = nil; misses = 0 }

    mutating func didSend(_ step: GuideStep, from reading: GuideReading) {
        moves += 1
        if step == .next { tabs.insert(reading.page) }
        if step == .select {
            if reading.page == .picker { openedNew = true }
            else { enteredPicker = true }
        }
        sent = step
        last = reading
        previousConfirm = nil
    }
}

enum AccountResult: Equatable {
    case signIn, alreadyOpen, noCode, blocked, uncertain, interrupted, unclear, unavailable, warmingTimeout, unmapped, vision
    var messages: (String, String) {
        switch self {
        case .signIn, .alreadyOpen: return ("已核对登录码，请查看 Xbox 登录页。", "Code verified. Check the Xbox sign-in screen.")
        case .noCode: return ("登录页已出现，未能确认完整代码。请查看主机画面或重试。", "Sign-in is visible, but no code was verified. Check Xbox or retry.")
        case .blocked: return ("主机显示登录限制或错误，请查看 Xbox 提示。", "Xbox reports a restriction or error. Check the console message.")
        case .uncertain: return ("已选择“添加新用户”，未能确认登录页。请查看主机画面。", "Selected Add new. Could not verify the sign-in screen. Check Xbox.")
        case .interrupted: return ("操作已停止，请查看当前主机画面。", "Stopped. Check the current Xbox screen.")
        case .unclear: return ("未能确认菜单或选中项，已停止。请从 Xbox 主页重试。", "Could not verify the menu selection. Try again from Xbox Home.")
        case .unavailable: return ("无法核对当前主机串流。请在已连接的 Xbox 窗口中重试。", "Cannot verify the current console. Try from the connected Xbox window.")
        case .warmingTimeout: return ("主机视频或会话还未就绪，请检查串流画面。", "Console video or session is still unavailable. Check the stream.")
        case .unmapped: return ("请先在原版中映射 Guide、RB、方向键上下和 A。", "Map Guide, RB, Up, Down and A in XStreaming first.")
        case .vision: return ("无法识别 Xbox 画面，已停止。", "Could not read the Xbox screen. Stopped.")
        }
    }
}

@MainActor protocol AccountSession: AnyObject {
    var sessionGeneration: Int { get }
    var info: StreamInfo { get }
    func beginAccount(_ id: Int, _ generation: Int) async -> AccountStart
    func accountFrame(_ id: Int, _ generation: Int) async -> Data?
    func accountValid(_ id: Int, _ generation: Int) async -> Bool
    func accountStep(_ step: GuideStep, _ id: Int, _ generation: Int, row: Int) async -> StepResult
    func endAccount(_ id: Int, _ generation: Int)
}

extension StreamLink: AccountSession {}

@MainActor enum AccountShortcut {
    enum Stage: String { case check, preparing, guide, profile, picker, login }
    static let bindings = ["Nexus", "RightShoulder", "DPadDown", "DPadUp", "A"]
    private static var warmup: Task<Bool, Never>?
    private static var menuWarmup: Task<Bool, Never>?

    // A game only needs the multilingual menu recognizer.
    static func menusReady() async -> Bool {
        if let menuWarmup { return await menuWarmup.value }
        let task = Task.detached(priority: .utility) {
            do { try GuideImage.prepareRecognition(digitsOnly: false); return true } catch { return false }
        }
        menuWarmup = task
        let ready = await task.value
        if !ready { menuWarmup = nil }
        return ready
    }

    static func gameMenusReady() async -> Bool {
        // Vision can serialize requests for different languages. If a prior
        // warm-up is already on the queue, drain it before pressing Guide.
        if let warmup { _ = await warmup.value }
        return await menusReady()
    }

    @discardableResult static func prepare() -> Task<Bool, Never> {
        if let warmup { return warmup }
        let task = Task.detached(priority: .utility) {
            guard await menusReady() else { return false }
            do { try GuideImage.prepareRecognition(digitsOnly: true); return true } catch { return false }
        }
        warmup = task
        return task
    }

    static func read(_ data: Data, _ login: Bool) async -> GuideReading? {
        await Task.detached(priority: .userInitiated) {
            autoreleasepool { try? GuideImage(data)?.read(checkLogin:login) }
        }.value
    }

    static func run(_ link: AccountSession, id: Int, generation: Int,
                    progress: (Stage) -> Void,
                    onCode: (DeviceCode) -> Void,
                    prepareModels: () async -> Bool = { await AccountShortcut.prepare().value },
                    recognize: (Data, Bool) async -> GuideReading? = read,
                    pause: (Int) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0) * 1_000_000) },
                    clock: () -> Double = { ProcessInfo.processInfo.systemUptime }) async -> AccountResult {
        guard link.info.console, link.info.toolsAvailable || link.info.canNavigate,
              generation == link.sessionGeneration, !Task.isCancelled else { return .unavailable }
        guard link.info.canNavigate, bindings.allSatisfy({ link.info.keys[$0]?.isEmpty == false }) else { return .unmapped }
        progress(.check)
        defer { link.endAccount(id,generation) }
        // The input channel can open before the video or the local session
        // record exists. Retry only an explicit, read-only startup response.
        // Never replay a menu action, attach to a different session or wait
        // through a user's cancellation.
        let startDeadline = clock() + 15
        var delay = 100
        startup: while true {
            guard !Task.isCancelled, generation == link.sessionGeneration,
                  link.info.canNavigate else { return .interrupted }
            guard clock() < startDeadline else { return .warmingTimeout }
            switch await link.beginAccount(id,generation) {
            case .ready: break startup
            case .rejected: return .unavailable
            case .waiting:
                await pause(delay)
                delay = min(delay + 60, 450)
            }
        }
        guard !Task.isCancelled, generation == link.sessionGeneration,
              link.info.canNavigate else { return .interrupted }
        progress(.preparing)
        guard await prepareModels() else { warmup = nil; return .vision }
        guard !Task.isCancelled, generation == link.sessionGeneration,
              await link.accountValid(id,generation) else { return .interrupted }
        progress(.guide)
        var route = GuideRoute()
        var consensus = CodeConsensus()
        var sawLogin = false
        let end = clock() + 82
        var until = clock() + 12
        // The Guide and account picker can arrive after several transitional
        // frames. Recheck the full frame periodically without replaying input.
        var fullCheckAt = clock() + 1.2
        while clock() < end && clock() < until {
            guard !Task.isCancelled, link.info.canNavigate,
                  link.sessionGeneration == generation else { return .interrupted }
            guard let bytes = await link.accountFrame(id,generation) else {
                if !(await link.accountValid(id,generation)) { return .interrupted }
                await pause(85)
                continue
            }
            let checkFull = route.openedNew || sawLogin || route.last == nil || clock() >= fullCheckAt
            if checkFull { fullCheckAt = clock() + 1.2 }
            guard let reading = await recognize(bytes, checkFull) else { return .vision }
            guard !Task.isCancelled, generation == link.sessionGeneration, link.info.canNavigate,
                  await link.accountValid(id,generation), !Task.isCancelled,
                  generation == link.sessionGeneration, clock() < end else { return .interrupted }
            // A plain sign-in page is not sufficient. After it appears,
            // permanently switch to observation and wait for two fresh frames
            // showing the same complete code. Never drive the login form.
            if reading.page == .signIn {
                if !sawLogin {
                    sawLogin = true
                    until = min(end, clock() + 14)
                    progress(.login)
                }
                if let code = consensus.accept(reading.code) {
                    onCode(code)
                    return route.openedNew ? .signIn : .alreadyOpen
                }
                await pause(reading.code == nil ? 105 : 38)
                continue
            }
            if sawLogin {
                _ = consensus.accept(nil)
                if reading.page == .blocked { return .blocked }
                if reading.page == .picker || reading.page == .profile { return .interrupted }
                await pause(260)
                continue
            }
            let step: GuideStep, row: Int
            switch route.decide(reading) {
            case .finish(let result): return result
            case .wait:
                await pause(route.openedNew ? 180 : reading.confirmedRow != nil ? 38 : 65)
                continue
            case .move(let move): step = move; row = 0
            case .confirm(let y): step = .select; row = y
            }
            guard clock() < end, clock() < until, !Task.isCancelled else { return .interrupted }
            switch await link.accountStep(step,id,generation,row:row) {
            case .stopped: return .interrupted
            case .refresh:
                route.discardObservation()
                await pause(140)
                continue
            case .sent: break
            }
            route.didSend(step,from:reading)
            progress(route.openedNew ? .login : route.enteredPicker ? .picker : reading.page == .profile ? .profile : .guide)
            let transition = step == .guide || step == .select
            until = min(end, clock() + (route.openedNew ? 27 : transition ? 10 : 4.5))
            fullCheckAt = clock() + 1.2
            // The decoded-frame gate, movement test and last-moment pixel
            // comparison are authoritative. This delay only limits polling.
            await pause(step == .select || step == .guide ? 335 : 135)
        }
        return sawLogin ? .noCode : route.openedNew ? .uncertain : .unclear
    }
}
