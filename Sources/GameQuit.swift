import Foundation

enum GameQuitResult: Equatable {
    case quit, noGame, noStream, mapping, menu, interrupted, unconfirmed, apexBlocked, apexClosed
    var messages: (String, String) {
        switch self {
        case .apexBlocked: return ("未确认 Apex 已登出，已保留游戏。请先回到大厅或标题页。", "Could not verify Apex sign-out. Return to the lobby or title screen and try again.")
        case .apexClosed: return ("已确认 Apex 在登录前页面，游戏已退出，串流已保留。","Apex sign-out verified. Game closed. Streaming continues.")
        case .quit: return ("游戏已退出，串流已保留。", "Game closed. Streaming continues.")
        case .noGame: return ("未发现可退出的运行中游戏。", "No running game with a Quit option was found.")
        case .noStream: return ("需要已连接的 Xbox 主机串流。", "An active Xbox console stream is required.")
        case .mapping: return ("请在原版中映射 Guide、Menu、方向键上下、A 和 B。Apex 大厅还需要 View。", "Map Guide, Menu, Up, Down, A and B in XStreaming. The Apex lobby also needs View.")
        case .menu: return ("无法核对游戏和退出菜单，已停止。", "Could not verify the game and Quit option. Stopped.")
        case .interrupted: return ("已停止退出游戏操作。", "Game navigation stopped.")
        case .unconfirmed: return ("已尝试退出，无法确认结果。请查看主机画面。", "Quit was attempted. Check the console for the result.")
        }
    }
}

/// No launcher, code reader, clipboard or disconnect capability.
@MainActor protocol GameQuitSession: AnyObject {
    var sessionGeneration: Int { get }
    var info: StreamInfo { get }
    func beginApex(_ id:Int, _ generation:Int) async -> Bool
    func apexStep(_ step:ApexStep, _ id:Int, _ generation:Int, row:Int) async -> StepResult
    func beginGameQuit(_ id: Int, _ generation: Int) async -> Bool
    func accountFrame(_ id: Int, _ generation: Int) async -> Data?
    func accountValid(_ id: Int, _ generation: Int) async -> Bool
    func gameStep(_ step: GameStep, _ id: Int, _ generation: Int, row: Int) async -> StepResult
    func endAccount(_ id: Int, _ generation: Int)
}
extension StreamLink: GameQuitSession {}

struct GameQuitRoute {
    enum Decision: Equatable {
        case wait
        case send(GameStep, Int)
        case prepareApex(GameOptions)
        case finish(GameQuitResult)
    }
    private let afterApex: Bool
    init(afterApex:Bool=false) {
        self.afterApex=afterApex
        if afterApex {opened=true;last = .guide}
    }
    private var before: GameScreen?
    private var previous: GameScreen?
    private var stable = 0
    private var opened = false
    private var reopened = false
    private var recovered = false
    private var inspecting: GameTile?
    private var checked = [GameTile]()
    private var dismissed = false
    private var proven: GameQuitResult?
    private(set) var submitted: GameTile?
    private(set) var last: GameStep?
    private(set) var presses = 0
    var failure: GameQuitResult { proven ?? (submitted == nil ? (afterApex ? .apexBlocked : .menu) : .unconfirmed) }
    var interrupted: GameQuitResult { proven ?? (submitted == nil ? .interrupted : .unconfirmed) }

    private func candidate(_ guide: GameGuide) -> GameTile? {
        if let submitted {
            let matches = guide.tiles.filter { GameTile.matches($0.title, submitted.title) }
            return matches.count == 1 ? matches[0] : nil
        }
        if afterApex {
            let matches = guide.tiles.filter { GameTile.isApex($0.title) }
            return matches.count == 1 ? matches[0] : nil
        }
        return guide.tiles.first { tile in
            !checked.contains { abs($0.row - tile.row) < 12 && GameTile.matches($0.title, tile.title) }
        }
    }

    private func consistent(_ a: GameScreen, _ b: GameScreen) -> Bool {
        switch (a, b) {
        case (.outside, .outside): return true
        case (.tab(let p, let x), .tab(let q, let y)): return p == q && abs(x - y) < 6
        case (.guide(let x), .guide(let y)):
            return x.agrees(with: y, target: candidate(x), otherTarget: candidate(y))
        case (.options(let x), .options(let y)):
            return abs(x.row - y.row) <= 5 && x.title == y.title && x.inactive == y.inactive && x.application == y.application
                && abs((x.quit ?? 0) - (y.quit ?? 0)) <= 4 && x.onQuit == y.onQuit
        default: return false
        }
    }

    mutating func refresh() {
        previous = nil
        stable = 0
    }

    mutating func decide(_ screen: GameScreen) -> Decision {
        guard presses < 48 else { return .finish(failure) }
        let agrees = previous.map { consistent($0, screen) } ?? false
        previous = screen
        stable = agrees ? stable + 1 : 1
        guard stable >= 2 else { return .wait }
        // Once a press was sent, stale video is only observed. No replay.
        if let before, consistent(before, screen) { return .wait }
        if dismissed { return screen == .outside ? .finish(failure) : .wait }
        switch screen {
        case .uncertain: return .wait
        case .tab(let page, let row):
            guard last == nil, page.canDismissForGames else { return .wait }
            return .send(.closeInitialTab, row)
        case .outside:
            guard stable >= 3 else { return .wait }
            if (last == nil || last == .closeInitialTab) && !opened { return .send(.guide, 0) }
            if submitted != nil && last == .quit && !reopened { return .send(.guide, 0) }
            // Apex can dismiss Guide itself when its welcome screen appears.
            // The caller must also verify the live title and two in-game
            // frames. A timeout, a missed button or a blank frame is not proof.
            if !recovered, !afterApex, submitted == nil, checked.isEmpty,
               last == .up || last == .down, case .guide(let old) = before,
               old.tiles.filter({ GameTile.isApex($0.title) }).count == 1 {
                return .send(.recoverGuide, 0)
            }
            return .wait
        case .guide(let guide):
            guard inspecting == nil else { return .wait }
            if last == .closeInitialOptions, case .options(let initial) = before {
                guard let selected = guide.selected, GameTile.matches(selected.title, initial.title)
                else { return .wait }
            }
            if let proven {
                if opened || submitted != nil { return .send(.dismiss, guide.row) }
                return .finish(proven)
            }
            // Each move must cause exactly one plausible focus transition.
            if case .guide(let old) = before, last == .up || last == .down {
                let delta = (guide.row - old.row) * (last == .up ? -1 : 1)
                if abs(delta) < 14 { return .wait }
                guard (52...114).contains(delta) else { return .finish(failure) }
            }
            if last == .back, let checkedTile = checked.last {
                guard let current = guide.selected,
                    GameTile.matches(current.title, checkedTile.title)
                else { return .wait }
            }
            guard let target = candidate(guide) else {
                guard submitted == nil, !afterApex, !guide.tiles.isEmpty else { return .wait }
                proven = .noGame
                return opened ? .send(.dismiss, guide.row) : .finish(.noGame)
            }
            if abs(target.row - guide.row) > 12 { return .send(target.row > guide.row ? .down : .up, guide.row) }
            guard let selected = guide.selected, selected == target else { return .wait }
            return .send(.menu, guide.row)
        case .options(let options):
            if last == nil && options.isVerifiedMenu { return .send(.closeInitialOptions, options.row) }
            guard let tile = inspecting else { return .wait }
            guard GameTile.matches(options.title, tile.title) else { return .wait }
            if last == .optionDown || last == .optionUp, case .options(let old) = before {
                let delta = (options.row - old.row) * (last == .optionUp ? -1 : 1)
                if abs(delta) < 12 { return .wait }
                guard (39...70).contains(delta) else { return .finish(failure) }
            }
            if afterApex && (!GameTile.isApex(options.title) || options.application || (options.inactive && submitted == nil)) {return .finish(failure)}
            if options.application {
                guard submitted == nil, last == .menu else { return .finish(failure) }
                return .send(.back, options.row)
            }
            if options.inactive && options.quit == nil {
                guard last == .menu else { return .finish(failure) }
                if let submitted {
                    guard GameTile.matches(options.title, submitted.title) else { return .finish(.unconfirmed) }
                    proven = afterApex ? .apexClosed : .quit
                }
                return .send(.back, options.row)
            }
            guard submitted == nil, let target = options.quit, !options.inactive else { return .wait }
            if GameTile.isApex(options.title) && !afterApex { return .prepareApex(options) }
            if options.onQuit { return .send(.quit, options.row) }
            return .send(target > options.row ? .optionDown : .optionUp, options.row)
        }
    }

    mutating func sent(_ step: GameStep, from screen: GameScreen) {
        presses += 1
        last = step
        before = screen
        refresh()
        switch step {
        case .guide: if submitted == nil { opened = true } else { reopened = true }
        case .recoverGuide: recovered = true; opened = true
        case .menu: if case .guide(let guide) = screen { inspecting = guide.selected }
        case .quit:
            submitted = inspecting
            inspecting = nil
        case .back:
            if let tile = inspecting { checked.append(tile) }
            inspecting = nil
        case .dismiss: dismissed = true
        default: break
        }
    }
}

@MainActor enum GameQuit {
    static let bindings = ["Nexus", "Menu", "DPadDown", "DPadUp", "A", "B"]
    static func read(_ data: Data) async -> GameScreen? {
        await Task.detached(priority: .userInitiated) {
            autoreleasepool { try? GuideImage(data)?.gameScreen() }
        }.value
    }
    static func run(
        _ link: GameQuitSession, id: Int, generation: Int,
        permitted: @escaping () -> Bool,
        progress: (Bool) -> Void,
        apexProgress: (Bool) -> Void = { _ in },
        apexRecognize: @escaping (Data,Bool) async -> ApexScreen? = ApexNavigator.read,
        recognize: (Data) async -> GameScreen? = read,
        pause: @escaping (Int) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0) * 1_000_000) },
        clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) async -> GameQuitResult {
        guard link.info.console, generation == link.sessionGeneration, link.info.canNavigate else { return .noStream }
        guard bindings.allSatisfy({ link.info.keys[$0]?.isEmpty == false }) else { return .mapping }
        func current() -> Bool {
            !Task.isCancelled && permitted() && link.info.canNavigate && link.sessionGeneration == generation
        }
        guard current() else { return .interrupted }
        defer { link.endAccount(id, generation) }
        guard await link.beginGameQuit(id, generation) else { return .noStream }
        var route = GameQuitRoute()
        var previousInterruption: ApexScreen?
        let hardLimit = clock() + 155
        var limit = clock() + 64
        var until = clock() + 11
        while clock() < until && clock() < limit {
            guard current() else { return route.interrupted }
            guard let frame = await link.accountFrame(id, generation) else {
                guard await link.accountValid(id, generation) else { return route.interrupted }
                await pause(75)
                continue
            }
            guard let screen = await recognize(frame) else { return route.failure }
            guard current(), await link.accountValid(id, generation), current() else { return route.interrupted }
            guard clock() < until, clock() < limit else { return route.failure }
            let decision = route.decide(screen)
            if decision != .send(.recoverGuide, 0) { previousInterruption = nil }
            switch decision {
            case .prepareApex(let options):
                guard current(),link.info.activeGame != .other else{return .apexBlocked}
                apexProgress(true)
                let nav=ApexNavigator(link,id:id,generation:generation,permitted:permitted,clock:clock,pause:pause,recognize:apexRecognize)
                guard await nav.signOut(from:options), current() else {
                    return nav.needsView ? .mapping : .apexBlocked
                }
                apexProgress(false)
                route=GameQuitRoute(afterApex:true)
                until=clock()+13
                limit=min(hardLimit,clock()+52)
            case .finish(let result): return result
            case .wait: await pause(screen == .outside ? 130 : 62)
            case .send(let step, let row):
                guard current() else { return route.interrupted }
                if step == .recoverGuide {
                    guard link.info.activeGame == .apex,
                          let page = await apexRecognize(frame, true), page.signedOut else {
                        previousInterruption = nil
                        await pause(130)
                        continue
                    }
                    guard previousInterruption == page else {
                        previousInterruption = page
                        await pause(130)
                        continue
                    }
                    previousInterruption = nil
                    guard current(), await link.accountValid(id, generation), current(),
                          link.info.activeGame == .apex, clock() < until, clock() < limit else { return route.interrupted }
                }
                if step == .quit && link.info.activeGame == .apex {
                    guard case .options(let opt)=screen,GameTile.isApex(opt.title) else{return .apexBlocked}
                }
                switch await link.gameStep(step, id, generation, row: row) {
                case .refresh:
                    route.refresh()
                    await pause(100)
                case .stopped: return step == .quit ? .unconfirmed : route.interrupted
                case .sent:
                    route.sent(step, from: screen)
                    if step == .quit { progress(true) }
                    until = clock() + ([.quit, .guide, .recoverGuide].contains(step) ? 10 : 5.5)
                    let panel: [GameStep] = [.guide, .recoverGuide, .menu, .closeInitialTab, .closeInitialOptions]
                    await pause(step == .quit ? 1350 : panel.contains(step) ? 390 : 220)
                }
            }
        }
        return route.failure
    }
}
