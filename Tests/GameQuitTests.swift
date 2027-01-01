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
    var apexActions=[ApexStep]()
    var apexViews=[ApexScreen]()
    var afterApex: ((ApexStep)->Void)?
    func beginApex(_ id:Int,_ generation:Int) async -> Bool {starts+=1;return begin}
    func apexStep(_ step:ApexStep,_ id:Int,_ generation:Int,row:Int) async -> StepResult {
        apexActions.append(step)
        afterApex?(step)
        return .sent
    }
    func nextApex(_ data:Data,_ game:Bool) async -> ApexScreen? {
        clock+=0.11
        guard let first=apexViews.first else{return .unknown}
        if apexViews.count>1 {apexViews.removeFirst()}
        return first
    }
    func launch() async -> ApexResult {
        let nav=ApexNavigator(self,id:1,generation:10,permitted:{self.authorized},clock:{self.clock},
             pause:{self.clock+=Double($0)/1000},recognize:nextApex)
        return await nav.launch{_ in}
    }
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
            progress: { if $0 { self.submits += 1 } }, apexRecognize:nextApex,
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
    static func image(_ row: Int, center: Bool, mark: Bool = true, full: Bool = true, dim: Bool = false,
                      labels: [(String, Int, Int)] = []) -> GuideImage {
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
        for (text, x, y) in labels {
            let style: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 18, weight: .medium), .foregroundColor: NSColor.white]
            let height = (text as NSString).size(withAttributes: style).height
            (text as NSString).draw(at: NSPoint(x: CGFloat(x), y: 720 - CGFloat(y) - height / 2), withAttributes: style)
        }
        NSGraphicsContext.restoreGraphicsState()
        return GuideImage(rep.representation(using: .png, properties: [:])!)!
    }

    // These are synthetic, plain-text UI fixtures. Nothing from the console
    // or a real profile is required by the offline test suite.
    static func apexFixture(_ labels: [(String,Int,Int,CGFloat)], shapes: String = "") -> ApexScreen? {
        let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1280,pixelsHigh:720,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
            bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)!
        NSColor(calibratedWhite:0.12,alpha:1).setFill()
        NSRect(x:0,y:0,width:1280,height:720).fill()
        func rect(_ x:Int,_ y:Int,_ width:Int,_ height:Int) {
            let edge=NSBezierPath(rect:NSRect(x:x,y:720-y-height,width:width,height:height))
            edge.lineWidth=3
            edge.stroke()
        }
        if shapes=="dialog" {
            NSColor.lightGray.setStroke()
            rect(500,459,132,39)
            rect(648,459,132,39)
        }
        if shapes=="pause" {
            NSColor(calibratedRed:0.96,green:0.34,blue:0.12,alpha:1).setStroke()
            rect(516,352,248,35)
        }
        for (s,x,y,size) in labels {
            let style:[NSAttributedString.Key:Any]=[
                .font:NSFont.systemFont(ofSize:size,weight:.medium),.foregroundColor:NSColor.white]
            let h=(s as NSString).size(withAttributes:style).height
            (s as NSString).draw(at:NSPoint(x:CGFloat(x),y:720-CGFloat(y)-h/2),withAttributes:style)
        }
        NSGraphicsContext.restoreGraphicsState()
        let data=bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.91])!
        return try? GuideImage(data)?.apexScreen(inGame:true)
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

        for tab in [GuidePage.people, .chats, .activity, .capture, .profile] {
            let recovered = Session(frames([.tab(tab, 180)]) + game + frames(steps + after))
            check(await recovered.run() == .quit && recovered.actions == [.closeInitialTab] + first.actions,
                  "return from a verified Guide tab before opening Home: \(tab)")
        }
        for tab in [GuidePage.picker, .signIn, .blocked, .unknown, .home] {
            let untouched = Session([.tab(tab, 180)])
            check(await untouched.run() == .menu && untouched.actions.isEmpty, "never back out of \(tab)")
        }
        let sameTab = Session([.tab(.people,180)])
        check(await sameTab.run() == .menu && sameTab.actions == [.closeInitialTab], "no repeated Back on stale tab")
        let alreadyOpen = Session(frames([options(457),guide(398),options(457)] + after))
        check(await alreadyOpen.run() == .quit && alreadyOpen.actions.prefix(3) == [.closeInitialOptions,.menu,.quit],
              "never confirm an inherited Quit menu, even if Quit was already highlighted")
        let changedSelection = Session(frames([options(457),guide(470)]))
        check(await changedSelection.run() == .menu && changedSelection.actions == [.closeInitialOptions],
              "returning to a different selection cancels menu recovery")
        let preexisting = Session(frames([options(457,target:nil)]))
        check(await preexisting.run() == .menu && preexisting.actions.isEmpty, "no recovery for unverified menu")
        let jitter = Session([guide(398), guide(398, [a])] + frames([options(457)] + after))
        check(await jitter.run() == .quit && jitter.submits == 1, "unrelated title flicker cannot stall the focused game")
        let changedFocus = Session([guide(398),guide(398,[GameTile(row:400,title:"changed"),b]),.uncertain])
        check(await changedFocus.run() == .menu && changedFocus.actions.isEmpty, "selected game still requires agreement")
        let missing = Session([guide(157),guide(157,[b]),.uncertain])
        check(await missing.run() == .menu && missing.actions.isEmpty, "target game still requires agreement")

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
        let labels = [("Home",131,158),("My games & apps",131,230),("Apex Legends",131,400)]
        let home = try? image(398,center:false,labels:labels).gameScreen()
        if case .guide(let menu) = home {
            check(menu.selected?.title == "apexlegends", "Vision verifies the focused game with both Home rows")
        } else { check(false, "Vision must recognize a complete home menu") }
        let partial = [("Hom",131,158)] + Array(labels.dropFirst())
        let fragment = try? image(398,center:false,labels:partial).gameScreen()
        check(fragment == .uncertain, "a partial Home word never proves the menu")
        let tab = try? image(180,center:false,labels:[("People",70,118),("Friends",70,175)]).gameScreen()
        if case .tab(.people,let y) = tab {
            check(abs(y-180)<5, "recognize an outer People tab for one safe Back")
        } else { check(false,"recognize verified non-Home focus") }
        let noFriends = try? image(180,center:false,labels:[("People",70,118)]).gameScreen()
        check(noFriends == .uncertain, "a heading alone cannot trigger Back")
        let context = [("Apex Legends",509,214),("Game card",547,267),("Manage game & add-ons",547,411),
                       ("Quit",547,459),("Xbox Support",547,523)]
        let verified = try? image(457,center:true,labels:context).gameScreen()
        if case .options(let menu) = verified {
            check(menu.title == "apexlegends" && menu.onQuit, "recognize full verified title and selected Quit")
        } else { check(false,"complete game menu with Quit") }
        let noMark = try? image(457,center:true,mark:false,labels:context).gameScreen()
        check(noMark == .uncertain, "a full menu with a missing X remains ineligible after re-reading")
        let untrusted = [("Apex Legends",509,214),("App card",547,267),("Manage app",547,411),
                         ("Quit",547,459),("Xbox Support",547,523)]
        let appQuit = try? image(457,center:true,labels:untrusted).gameScreen()
        check(appQuit == .uncertain, "an app menu with Quit selected cannot pass the alternate crop")
        check(
            !GameTile.matches("adventureone", "adventureone2") && !GameTile.matches("adventureone", "adventuretwo")
                && !GameTile.matches("", ""), "do not match unrelated games")
        let beforeApex=count
        print("PASS game quit checks:",count)
        let name="apexlegends"
        let apex=GameTile(row:400,title:name)
        let selected=GameGuide(row:398,tiles:[apex])
        let closed=GameOptions(title:name,row:289,quit:nil,inactive:true)
        let running=GameOptions(title:name,row:265,quit:459,inactive:false)
        func stable(_ p:[ApexScreen])->[ApexScreen] {p.flatMap{[$0,$0]}}
        let starter=Session([])
        starter.apexViews=stable([.guide(selected),.options(closed),.guide(selected),.outside])
        starter.afterApex={ [weak starter] key in if key == .openRecent {starter?.info.activeGame = .apex} }
        check(await starter.launch() == .started && starter.apexActions == [.inspect,.back,.openRecent],"verified recent launch")
        check(starter.actions.isEmpty && starter.ends==1,"launch never calls a quit action")
        for tab in [GuidePage.people, .chats, .activity, .capture, .profile] {
            let s = Session([])
            s.apexViews=stable([.tab(tab,180)]) + [.outside,.outside,.outside] +
                stable([.guide(selected),.options(closed),.guide(selected),.outside])
            s.afterApex={ [weak s] key in if key == .openRecent {s?.info.activeGame = .apex} }
            check(await s.launch() == .started && s.apexActions == [.closeInitialTab,.guide,.inspect,.back,.openRecent],
                  "launch from \(tab) reopens Guide only after verified closure")
        }
        let menuStart = Session([])
        menuStart.apexViews=stable([.options(closed),.guide(selected),.options(closed),.guide(selected),.outside])
        menuStart.afterApex={ [weak menuStart] key in if key == .openRecent {menuStart?.info.activeGame = .apex} }
        check(await menuStart.launch() == .started && menuStart.apexActions == [.closeInitialOptions,.inspect,.back,.openRecent],
              "launch from a menu re-inspects the same game")
        let staleMenu = Session([])
        staleMenu.apexViews=stable([.options(closed),.guide(GameGuide(row:398,tiles:[a]))])
        check(await staleMenu.launch() == .menu && staleMenu.apexActions == [.closeInitialOptions],
              "a stale open menu cannot grant an A press")
        let nested = Session([])
        nested.apexViews=stable([.tab(.picker,180)])
        check(await nested.launch() == .menu && nested.apexActions.isEmpty, "no Back in profile picker")
        let launchJitter = Session([])
        launchJitter.apexViews=[.guide(GameGuide(row:398,tiles:[apex,b])),.guide(selected)] +
            stable([.options(closed),.guide(selected),.outside])
        launchJitter.afterApex={ [weak launchJitter] key in if key == .openRecent {launchJitter?.info.activeGame = .apex} }
        check(await launchJitter.launch() == .started, "Apex ignores OCR noise in unrelated recent titles")
        let duplicateApex=Session([])
        duplicateApex.apexViews=stable([.guide(GameGuide(row:398,tiles:[apex,GameTile(row:470,title:name)]))])
        check(await duplicateApex.launch() == .menu && duplicateApex.apexActions.isEmpty, "duplicate Apex never grants launch")
        let lib=Session([])
        lib.info.keys["DPadLeft"]="mapped"
        lib.info.keys["DPadRight"]="mapped"
        lib.apexViews=stable([.guide(GameGuide(row:229,tiles:[a])),.libraryShortcut,.gamesRail,
            .installed(0,0,false),.installed(1,0,true),.playCard,.outside])
        lib.afterApex={ [weak lib] key in if key == .play {lib?.info.activeGame = .apex} }
        check(await lib.launch() == .started && lib.apexActions == [.library,.seeAll,.enterGrid,.right,.openInstalled,.play],"library selects actual installed game and Play")
        let details=Session([])
        details.apexViews=stable([.playCard,.guide(selected),.options(closed),.guide(selected),.outside])
        details.afterApex={ [weak details] key in if key == .openRecent {details?.info.activeGame = .apex} }
        check(await details.launch() == .started && details.apexActions == [.guide,.inspect,.back,.openRecent],
              "opening from a details page does not press A on an existing tile")
        let denied=Session([])
        denied.info.activeGame = .other
        check(await denied.launch() == .otherGame && denied.apexActions.isEmpty && denied.starts==0,"another game cannot be replaced")
        let fake=Session([])
        fake.apexViews=stable([.guide(selected),.options(GameOptions(title:"apexlegends2",row:265,quit:nil,inactive:true))])
        check(await fake.launch() == .menu && fake.apexActions == [.inspect],"mismatched menu cannot launch")
        let cloud=Session([])
        cloud.info.console=false
        check(await cloud.launch() == .noStream && cloud.starts==0,"no cloud launch")
        let uncertain=Session([])
        uncertain.apexViews=stable([.guide(selected),.options(closed),.guide(selected),.unknown])
        check(await uncertain.launch() == .unconfirmed && uncertain.apexActions.last == .openRecent,"never report launch solely from button press")
        let apexChanged=Session([])
        apexChanged.apexViews=stable([.guide(selected),.options(closed)])
        apexChanged.afterApex={ [weak apexChanged] _ in apexChanged?.sessionGeneration+=1 }
        check(await apexChanged.launch() == .canceled && apexChanged.apexActions == [.inspect],"session change cancels launch")
        let opened=Session([])
        opened.info.activeGame = .apex
        opened.apexViews=[.outside,.outside,.outside,.title]
        check(await opened.launch() == .already && opened.apexActions.isEmpty,"already visible does not click Play")
        func quitting(_ inGame:[ApexScreen]) -> Session {
            let s=Session(frames([.guide(selected),.options(running),.guide(selected),options(457,name),
                                  .guide(selected),.options(closed),.guide(selected),.outside]))
            s.info.activeGame = .apex
            s.info.keys["View"]="configured"
            s.apexViews=stable([.guide(selected)]+inGame)
            return s
        }
        let signed=quitting([.lobby,.pause,.confirmation,.title])
        check(await signed.run() == .apexClosed,"Apex signs out before quitting")
        check(signed.apexActions == [.leaveOptions,.resume,.menu,.view,.confirmSignOut,.reopenGuide],"Menu View A only after matching pages")
        check(signed.actions == [.menu,.menu,.quit,.menu,.back,.dismiss] && signed.submits==1,"freshly find same title after signing out")
        let loading = Array(repeating:ApexScreen.unknown,count:72)
        let coldGame=quitting(loading + [.title])
        coldGame.info.apexStartedAt=0
        check(await coldGame.run() == .apexClosed && coldGame.submits == 1 &&
              coldGame.apexActions == [.leaveOptions,.resume,.reopenGuide],
              "a newly started Apex can finish its intro without any input to the loading screen")
        let establishedGame=quitting(loading + [.title])
        establishedGame.info.apexStartedAt = -120
        check(await establishedGame.run() == .apexBlocked && establishedGame.submits == 0,
              "a previous launch does not extend observation of an unknown screen")
        let stuck=quitting([.unknown])
        stuck.info.apexStartedAt=0
        check(await stuck.run() == .apexBlocked && stuck.clock < 68 && stuck.submits == 0,
              "a new launch is still bounded and cannot bypass sign-out proof")
        let dashboard=Session([]).info
        var runningInfo=dashboard
        runningInfo.activeGame = .apex
        runningInfo.trackApexStart(from:dashboard,now:100)
        var update=runningInfo
        update.trackApexStart(from:runningInfo,now:120)
        check(update.apexStartedAt==100, "status updates preserve the first observed launch time")
        update.trackApexStart(from:StreamInfo(phase:"connecting"),now:121)
        check(update.apexStartedAt==nil, "reattaching to an existing title is not a recent launch")
        let interruptedGuide=frames([guide(157,[apex])]) + Array(repeating:GameScreen.outside,count:4)
        let selfClosed=quitting([.welcome])
        selfClosed.screens=interruptedGuide + selfClosed.screens
        selfClosed.apexViews=[.welcome,.welcome] + selfClosed.apexViews
        check(await selfClosed.run() == .apexClosed && selfClosed.actions.prefix(3) == [.down,.recoverGuide,.menu] &&
              selfClosed.submits == 1 && !selfClosed.apexActions.contains(.confirmSignOut),
              "EA welcome closed Guide during a move, recover once without accepting any prompt")
        for interruption:[ApexScreen] in [[.unknown],[.welcome,.unknown],[.lobby],[.confirmation],[.pause]] {
            let unclearGuide = Session(interruptedGuide)
            unclearGuide.info.activeGame = .apex
            unclearGuide.apexViews=interruption
            check(await unclearGuide.run() == .menu && unclearGuide.actions == [.down],
                  "inconclusive interruption neither reopens Guide nor confirms anything")
        }
        let twice=Session(interruptedGuide+interruptedGuide)
        twice.info.activeGame = .apex
        twice.apexViews=[.title]
        check(await twice.run() == .menu && twice.actions == [.down,.recoverGuide,.down], "interrupt recovery is bounded")
        let otherTitle=Session(interruptedGuide)
        otherTitle.info.activeGame = .other
        otherTitle.apexViews=[.welcome]
        check(await otherTitle.run() == .menu && otherTitle.actions == [.down], "image alone cannot authorize Guide recovery")
        for p in [ApexScreen.title,.welcome] {
            let loggedOut=quitting([p])
            check(await loggedOut.run() == .apexClosed && loggedOut.apexActions == [.leaveOptions,.resume,.reopenGuide],"never submit on title screen or EA welcome")
        }
        for pages:[ApexScreen] in [[.unknown],[.lobby,.unknown],[.lobby,.pause,.unknown],[.lobby,.pause,.confirmation,.lobby],[.confirmation]] {
            let s=quitting(pages)
            check(await s.run() == .apexBlocked && s.submits == 0 && !s.actions.contains(.quit),"unknown sign-out or missing result protects game")
            check(s.apexActions.filter{$0 == .confirmSignOut}.count <= 1,"no replay after uncertainty")
        }
        let other=quitting([.lobby,.pause,.confirmation,.title])
        other.afterApex={ [weak other] step in if step == .menu {other?.info.activeGame = .other} }
        check(await other.run() == .apexBlocked && !other.apexActions.contains(.view),"title switch revokes signout")
        let switched=quitting([.title])
        switched.screens=frames([.guide(selected),.options(running),guide(398)])
        check(await switched.run() == .apexBlocked && !switched.actions.contains(.quit),"never quit another game after signout")
        check(GuideImage.apexState(["准备就绪","传奇","商店"],titleMark:false) == .lobby,"lobby markers")
        check(GuideImage.apexState(["SETTINGS","Return to Main Menu"],titleMark:false) == .pause,"menu markers")
        check(GuideImage.apexState(["返回主菜单？","确定","取消"],titleMark:false) == .confirmation,"signout question")
        for prompt in [["购买","返回主菜单","确定","取消"],["返回大厅","是","否"],["Leave match","Yes","No"],["设置","返回大厅"],["A 继续"],["退出登录","确定"]] {
            check(GuideImage.apexState(prompt,titleMark:false) == .unknown,"never confirm a different prompt")
        }
        check(GuideImage.apexState(["A 重试"],titleMark:true) == .title,"verified title card")
        check(GuideImage.apexState(["欢迎来到 Apex Legends","登录或创建 EA 账户"],titleMark:false) == .welcome,"EA sign-in screen")
        let dialog:[(String,Int,Int,CGFloat)]=[
            ("返回主菜单",566,295,30),("A 是",544,480,18),("B 取消",682,480,18)]
        check(apexFixture(dialog,shapes:"dialog") == .confirmation,"Vision verifies the exact sign-out modal")
        check(apexFixture(dialog) == .unknown,"text without the two buttons cannot authorize A")
        var otherQuestion=dialog
        otherQuestion[0]=("返回大厅",566,295,30)
        check(apexFixture(otherQuestion,shapes:"dialog") == .unknown,"leaving a match must not match")
        otherQuestion[0]=("确认购买",566,295,30)
        check(apexFixture(otherQuestion,shapes:"dialog") == .unknown,"store confirmation cannot match")
        var invertedPrompt=dialog
        invertedPrompt[1]=("A 取消",543,480,18)
        invertedPrompt[2]=("B 是",687,480,18)
        check(apexFixture(invertedPrompt,shapes:"dialog") == .unknown,"invertedPrompt button meanings cannot match")
        check(apexFixture([("返回主菜单",990,672,20)],shapes:"pause") == .pause,"View shortcut with obscured Settings")
        check(apexFixture([("返回主菜单",990,672,20)]) == .unknown,"a footer alone is insufficient")
        check(apexFixture([("游玩",325,30,22),("挑战",445,30,22),("商店",900,30,22),("Y 准备",602,645,23)]) == .lobby,
              "Vision reads a lobby using the nav tabs and ready prompt")
        check(apexFixture([("游玩",325,30,22),("商店",900,30,22)]) == .unknown,"tabs alone are not a lobby")
        let noView=quitting([.lobby,.pause,.confirmation,.title])
        noView.info.keys["View"]=nil
        check(await noView.run() == .mapping && !noView.apexActions.contains(.menu) && noView.submits==0,
              "unmapped View cannot start the in-game sign-out")
        let titleNoView=quitting([.title])
        titleNoView.info.keys["View"]=nil
        check(await titleNoView.run() == .apexClosed,"a signed-out title screen does not need View")
        print("PASS Apex launch and exit checks:",count-beforeApex)
    }
}
