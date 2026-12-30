import AppKit
import Foundation

private let sample = DeviceCode("TEST 1234")!
private let second = DeviceCode("SAFE 4567")!

private func menu(_ page: GuidePage, y: Int = 170, height: Int = 72,
                  target: Int? = nil, plus: Bool = false, guest: Bool = false,
                  shading: UInt8 = 0) -> GuideReading {
    GuideReading(page: page, focus: GuideFocus(picker:page == .picker, top:y-height/2, bottom:y+height/2),
                 target: target, plus: plus, guest: guest, content: [UInt8](repeating: shading, count: 80))
}
private let switcher = menu(.profile, y:262, height:48, target:261)
private let addNew = menu(.picker, y:334, height:46, target:334, plus:true, shading:220)
private let login = GuideReading(page:.signIn, code:sample)
private let realPage = [GuideReading(), GuideReading(), menu(.home), menu(.people), menu(.chats),
                        menu(.activity), menu(.capture), menu(.profile, target:262), switcher, switcher]

@MainActor private final class Session: AccountSession {
    var info = StreamInfo(phase:"ready", keys:Dictionary(uniqueKeysWithValues:AccountShortcut.bindings.map { ($0,"remapped") }), console:true, accountReady:true)
    var sessionGeneration = 7
    var frames: [GuideReading]
    var accepted = true, valid = true, allowStep = true, noVideo = false, badData = false
    var starts = 0, ends = 0, reads = 0, authorizationChecks = 0
    var warming = 0
    var duringWarmup: (() -> Void)?
    var unsettled = 0
    var refreshAfterGuide = false
    var actions = [GuideStep]()
    var selections = [Int]()
    var progress = [AccountShortcut.Stage]()
    var outputs = [DeviceCode]()
    var clock = 0.0
    var duringRead: (() -> Void)?
    var duringValidation: (() -> Void)?
    var scans = [Bool]()
    var reader: GuideReading { frames[min(reads,frames.count-1)] }
    init(_ frames: [GuideReading]) { self.frames = frames }
    func beginAccount(_ id:Int, _ generation:Int) async -> AccountStart {
        starts += 1
        if warming > 0 {
            warming -= 1
            duringWarmup?()
            return .waiting
        }
        return accepted ? .ready : .rejected
    }
    func accountFrame(_ id:Int, _ generation:Int) async -> Data? { noVideo ? nil : Data([1]) }
    func accountValid(_ id:Int, _ generation:Int) async -> Bool {
        authorizationChecks += 1
        duringValidation?()
        return valid
    }
    func accountStep(_ step:GuideStep, _ id:Int, _ generation:Int, row:Int) async -> StepResult {
        if !allowStep { return .stopped }
        if refreshAfterGuide && step == .next && actions == [.guide] {
            refreshAfterGuide = false
            return .refresh
        }
        if unsettled > 0 { unsettled -= 1; return .refresh }
        if step == .select { selections.append(row) }
        actions.append(step)
        return .sent
    }
    func endAccount(_ id:Int, _ generation:Int) { ends += 1 }
    func run() async -> AccountResult {
        await AccountShortcut.run(self,id:9,generation:7,progress:{ self.progress.append($0) },onCode:{ self.outputs.append($0) },
            prepareModels: { true }, recognize: { _, checkLogin in
                self.scans.append(checkLogin)
                let reading = self.reader
                self.reads += 1
                self.duringRead?()
                self.clock += 0.07
                if reading.page == .signIn && !checkLogin { return GuideReading() }
                return self.badData ? nil : reading
            }, pause: { self.clock += Double($0)/1000 }, clock:{ self.clock })
    }
}

@main @MainActor private enum AccountTests {
    static var count = 0
    static func expect(_ value: Bool, _ note:String) {
        count += 1
        if !value { fatalError("FAIL " + note) }
    }
    static func main() async throws {
        for text in ["","1234","AAAAAAAAA","test1234","TEST1-34","测试1234","1234567*","ＴＥＳＴ1234","TEST1\u{200b}234"] {
            expect(DeviceCode(text) == nil, "reject noncanonical sign-in text")
        }
        expect(String(describing:sample) == "<Xbox device code>" && !String(reflecting:sample).contains(sample.value),
               "no printable or debug code")
        var sequence = CodeConsensus()
        expect(sequence.accept(sample) == nil && sequence.accept(second) == nil && sequence.accept(nil) == nil &&
               sequence.accept(second) == nil && sequence.accept(second) == second, "consecutive matching candidates only")
        for profiles in [0,1,2,3,5,6,8,12,20,30,42] {
            for guest in [true,false] {
                var frames = realPage
                for i in 0..<profiles {
                    // After five rows the outline stays put while the list scrolls.
                    frames.append(menu(.picker, y:125 + min(5,i)*76, shading:i%2 == 0 ? 0 : 130))
                }
                if guest { frames.append(menu(.picker, y:545, height:46, guest:true)) }
                frames += [addNew,addNew,GuideReading(),GuideReading(page:.signIn),login,login]
                let s = Session(frames)
                expect(await s.run() == .signIn, "varied-length account list reaches sign-in")
                let entry: [GuideStep] = [.guide,.next,.next,.next,.next,.next,.down,.select]
                expect(s.actions == entry + [GuideStep](repeating:.down,count:profiles + (guest ? 1 : 0)) + [.select],
                       "adaptive menu navigation issues one movement for each observed row")
                expect(s.selections == [262,334] && s.outputs == [sample] && s.starts == 1 && s.ends == 1, "only verified menu actions")
                expect(s.progress.first == .check && s.progress.last == .login && s.progress.contains(.picker), "progress covers route")
            }
        }
        for scene in [menu(.picker,y:170,height:78,target:170,plus:true), menu(.picker,y:172,height:46,target:172),
                      menu(.picker,y:172,height:46,target:172,plus:true,guest:true), menu(.picker,y:174,height:46),
                      menu(.profile,y:170,height:74,target:170),menu(.profile,y:170,height:46)] {
            let s = Session([scene])
            expect(await s.run() == .unclear && s.actions.isEmpty, "never confirm an account, guest or unrecognized row")
        }
        do {
            let s = Session([menu(.profile,y:310,height:46,target:262),switcher,switcher,addNew,addNew,login,login])
            expect(await s.run() == .signIn && s.actions == [.up,.select,.select], "move away from sign-out before selecting")
        }
        for frame in [GuideReading(),menu(.home),menu(.picker),menu(.profile,target:338),menu(.capture)] {
            let s = Session([frame])
            expect(await s.run() == .unclear && s.actions.count == 1 && s.selections.isEmpty, "unchanged menu blocks further input")
        }
        do {
            let s = Session([addNew, GuideReading(), addNew, GuideReading(page:.blocked)])
            expect(await s.run() == .blocked && s.actions.isEmpty, "a missing frame breaks selection confirmation")
        }
        do {
            let s = Session([addNew, addNew, addNew, addNew, login, login])
            s.unsettled = 1
            expect(await s.run() == .signIn && s.actions == [.select] && s.reads == 6, "only retry a verified pre-input animation after two new observations")
        }
        for mode in ["no video","different session","cloud","missing mapping","keyboard off","disconnected","begin rejected","invalid","decode error",
                     "link interrupted","step rejected","changed during verify","blocked","no code","no page","slow page","old code","read only"] {
            let s = Session([login,login])
            var expected: AccountResult = .unavailable
            switch mode {
            case "no video": s.noVideo = true; expected = .unclear
            case "different session": s.sessionGeneration = 10
            case "cloud": s.info.console = false
            case "missing mapping": s.info.keys["RightShoulder"] = nil; expected = .unmapped
            case "keyboard off": s.info.phase = "unmapped"; expected = .unmapped
            case "disconnected": s.info.phase = "paused"; s.info.accountReady = false
            case "begin rejected": s.accepted = false
            case "invalid": s.valid = false; expected = .interrupted
            case "decode error": s.badData = true; expected = .vision
            case "link interrupted": s.duringRead = { [unowned s] in s.sessionGeneration += 1 }; expected = .interrupted
            case "step rejected": s.frames = [addNew, addNew]; s.allowStep = false; expected = .interrupted
            case "changed during verify": s.duringValidation = { [unowned s] in if s.reads == 2 { s.sessionGeneration += 1 } }; expected = .interrupted
            case "blocked": s.frames = [GuideReading(page:.blocked)]; expected = .blocked
            case "no code": s.frames = [GuideReading(page:.signIn)]; expected = .noCode
            case "no page": s.frames = [addNew,addNew,menu(.home)]; expected = .uncertain
            case "slow page": s.frames = [addNew,addNew] + Array(repeating:GuideReading(), count:65) + [login,login]; expected = .signIn
            case "old code": s.frames = [GuideReading(page:.signIn,code:second),login,GuideReading(),login,login]; expected = .alreadyOpen
            default: expected = .alreadyOpen
            }
            let outcome = await s.run()
            expect(outcome == expected, "fail closed or verify: " + mode)
            expect(s.outputs == ([.signIn,.alreadyOpen].contains(expected) ? [sample] : []), "no unverified result")
            expect(s.starts == s.ends && s.starts <= 1, "navigation lifetime is balanced")
            if ["slow page","no page"].contains(mode) { expect(s.actions == [.select], "read-only after Add new") }
            else { expect(s.actions.isEmpty, "no input for preconditions or login page") }
        }
        do {
            let s = Session([login,login])
            let task = Task { @MainActor in await s.run() }
            task.cancel()
            let outcome = await task.value
            expect(outcome == .unavailable && s.outputs.isEmpty && s.actions.isEmpty, "cancellation cannot expose a result")
        }
        for mode in ["slow start", "timeout", "changed session", "lost focus", "obstructed", "cloud"] {
            let s = Session([login,login])
            s.warming = mode == "timeout" ? 500 : 6
            s.duringWarmup = { [unowned s] in
                if mode == "changed session" { s.sessionGeneration += 1 }
                if mode == "lost focus" || mode == "obstructed" {
                    s.info.phase = "paused"; s.info.accountReady = mode == "lost focus"
                }
                if mode == "cloud" { s.info.console = false }
            }
            let result = await s.run()
            expect(s.ends == 1 && s.actions.isEmpty, "start probes make no menu decisions")
            switch mode {
            case "slow start", "lost focus":
                expect(result == .alreadyOpen && s.starts == 7 && s.outputs == [sample], "one request survives late media")
            case "timeout":
                expect(result == .warmingTimeout && s.clock >= 15 && s.clock < 15.5 && s.outputs.isEmpty, "bounded startup")
            default:
                expect(s.starts == 1 && result == .interrupted && s.outputs.isEmpty, "no retry on user or target change")
            }
        }
        for switchAt in [0, 1, 4, 9, 12, 13] {
            let s = Session(realPage + [addNew,addNew,login,login])
            s.info.accountReady = true
            if switchAt == 0 { s.info.phase = "paused" }
            s.duringRead = { [unowned s] in if s.reads == switchAt { s.info.phase = "paused" } }
            expect(await s.run() == .signIn && s.outputs == [sample] && s.starts == 1 && s.ends == 1,
                   "focus-independent owner request completes once from stage " + String(switchAt))
            expect(s.selections == [262,334], "no extra selection when switching apps")
        }
        await firstAttempt()
        try vision()
        print("PASS Xbox account navigation, local Vision and code assertions: \(count)")
    }

    private static func firstAttempt() async {
        let settling = Array(repeating: GuideReading(), count: 43)
        let fromHome = [GuideReading(), GuideReading()]
        let throughProfile = [menu(.home), menu(.capture), switcher, switcher]
        let finish = [addNew, addNew, login, login]
        do {
            let partial = GuideReading(focus: GuideFocus(picker:false,top:122,bottom:192))
            let s = Session(fromHome + [menu(.home), partial, partial] + throughProfile + finish)
            s.refreshAfterGuide = true
            let outcome = await s.run()
            expect(outcome == .signIn && s.outputs == [sample] && s.starts == 1,
                   "opening animation and partial Home text recover on the same request")
            expect(s.actions == [.guide,.next,.next,.select,.select] && s.selections == [262,334],
                   "discarding an unstable frame does not replay an accepted action")
        }
        for delayAfterGuide in [true, false] {
            let s = Session(fromHome + (delayAfterGuide ? settling : []) + throughProfile +
                            (delayAfterGuide ? [] : settling) + finish)
            let outcome = await s.run()
            expect(outcome == .signIn && s.outputs == [sample] && s.starts == 1 && s.ends == 1,
                   "slow initial Guide or picker completes within one request")
            expect(s.actions == [.guide, .next, .next, .select, .select] && s.selections == [262,334],
                   "read-only recovery never repeats Guide or confirmation")
        }
        do {
            let s = Session(fromHome + [login,login])
            let outcome = await s.run()
            expect(outcome == .alreadyOpen && s.outputs == [sample] && s.actions == [.guide],
                   "a form appearing during a menu transition becomes read-only")
            expect(s.scans.contains(false) && s.scans.suffix(2).allSatisfy { $0 },
                   "periodic whole-frame recovery switches to two fresh form reads")
        }
        do {
            let s = Session(fromHome + settling + [GuideReading(page:.blocked)])
            expect(await s.run() == .blocked && s.actions == [.guide] && s.outputs.isEmpty,
                   "late restriction stops the original request without a second Guide")
        }
        do {
            let s = Session(fromHome + settling + throughProfile + finish)
            s.duringRead = { [unowned s] in if s.clock > 5 { s.sessionGeneration += 1 } }
            expect(await s.run() == .interrupted && s.actions == [.guide] && s.outputs.isEmpty,
                   "session changes during recovery cannot produce any further action")
        }
        do {
            let s = Session(fromHome + [GuideReading()])
            expect(await s.run() == .unclear && s.clock < 11 && s.actions == [.guide] && s.outputs.isEmpty,
                   "a permanently missing Guide times out once without a blind toggle")
        }
    }

    // All images are test drawings created in memory. No real console frames,
    // user profiles, device credentials or screenshots are fixtures.
    static func vision() throws {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1280,pixelsHigh:720,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        func draw(_ block: () -> Void) -> GuideImage {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)!
            NSColor(calibratedWhite:0.09,alpha:1).setFill()
            NSRect(x:0,y:0,width:1280,height:720).fill()
            block()
            NSGraphicsContext.restoreGraphicsState()
            return GuideImage(bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.92])!)!
        }
        func text(_ value:String, _ x:Int, _ y:Int, _ size:CGFloat, spacing:CGFloat=0) {
            let attributes:[NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:size,weight:.medium),
                .foregroundColor:NSColor.white, .kern:spacing]
            let h = (value as NSString).size(withAttributes:attributes).height
            (value as NSString).draw(at:NSPoint(x:CGFloat(x),y:720-CGFloat(y)-h/2),withAttributes:attributes)
        }
        func edge(_ x: Int, _ y:Int, _ w:Int, _ h:Int) {
            NSColor(calibratedRed:0.07,green:0.78,blue:0.23,alpha:1).setStroke()
            let line = NSBezierPath(rect:NSRect(x:x,y:720-y-h,width:w,height:h))
            line.lineWidth = 4; line.stroke()
        }
        let focus = draw { edge(108,312,350,46) }.focus()
        expect(focus?.picker == true && abs((focus?.middle ?? 0)-335)<3, "real selection outline detection")
        func guideHome(_ title:String, _ library:String, offset:Int = 0) -> GuideImage {
            draw {
                edge(50,122,350,70)
                text(title,131,158,20)
                text(library,131 + offset,230,18)
            }
        }
        let firstRow = GuideFocus(picker:false,top:122,bottom:192)
        let home = guideHome("主页", "我的游戏和应用")
        expect(try home.verifiedHomeRows(firstRow), "the isolated first two Guide rows recover Home")
        expect(try home.read(checkLogin:false).page == .home, "Home can be identified after Guide")
        expect(try home.read(checkLogin:true).page == .home, "an already open Guide can be identified on the first frame")
        expect(try !guideHome("主", "我的游戏和应用").verifiedHomeRows(firstRow), "partial Home never authorizes RB")
        expect(try !guideHome("主页", "我的游戏").verifiedHomeRows(firstRow), "a second complete label is required")
        expect(try !guideHome("主页", "我的游戏和应用", offset:55).verifiedHomeRows(firstRow), "unrelated text in another column is ignored")
        expect(try !home.verifiedHomeRows(GuideFocus(picker:true,top:122,bottom:192)), "a profile is never a Guide tab")
        expect(try !home.verifiedHomeRows(GuideFocus(picker:false,top:134,bottom:180)), "a short action row cannot be Home")
        expect(draw { edge(108,312,350,46);edge(50,155,350,60) }.focus() == nil, "refuse two outlines")
        let picker = draw {
            edge(108,312,350,46)
            text("您是谁？",108,45,23)
            text("添加新用户",175,335,19)
            NSColor.white.setFill()
            NSRect(x:137,y:720-336,width:17,height:3).fill()
            NSRect(x:144,y:720-343,width:3,height:17).fill()
        }
        expect(picker.hasPlus(at:335), "add icon pixel check")
        let result = try picker.read(checkLogin:false)
        expect(result.confirmedRow != nil && result.plus, "Vision finds both picker title and a separate action label")
        let noIcon = draw {
            edge(108,312,350,46)
            text("您是谁？",108,45,23); text("添加新用户",175,335,19)
        }
        expect(try noIcon.read(checkLogin:false).confirmedRow == nil, "no confirmation on text alone")
        for link in [true,false] {
            let loginPage = draw {
                text("Microsoft   XBOX",50,130,20); text("登录",50,193,41); text("电子邮件或电话号码",64,272,18)
                text(link ? "www.microsoft.com/link" : "www.example.com/link",928,290,23)
                text("输入此代码",937,336,18)
                text(sample.value,938,377,31,spacing:5)
            }
            let reading = try loginPage.read(checkLogin:true)
            expect(link ? reading.page == .signIn && reading.code == sample : reading.code == nil, "Vision requires trusted prompt and nearby code")
        }
        expect(GuideImage(Data([3,6,8])) == nil, "unreadable input is not a frame")
        let untrusted = draw {
            text("登录", 940, 172, 36)
            text("www.microsoft.com/link",928,290,23)
            text("输入此代码",937,336,18)
            text(sample.value,938,377,31,spacing:5)
        }
        expect(try untrusted.read(checkLogin:true).code == nil, "link and prompt do not replace a verified left-hand sign-in page")
    }
}
