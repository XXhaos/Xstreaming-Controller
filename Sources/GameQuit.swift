import Foundation

enum GameQuitResult: Equatable {
    case quit, noGame, noStream, mapping, menu, interrupted, unconfirmed
    var messages: (String, String) {
        switch self {
        case .quit: return ("游戏已退出，串流已保留。", "Game closed. Streaming continues.")
        case .noGame: return ("未发现可退出的运行中游戏。", "No running game with a Quit option was found.")
        case .noStream: return ("需要已连接的 Xbox 主机串流。", "An active Xbox console stream is required.")
        case .mapping: return ("请在原版中映射 Guide、Menu、方向键上下、A 和 B。", "Map Guide, Menu, Up, Down, A and B in XStreaming.")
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
        case finish(GameQuitResult)
    }
    private var before: GameScreen?
    private var previous: GameScreen?
    private var stable = 0
    private var opened = false
    private var reopened = false
    private var inspecting: GameTile?
    private var checked = [GameTile]()
    private var dismissed = false
    private var proven: GameQuitResult?
    private(set) var submitted: GameTile?
    private(set) var last: GameStep?
    private(set) var presses = 0
    var failure: GameQuitResult { proven ?? (submitted == nil ? .menu : .unconfirmed) }
    var interrupted: GameQuitResult { proven ?? (submitted == nil ? .interrupted : .unconfirmed) }

    private func consistent(_ a: GameScreen, _ b: GameScreen) -> Bool {
        switch (a, b) {
        case (.outside, .outside): return true
        case (.guide(let x), .guide(let y)):
            return abs(x.row - y.row) <= 6 && x.tiles.count == y.tiles.count
                && zip(x.tiles, y.tiles).allSatisfy { abs($0.row - $1.row) < 8 && GameTile.matches($0.title, $1.title) }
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
        case .outside:
            guard stable >= 3 else { return .wait }
            if last == nil && !opened { return .send(.guide, 0) }
            if submitted != nil && last == .quit && !reopened { return .send(.guide, 0) }
            return .wait
        case .guide(let guide):
            guard inspecting == nil else { return .wait }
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
            let target: GameTile
            if let submitted {
                let same = guide.tiles.filter { GameTile.matches($0.title, submitted.title) }
                guard same.count == 1, let tile = same.first else { return .wait }
                target = tile
            } else {
                guard !guide.tiles.isEmpty else { return .wait }
                guard
                    let tile = guide.tiles.first(where: { candidate in
                        !checked.contains {
                            abs($0.row - candidate.row) < 12 && GameTile.matches($0.title, candidate.title)
                        }
                    })
                else {
                    proven = .noGame
                    return opened ? .send(.dismiss, guide.row) : .finish(.noGame)
                }
                target = tile
            }
            if abs(target.row - guide.row) > 12 { return .send(target.row > guide.row ? .down : .up, guide.row) }
            guard let selected = guide.selected, selected == target else { return .wait }
            return .send(.menu, guide.row)
        case .options(let options):
            guard let tile = inspecting else { return .wait }
            guard GameTile.matches(options.title, tile.title) else { return .wait }
            if last == .optionDown || last == .optionUp, case .options(let old) = before {
                let delta = (options.row - old.row) * (last == .optionUp ? -1 : 1)
                if abs(delta) < 12 { return .wait }
                guard (39...70).contains(delta) else { return .finish(failure) }
            }
            if options.application {
                guard submitted == nil, last == .menu else { return .finish(failure) }
                return .send(.back, options.row)
            }
            if options.inactive && options.quit == nil {
                guard last == .menu else { return .finish(failure) }
                if let submitted {
                    guard GameTile.matches(options.title, submitted.title) else { return .finish(.unconfirmed) }
                    proven = .quit
                }
                return .send(.back, options.row)
            }
            guard submitted == nil, let target = options.quit, !options.inactive else { return .wait }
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
        permitted: () -> Bool,
        progress: (Bool) -> Void,
        recognize: (Data) async -> GameScreen? = read,
        pause: (Int) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0) * 1_000_000) },
        clock: () -> Double = { ProcessInfo.processInfo.systemUptime }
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
        let limit = clock() + 64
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
            switch route.decide(screen) {
            case .finish(let result): return result
            case .wait: await pause(screen == .outside ? 130 : 62)
            case .send(let step, let row):
                guard current() else { return route.interrupted }
                switch await link.gameStep(step, id, generation, row: row) {
                case .refresh:
                    route.refresh()
                    await pause(100)
                case .stopped: return step == .quit ? .unconfirmed : route.interrupted
                case .sent:
                    route.sent(step, from: screen)
                    if step == .quit { progress(true) }
                    until = clock() + (step == .quit || step == .guide ? 10 : 5.5)
                    await pause(step == .quit ? 1350 : step == .guide || step == .menu ? 390 : 220)
                }
            }
        }
        return route.failure
    }
}
