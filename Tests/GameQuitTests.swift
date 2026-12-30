import AppKit
import Foundation

private let a = GameTile(row: 400, title: "trail")
private let b = GameTile(row: 472, title: "valley")
private func guide(_ row: Int, _ titles: [GameTile] = [a, b]) -> GameScreen {
    .guide(GameGuide(row: row, tiles: titles))
}
private func options(_ row: Int, _ name: String = "trail", target: Int? = 459, inactive: Bool = false) -> GameScreen {
    .options(GameOptions(title: name, row: row, quit: target, inactive: inactive))
}
private func inactive(_ name: String = "trail") -> GameScreen {
    options(290, name, target: nil, inactive: true)
}
private func frames(_ values: [GameScreen]) -> [GameScreen] {
    values.flatMap { [$0, $0] }
}

@MainActor private final class Session: GameQuitSession {
    var sessionGeneration = 10
    var info = StreamInfo(
        phase: "paused", keys: Dictionary(uniqueKeysWithValues: GameQuit.bindings.map { ($0, "custom") }),
        console: true, ownerStop: .ready, accountReady: true)
    var screens: [GameScreen]
    var actions = [GameStep]()
    var rows = [Int]()
    var clock = 0.0
    var starts = 0, ends = 0, reads = 0, submits = 0
    var authorized = true, valid = true, begin = true, decode = true
    var refresh = 0
    var stopOn: GameStep?
    var afterRead: (() -> Void)?
    init(_ values: [GameScreen]) { screens = values }
    func beginGameQuit(_ id: Int, _ generation: Int) async -> Bool {
        starts += 1
        return begin
    }
    func accountFrame(_ id: Int, _ generation: Int) async -> Data? { Data([1]) }
    func accountValid(_ id: Int, _ generation: Int) async -> Bool { valid }
    func gameStep(_ step: GameStep, _ id: Int, _ generation: Int, row: Int) async -> StepResult {
        if refresh > 0 {
            refresh -= 1
            return .refresh
        }
        if step == stopOn { return .stopped }
        rows.append(row)
        actions.append(step)
        return .sent
    }
    func endAccount(_ id: Int, _ generation: Int) { ends += 1 }
    func run() async -> GameQuitResult {
        await GameQuit.run(
            self, id: 1, generation: 10, permitted: { self.authorized },
            progress: { if $0 { self.submits += 1 } },
            recognize: { _ in
                self.reads += 1
                self.clock += 0.1
                self.afterRead?()
                if !self.decode { return nil }
                return self.screens.count > 1 ? self.screens.removeFirst() : self.screens[0]
            }, pause: { self.clock += Double($0) / 1000 }, clock: { self.clock })
    }
}

@main @MainActor private enum GameQuitTests {
    static var count = 0
    static func check(_ result: Bool, _ name: String) {
        count += 1
        guard result else {
            print("FAIL", name)
            exit(1)
        }
    }

    // Generated fixture with a dim or bright selection and an independent
    // X glyph. No console frames, titles or account data live in these tests.
    static func image(_ row: Int, center: Bool, mark: Bool = true, full: Bool = true, dim: Bool = false) -> GuideImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1280, pixelsHigh: 720, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
            bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!
        func fill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: NSColor) {
            color.setFill()
            NSRect(x: x, y: 720 - y - h, width: w, height: h).fill()
        }
        let base = NSColor(calibratedWhite: 0.14, alpha: 1)
        fill(0, 0, 1280, 720, base)
        let l = center ? 485 : 58
        let r = center ? 794 : 404
        let h = center ? 23 : 35
        let color = dim ? NSColor(calibratedRed: 0.20, green: 0.4, blue: 0.19, alpha: 1) : NSColor.systemBlue
        let glow = NSColor(calibratedRed: 0.1, green: 0.33, blue: 0.1, alpha: 1)
        if dim {
            fill(l, row - h - 4, r - l, 5, glow)
            fill(l, row + h, r - l, 5, glow)
        }
        fill(l, row - h - 1, r - l, 3, color)
        fill(l, row + h - 1, r - l, 3, color)
        fill(l - 1, row - h, 3, h * 2, color)
        if full { fill(r - 1, row - h, 3, h * 2, color) }
        if mark { for i in -6...6 { for s in [-1, 1] { fill(519 + i, 459 + i * s, 2, 2, .white) } } }
        NSGraphicsContext.restoreGraphicsState()
        return GuideImage(rep.representation(using: .png, properties: [:])!)!
    }

    static func main() async {
        let game = [GameScreen.outside, .outside, .outside]
        let steps: [GameScreen] = [
            guide(157), guide(229), guide(326), guide(398), options(265), options(313),
            options(361), options(409), options(457),
        ]
        let after = [guide(398), inactive(), guide(398), GameScreen.outside]
        let first = Session(game + frames(steps + after))
        check(await first.run() == .quit, "in-game start and post-quit same-game verification")
        check(
            first.actions == [
                .guide, .down, .down, .down, .menu, .optionDown, .optionDown, .optionDown, .optionDown, .quit, .menu,
                .back, .dismiss,
            ],
            "navigate dynamic disconnect row without confirming it")
        check(first.submits == 1 && first.starts == 1 && first.ends == 1, "single submission and cleanup")
        check(first.rows.filter { $0 == 457 }.count == 1, "one selection only")

        for y in [252, 301, 349, 408, 457, 506, 555] {
            let session = Session(frames([guide(398), options(y, target: y + 1)] + after))
            check(
                await session.run() == .quit && session.actions.filter { $0 == .quit }.count == 1, "dynamic menu rows")
        }
        let post = Session(
            frames([guide(398), options(458)]) + game + frames([guide(157), guide(229), guide(326)] + after))
        check(
            await post.run() == .quit && post.actions.filter { $0 == .guide }.count == 1,
            "reopen once if Xbox closed its own Guide")
        let second = Session(
            frames([
                guide(398), inactive(), guide(398), guide(470), options(458, "valley"),
                guide(470), inactive("valley"), guide(470), .outside,
            ]))
        check(await second.run() == .quit, "first recent title is inactive, second title supplies Quit")
        check(
            second.actions == [.menu, .back, .down, .menu, .quit, .menu, .back, .dismiss],
            "never confirm first inactive title")
        let app = GameScreen.options(GameOptions(title: "trail", row: 290, quit: 290, inactive: false, application: true))
        let skipApp = Session(frames([guide(398), app, guide(398), guide(470), options(458, "valley"),
            guide(470), inactive("valley"), guide(470), .outside]))
        check(await skipApp.run() == .quit && skipApp.actions == second.actions, "never exit a foreground app to reach a game")
        let appOnly = Session(frames([guide(398, [a]), app, guide(398, [a])]))
        check(await appOnly.run() == .noGame && appOnly.actions == [.menu, .back], "app with its own Quit option")
        let notProof = Session(frames([guide(398), options(459), guide(398), app]))
        check(await notProof.run() == .unconfirmed && notProof.submits == 1, "app cannot verify quit")
        let none = Session(frames([guide(398), inactive(), guide(398), guide(470), inactive("valley"), guide(470)]))
        check(await none.run() == .noGame && !none.actions.contains(.quit), "no running game never sends A")
        let reversed = Session(frames([guide(470), guide(398), options(459)] + after))
        check(await reversed.run() == .quit && reversed.actions.first == .up, "prior focus lower than first game")
        let stale = Session(frames([guide(398), guide(398), guide(398), options(457), options(457), options(457)]))
        check(
            await stale.run() == .unconfirmed && stale.actions == [.menu, .quit], "unchanged menu cannot duplicate A")
        let changed = Session(frames([guide(398), options(457, "valley")]))
        check(await changed.run() == .menu && changed.actions == [.menu], "wrong options title fails closed")
        let replaced = Session(frames([guide(398), options(457), guide(398), inactive("valley")]))
        check(await replaced.run() == .unconfirmed && replaced.submits == 1, "never claim another title as evidence")
        let ambiguous = Session(frames([guide(398), options(457, target: nil)]))
        check(await ambiguous.run() == .menu && ambiguous.actions == [.menu], "missing text alone is not proof")
        let flicker = Session(frames([guide(398)]) + [options(457), .uncertain])
        check(await flicker.run() == .menu && flicker.actions == [.menu], "single matching frame cannot select")
        let stopped = Session(frames([guide(398), options(458)]))
        stopped.stopOn = .quit
        check(await stopped.run() == .unconfirmed && stopped.submits == 0, "ambiguous post-press reply is not retried")
        let fresh = Session(frames([guide(398), guide(398), options(458)] + after))
        fresh.refresh = 1
        check(await fresh.run() == .quit && fresh.submits == 1, "pre-press refresh requires two new frames")
        for binding in GameQuit.bindings {
            let s = Session([.outside])
            s.info.keys.removeValue(forKey: binding)
            check(await s.run() == .mapping && s.starts == 0 && s.actions.isEmpty, "missing " + binding)
        }
        for test in [
            "cloud", "gone", "generation", "reject", "canceled", "lost", "switch", "corrupt", "changed", "authority",
        ] {
            let s = Session(frames([guide(398), options(457)]))
            switch test {
            case "cloud": s.info.console = false
            case "gone": s.info.phase = "waiting"
            case "generation": s.sessionGeneration = 11
            case "reject": s.begin = false
            case "canceled": s.authorized = false
            case "lost": s.valid = false
            case "switch": s.afterRead = { if s.reads == 4 { s.sessionGeneration += 1 } }
            case "authority": s.afterRead = { if s.reads == 4 { s.authorized = false } }
            case "corrupt": s.decode = false
            default: s.afterRead = { if s.reads == 4 { s.info.phase = "idle" } }
            }
            let result = await s.run()
            check(result != .quit && !s.actions.contains(.quit) && s.starts == s.ends, "stop on " + test)
        }
        for center in [false, true] {
            for dim in [false, true] {
                let row = center ? 457 : 398
                let im = image(row, center: center, dim: dim)
                check(abs((im.gameFocus(center: center) ?? -1) - row) <= 3, "complete focus")
                check(im.gameFocus(center: !center) == nil, "correct pane only")
                check(im.hasQuitMark(459) && !im.hasQuitMark(411), "X icon only on expected row")
                check(
                    image(row, center: center, full: false, dim: dim).gameFocus(center: center) == nil,
                    "reject partial focus")
            }
        }
        check(!image(457, center: true, mark: false).hasQuitMark(459), "no X glyph")
        check(
            !GameTile.matches("adventureone", "adventureone2") && !GameTile.matches("adventureone", "adventuretwo")
                && !GameTile.matches("", ""), "do not match unrelated games")
        print("PASS game quit checks:", count)
    }
}
