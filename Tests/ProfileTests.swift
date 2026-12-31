import Foundation
import AppKit

private let a = XboxTag("Harbor")!, b = XboxTag("云端玩家#1200")!, c = XboxTag("云端玩家#1201")!
private let console = "AAAABBBBCCCCDD"

@MainActor private final class TestLink: ProfileSession {
    var sessionGeneration = 8
    var info = StreamInfo(phase:"paused", keys:Dictionary(uniqueKeysWithValues:ProfileNavigator.bindings.map { ($0, "mapped") }),
                          console:true,ownerStop:.ready,accountReady:true)
    var list = [a,b,c]
    var index = 0
    var clock = 0.0
    var valid = true
    var active = false
    var mode = false
    var armed = 0
    var finishCount = 0
    var inputs = [ProfileStep]()
    var removed = [XboxTag]()
    var page: ProfileScreen?
    var promptOverride: XboxTag?
    var fail: ProfileStep?
    var change: ProfileStep?
    var freeze = false
    var reject = false
    var menu: [ProfileScreen] = []
    var readCount = 0
    var refresh = 0
    var fixture = console
    var previous: ProfileScreen?
    var stages = [ProfileNavigator.Stage]()
    var reports = [TaskProgress]()
    var beforeVerification: (() -> Void)?
    var afterConfirm: (() -> Void)?
    var transitionFrames = [ProfileScreen]()
    var pressHook: ((ProfileStep) -> Void)?
    func readPage() -> ProfileScreen {
        readCount += 1
        clock += 0.055
        if !transitionFrames.isEmpty { return transitionFrames.removeFirst() }
        return page ?? card()
    }
    func beginProfiles(_ id:Int,_ generation:Int,write:Bool) async -> String? {
        guard !reject else { return nil }
        active=true;mode=write
        return fixture
    }
    func accountFrame(_ id:Int,_ generation:Int) async -> Data? { Data([0]) }
    func accountValid(_ id:Int,_ generation:Int) async -> Bool { active && valid }
    func armProfiles(_ id:Int,_ generation:Int,count:Int) async -> Bool {
        guard active, mode, armed == 0 else {return false}
        armed=count
        return true
    }
    func endAccount(_ id:Int,_ generation:Int) { active=false;finishCount+=1 }
    func card() -> ProfileScreen {
        .cards(ProfileCard(tag:list[index],left:index>0,right:index+1<list.count,signedIn:true))
    }
    func profileStep(_ step: ProfileStep, _ id: Int, _ generation: Int, row:Int) async -> StepResult {
        if refresh > 0 {refresh-=1;return .refresh}
        inputs.append(step)
        pressHook?(step)
        if fail == step { return .stopped }
        if change == step { sessionGeneration+=1 }
        if freeze { return .sent }
        if !menu.isEmpty { page=menu.removeFirst();return .sent }
        switch step {
        case .left: index-=1;page=nil
        case .right: index+=1;page=nil
        case .inspect:
            precondition(mode && armed > 0 && row == 510)
            page = .prompt(promptOverride ?? list[index],remove:false)
        case .selectRemove:
            precondition(mode && armed > 0 && row == 518 && page == .prompt(list[index],remove:false))
            page = .prompt(list[index],remove:true)
        case .confirm:
            precondition(mode && armed > 0 && row == 518 && page == .prompt(list[index],remove:true))
            removed.append(list.remove(at:index))
            index=max(0,list.count-1)
            armed-=1
            page=nil
            afterConfirm?()
        default: break
        }
        return .sent
    }

    func run(_ purpose: ProfilePurpose, _ prefs: UserDefaults, answer: (ProfileReview)->ProfileReview.Choice = { _ in fatalError("Unexpected account review") }) async -> ProfileResult {
        let nav=ProfileNavigator(self,id:1,generation:8,defaults:prefs,permitted:{self.valid},progress:{ stage in
                  self.stages.append(stage)
                  if stage == .verifyingProfiles { self.beforeVerification?() }
              },
              report:{ self.reports.append($0) },
              recognize:{ _ in self.readPage() },
              pause:{self.clock+=Double($0)/1000},clock:{self.clock})
        return await nav.run(purpose) { answer($0) }
    }
}

@MainActor @main private enum Tests {
    static var checks=0
    static func verify(_ ok:Bool,_ message:String) {
        checks+=1
        if !ok { print("FAIL profile",message);exit(1) }
    }
    // Render the settings rail and the two right-column labels in memory.
    // No actual account names or console screenshots are needed.
    static func settings(_ column: Int, _ row: Int, removeLabel: String = "删除帐户",
                         labelY: Int = 467, duplicate: Bool = false) -> ProfileScreen? {
        let image=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:1280,pixelsHigh:720,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
            bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:image)!
        NSColor(calibratedWhite:0.08,alpha:1).setFill()
        NSRect(x:0,y:0,width:1280,height:720).fill()
        let focus=NSColor(calibratedRed:0.16,green:0.79,blue:0.24,alpha:1)
        focus.setFill()
        NSRect(x:column < 0 ? 0 : 316,y:720-273,width:column < 0 ? 321 : 5,height:44).fill()
        func tile(_ x:Int,_ y:Int) {
            focus.setStroke()
            let path=NSBezierPath(rect:NSRect(x:376+303*x,y:720-123-99*y-95,width:299,height:95))
            path.lineWidth=3
            path.stroke()
        }
        if column >= 0 { tile(column,row) }
        if duplicate { tile(0,0) }
        for (s,x,y) in [("常规",75,206),("帐户",75,251),("系统",75,296),("家庭设置",750,369),
                         (removeLabel,750,labelY)] {
            let attrs:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:19),.foregroundColor:NSColor.white]
            let str=s as NSString
            str.draw(at:NSPoint(x:CGFloat(x),y:720-CGFloat(y)-str.size(withAttributes:attrs).height/2),withAttributes:attrs)
        }
        NSGraphicsContext.restoreGraphicsState()
        let data=image.representation(using:.jpeg,properties:[.compressionFactor:0.92])!
        return try? GuideImage(data)?.profileScreen()
    }
    static func main() async {
        let name="local.xsc.fixture."+UUID().uuidString
        let d=UserDefaults(suiteName:name)!
        defer { d.removePersistentDomain(forName:name) }
        let store=ProfileStore(console:console,defaults:d)!
        verify(store.value == nil,"default has never been reviewed")
        verify(ProfileStore(console:"xcloud",defaults:d) == nil,"no cloud storage")
        for raw in ["", "x…", "a...", "foo#","##1234","foo#A000","foo#1","foo#0000000","e@mail.test","g\nname","a#111#22","a/2","a\u{202E}x"] {
            verify(XboxTag(raw) == nil,"reject malformed ID")
        }
        verify(XboxTag("云端玩家 ＃ 1200") == b && b != c, "suffix is part of identity")
        verify(GuideImage.confirmationTag("将 云端玩家#1200 从此 XBOX 主机移除?") == b, "full prompt identity")
        verify(GuideImage.confirmationTag("Remove Harbor from this Xbox?") == a, "English title")
        verify(GuideImage.confirmationTag("将 云端玩家… 从此 XBOX 主机移除？") == nil, "no truncation")
        verify(GuideImage.confirmationTag("删除云端玩家#1200") == nil,"no inferred route")
        verify(GuideImage.reconcileMultilingual(b,b) == b,"both multilingual crops agree")
        verify(GuideImage.reconcileMultilingual(b,XboxTag("云玩家#1200")) == nil,"reject a dropped character with the same suffix")
        verify(GuideImage.reconcileMultilingual(b,c) == nil,"same player name with different discriminator")
        verify(GuideImage.reconcileMultilingual(b,nil) == nil,"missing second crop cannot grant selection")
        let slim = XboxTag("Lighthouse#1122")!
        let other = XboxTag("Lighth0use#1122")!
        verify(GuideImage.reconcileLatin(other,slim,slim) == slim, "two Latin readings agree")
        verify(GuideImage.reconcileLatin(slim,other,slim) == nil, "disagreeing Latin reads stop")
        verify(GuideImage.reconcileLatin(slim,other,nil) == nil, "no incomplete read")
        verify(GuideImage.reconcileLatin(XboxTag("Lighthouse#1123")!,slim,slim) == nil,"never change a suffix")
        verify(GuideImage.reconcileLatin(XboxTag("Lighthouse")!,slim,slim) == nil,"never invent a suffix")
        let first=TestLink()
        verify(await first.run(.logout,d) == .reviewFirst && first.inputs.isEmpty,"empty defaults block logout")
        verify(ProfileReview(purpose:.whitelist,tags:[a,a],store:store) == nil,"duplicate ID")
        let reader=TestLink()
        reader.index=1
        let saved = await reader.run(.whitelist,d) { review in
            verify(review.tags == [a,b,c] && review.keep.isEmpty,"read all from middle")
            for payload:[String:Any] in [
                ["nonce":"wrong","action":"save","keep":[1]],
                ["nonce":review.nonce,"action":"approve"],
                ["nonce":review.nonce,"action":"save","keep":[-1]],
                ["nonce":review.nonce,"action":"save","keep":[3]],
                ["nonce":review.nonce,"action":"save","keep":[true]],
                ["nonce":review.nonce,"action":"save","keep":[1,1]],
                ["nonce":review.nonce,"action":"save","keep":[1],"extra":0]
            ] { verify(review.choice(payload)==nil,"reject stale or malformed choice") }
            return review.choice(["nonce":review.nonce,"action":"save","keep":[0,1]])!
        }
        verify(saved == .saved(2) && reader.removed.isEmpty && !reader.mode,"whitelist has no delete permission")
        verify(reader.reports == [.settings,.reading,.read(1),.read(2),.read(3),.saving],
               "whitelist reports only real reads and saving")
        verify(store.value == Set([store.id(a),store.id(b)]),"multiple keep")
        verify(ProfileStore(console:console.lowercased(),defaults:d)?.value == store.value,"persistent console binding")
        verify(ProfileStore(console:"111122223333",defaults:d)?.value == nil,"separate consoles")
        let fields=String(describing:d.persistentDomain(forName:name) ?? [:])
        verify(!fields.contains(a.label) && !fields.contains(b.label) && !fields.contains(console), "raw identities not persisted")
        let edit=TestLink()
        verify(await edit.run(.whitelist,d) { r in
            verify(r.keep == [0,1],"existing selections shown")
            return .save([1])
        } == .saved(1),"remove from whitelist")
        let plan = ProfileReview(purpose:.logout,tags:[a,b,c],store:store)!
        verify(plan.keep == [1] && plan.targets == [a,c],"exact local removal plan")
        for action in ["approve","save","cancel"] {
            verify(plan.choice(["nonce":plan.nonce,"action":action]) == nil,"legacy callbacks cannot change a direct request")
        }
        let handoff=TestLink()
        handoff.beforeVerification={handoff.valid=false}
        verify(await handoff.run(.logout,d) == .canceled && handoff.armed == 0 && handoff.removed.isEmpty,"disconnect before revalidation cannot arm")
        for ordering in [[a,b,c],[b,c,a],[c,a,b]] {
            let x=TestLink()
            x.list=ordering
            x.index=2
            let status = await x.run(.logout,d)
            verify(x.stages == [.openingSettings,.readingProfiles,.verifyingProfiles,.removingProfiles],"direct request skips only interactive review")
            verify(x.reports == [.settings,.reading,.read(1),.read(2),.read(3),
                .logout(done:0,total:2),.logout(done:1,total:2),.logout(done:2,total:2)],
                "count actual targets, never recount during verification")
            verify(status == .removed(2) && x.list == [b] && Set(x.removed)==Set([a,c]),"verified removal, protected suffix and changed positions")
            verify(x.inputs.filter{$0 == .confirm}.count == 2 && x.finishCount==1 && !x.active,"one confirmation per account and cleanup")
        }
        // Each scenario starts with one protected and one removable profile.
        // The control flow after Confirm must never select a second account.
        let homeRoute: [ProfileScreen] = [.guide(.home,157,nil), .guide(.people,190,nil),
            .guide(.chats,190,nil), .guide(.activity,180,nil), .guide(.capture,169,nil),
            .guide(.profile,401,400), .sidebar(206,251), .sidebar(251,251), .grid(0,0),
            .grid(1,0), .grid(1,1), .grid(1,2), .grid(1,3)]
        let returns: [(ProfileScreen, [ProfileScreen])] = [
            (.grid(1,3), []), (.grid(0,2), [.grid(1,2),.grid(1,3)]),
            (.sidebar(206,251), [.sidebar(251,251),.grid(0,2),.grid(1,2),.grid(1,3)]),
            (.outside,homeRoute), (.guide(.profile,401,400),[.grid(1,3)])
        ]
        for (returned,route) in returns {
            let x=TestLink()
            x.list=[b,a]
            x.afterConfirm={ [unowned x] in
                x.page=returned
                x.menu=route+[x.card()]
            }
            let result=await x.run(.logout,d)
            verify(result == .removed(1) && x.list == [b], "one verified removal after return to \(returned)")
            verify(x.reports.suffix(2) == [.logout(done:0,total:1),.logout(done:1,total:1)],"post-removal count advances exactly once")
            verify(x.inputs.filter{$0 == .confirm}.count == 1 && x.inputs.filter{$0 == .inspect}.count == 1 &&
                   x.inputs.filter{$0 == .guide}.count <= 1 && x.inputs.last == .openAccounts,
                   "post-removal navigation only inspects the account list")
        }
        let delayed=TestLink()
        delayed.list=[a,b]
        delayed.afterConfirm={ [unowned delayed] in
            delayed.transitionFrames = Array(repeating:.outside,count:7) + Array(repeating:.unknown,count:4)
            delayed.page = .grid(1,3)
            delayed.menu = [.grid(1,3),.grid(1,2),.grid(1,3),delayed.card()]
        }
        verify(await delayed.run(.logout,d) == .removed(1),"settings consumes the first open during animation")
        verify(!delayed.inputs.contains(.guide) && delayed.inputs.suffix(4) == [.openAccounts,.up,.down,.openAccounts] &&
               delayed.inputs.filter{$0 == .confirm}.count == 1,"unchanged settings tile requires a focus change before reopening")
        let staleCard=TestLink()
        staleCard.list=[b,a]
        staleCard.afterConfirm={ [unowned staleCard] in
            staleCard.transitionFrames=Array(repeating:.cards(ProfileCard(tag:b,left:false,right:true,signedIn:true)),count:5)
        }
        verify(await staleCard.run(.logout,d) == .removed(1) && staleCard.inputs.last == .confirm,
               "wait for the last neighbour to disappear before counting")
        let noEvidence=TestLink()
        noEvidence.list=[b,a]
        noEvidence.afterConfirm={ [unowned noEvidence] in noEvidence.page = .unknown }
        verify(await noEvidence.run(.logout,d) == .incomplete(0) && noEvidence.inputs.last == .confirm &&
               noEvidence.reports.last == .logout(done:0,total:1),"an unreadable screen is not success")
        let unchanged=TestLink()
        unchanged.list=[b,a]
        unchanged.afterConfirm={ [unowned unchanged] in
            unchanged.list=[b,a];unchanged.index=1
            unchanged.page = .grid(1,3);unchanged.menu = [unchanged.card()]
        }
        verify(await unchanged.run(.logout,d) == .incomplete(0) && unchanged.inputs.filter{$0 == .confirm}.count == 1,
               "the target is still present, never resubmit")
        let unknownPrompt=TestLink()
        unknownPrompt.list=[a,b]
        unknownPrompt.afterConfirm={ [unowned unknownPrompt] in unknownPrompt.page = .prompt(b,remove:true) }
        verify(await unknownPrompt.run(.logout,d) == .incomplete(0) && unknownPrompt.inputs.last == .confirm,
               "a different confirmation cannot receive input while checking the result")
        let stranded=TestLink()
        stranded.list=[a,b]
        stranded.afterConfirm={ [unowned stranded] in stranded.page = .grid(1,3) }
        verify(await stranded.run(.logout,d) == .incomplete(0) && stranded.inputs.suffix(2) == [.openAccounts,.up] &&
               stranded.inputs.filter{$0 == .confirm}.count == 1,"no repeat on frozen settings")
        let changedDuring=TestLink()
        changedDuring.list=[a,b]
        changedDuring.afterConfirm={ [unowned changedDuring] in
            changedDuring.page = .outside; changedDuring.menu=homeRoute+[changedDuring.card()]
        }
        changedDuring.pressHook={ [unowned changedDuring] step in if step == .guide {changedDuring.sessionGeneration+=1} }
        verify(await changedDuring.run(.logout,d) == .incomplete(0) && changedDuring.inputs.last == .guide,
               "the recovery Guide cannot navigate a different console")
        let alone=TestLink()
        alone.list=[b]
        verify(await alone.run(.logout,d){_ in fatalError()} == .allProtected && alone.inputs.isEmpty,"nothing to remove")
        verify(alone.reports == [.settings,.reading,.read(1)],"no invented target for protected roster")
        let missing=TestLink()
        missing.list=[a,c]
        verify(await missing.run(.logout,d){_ in fatalError()} == .reviewFirst && missing.removed.isEmpty,"unknown or changed protected ID")
        let inserted=TestLink()
        inserted.beforeVerification={ inserted.list=[XboxTag("other")!,b,c] }
        verify(await inserted.run(.logout,d) == .changed &&
               inserted.armed==0 && inserted.removed.isEmpty,"roster changes between scans")
        let swapped=TestLink()
        swapped.beforeVerification={ swapped.list=[b,a,c] }
        verify(await swapped.run(.logout,d) == .changed &&
               swapped.armed==0,"reorder between scans")
        let wrong=TestLink()
        wrong.promptOverride=b
        verify(await wrong.run(.logout,d) == .menu && !wrong.inputs.contains(.selectRemove) &&
               !wrong.inputs.contains(.confirm),"different suffix on final dialog")
        let after=TestLink()
        after.afterConfirm={after.valid=false}
        verify(await after.run(.logout,d) == .incomplete(0) && after.removed.count==1,"interrupted result never resubmitted")
        verify(after.reports.last == .logout(done:0,total:2), "a submitted but unverified action never increments the count")
        after.afterConfirm=nil
        let partial=TestLink()
        partial.afterConfirm={if partial.removed.count==2 { partial.valid=false }}
        verify(await partial.run(.logout,d) == .incomplete(1) && partial.reports.last == .logout(done:1,total:2),
               "partial result preserves only independently verified removals")
        partial.afterConfirm=nil
        for step:ProfileStep in [.right,.left,.inspect,.selectRemove,.confirm] {
            let test=TestLink()
            test.fail=step
            let result=await test.run(.logout,d)
            verify(result == (step == .confirm ? .incomplete(0) : .canceled) && test.removed.isEmpty, "interruption at \(step)")
        }
        for binding in ProfileNavigator.bindings {
            let x=TestLink()
            x.info.keys.removeValue(forKey:binding)
            verify(await x.run(.logout,d) == .mapping && !x.active && x.inputs.isEmpty,"missing mapping")
        }
        for phase in ["waiting","idle","connecting","stopping"] {
            let x=TestLink();x.info.phase=phase
            verify(await x.run(.whitelist,d) == .noStream && x.inputs.isEmpty,"inactive stream")
            verify(await x.run(.logout,d) == .noStream && x.inputs.isEmpty && !x.active,"no passive logout without a stream")
        }
        let cloud=TestLink();cloud.info.console=false
        verify(await cloud.run(.logout,d) == .noStream && cloud.inputs.isEmpty,"no cloud")
        let duplicate=TestLink();duplicate.list=[a,b,a]
        verify(await duplicate.run(.logout,d) == .changed && duplicate.removed.isEmpty,"duplicate cannot proceed")
        let frozen=TestLink();frozen.freeze=true
        verify(await frozen.run(.logout,d) == .menu && frozen.inputs==[.right],"unchanged frame cannot trigger repeated moves")
        let menu=TestLink()
        menu.page = .outside
        menu.menu = [.guide(.home,157,nil), .guide(.people,190,nil), .guide(.chats,190,nil),
          .guide(.activity,180,nil), .guide(.capture,169,nil), .guide(.profile,190,400), .guide(.profile,261,400),
          .guide(.profile,321,400),.guide(.profile,401,400), .sidebar(206,251), .sidebar(251,251), .grid(0,0),
          .grid(1,0), .grid(1,1), .grid(1,2), .grid(1,3), menu.card()]
        menu.refresh=1
        verify(await menu.run(.whitelist,d){_ in .cancel} == .canceled && menu.inputs.filter{$0 == .guide}.count==1 &&
               menu.inputs.suffix(3) == [.openAccounts,.right,.right] && !menu.inputs.contains(.inspect), "full read-only route")
        let blocked=TestLink();blocked.page = .prompt(c,remove:true)
        verify(await blocked.run(.logout,d) == .menu && blocked.inputs.isEmpty,"pre-existing dialog never confirmed")
        let old=TestLink()
        old.beforeVerification={ _=store.save([b,c]) }
        verify(await old.run(.logout,d) == .changed && old.armed==0,"changed protection snapshot")
        let changedSession=TestLink()
        changedSession.beforeVerification={ changedSession.sessionGeneration+=1 }
        verify(await changedSession.run(.logout,d) == .canceled && changedSession.armed==0 && changedSession.removed.isEmpty,
               "new console stream cannot inherit removal")
        let noList=TestLink()
        noList.fixture="444455556666"
        verify(await noList.run(.logout,d) == .reviewFirst && noList.inputs.isEmpty, "a different console needs its own list")
        let emptyList=TestLink()
        verify(await emptyList.run(.whitelist,d){_ in .save([])} == .saved(0) && emptyList.removed.isEmpty,
               "intentionally saving an empty list never removes profiles")
        let last=TestLink();last.list=[a]
        verify(await last.run(.logout,d) == .incomplete(0) && last.removed == [a] && last.inputs.filter{$0 == .confirm}.count == 1,
               "unverifiable last profile is never reported as success or retried")
        verify(emptyList.reports.last == .saving && last.reports.last == .logout(done:0,total:1),
               "saving a selection and removing the last profile have separate progress")
        verify(first.reports.isEmpty && noList.reports.isEmpty, "missing records never report removal")
        verify(settings(1,3) == .grid(1,3),"Vision recognizes selected remove accounts tile")
        verify(settings(1,2) == .grid(1,2),"Vision distinguishes family settings from remove accounts")
        verify(settings(0,2) == .grid(0,2),"Vision distinguishes left column from right column")
        verify(settings(-1,0) == .sidebar(251,251),"Vision recognizes account rail focus")
        verify(settings(1,3,removeLabel:"登录设置") != .grid(1,3),"wrong settings label cannot select the tile")
        verify(settings(1,3,duplicate:true) != .grid(1,3),"two focused tiles cannot authorize open")
        verify(settings(1,3,labelY:432) != .grid(1,3),"misplaced account label cannot authorize open")
        verify(!ProfileResult.incomplete(0).messages.0.contains("移除 0"),"uncertain result never claims zero removed")
        print("PASS profile checks:",checks)
    }
}
