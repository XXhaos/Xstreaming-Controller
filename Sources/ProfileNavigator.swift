import Foundation

@MainActor protocol ProfileSession: AnyObject {
    var info: StreamInfo { get }
    var sessionGeneration: Int { get }
    func beginProfiles(_ id: Int, _ generation: Int, write: Bool) async -> String?
    func accountFrame(_ id: Int, _ generation: Int) async -> Data?
    func accountValid(_ id: Int, _ generation: Int) async -> Bool
    func armProfiles(_ id: Int, _ generation: Int, count: Int) async -> Bool
    func profileStep(_ step: ProfileStep, _ id: Int, _ generation: Int, row: Int) async -> StepResult
    func endAccount(_ id: Int, _ generation: Int)
}
extension StreamLink: ProfileSession {}

enum ProfileResult: Error, Equatable {
    case saved(Int), removed(Int), allProtected
    case noStream, mapping, menu, changed, reviewFirst, canceled, timeout, storage
    case incomplete(Int)
    var messages: (String,String) {
        switch self {
        case .saved(let n):return ("已保存白名单，保护 \(n) 个账号。","Whitelist saved. \(n) protected.")
        case .removed(let n):return ("已从这台 Xbox 移除 \(n) 个账号，已复核剩余名单。","Removed \(n) profiles from this Xbox. Remaining list verified.")
        case .allProtected:return ("已全部列入白名单，无需移除。","All profiles are protected.")
        case .noStream:return ("需要已连接的 Xbox 主机串流。","An active Xbox console stream is required.")
        case .mapping:return ("请在原版映射 Guide、RB、十字键、A 和 B。","Map Guide, RB, D-pad, A and B in XStreaming.")
        case .menu:return ("无法核对主机菜单或完整 ID，已停止。请从 Xbox 主页重试。","Could not verify the menu or full gamertag. Retry from Xbox Home.")
        case .changed:return ("账号或页面发生变化，已停止。请重新核对白名单。","The list or screen changed. Review the whitelist again.")
        case .reviewFirst:return ("请先打开「白名单」，核对要保留的账号并保存。","Review and save the whitelist first.")
        case .canceled:return ("账号操作已取消。","Account operation canceled.")
        case .timeout:return ("账号操作超时，请核对主机。","Profile operation timed out. Check the console.")
        case .storage:return ("未能保存白名单，请重试。","Could not save the whitelist.")
        case .incomplete(0):return ("移除结果未确认，账号可能已经移除。请打开“白名单”核对剩余资料，不要重复移除。","Removal could not be verified. Check the remaining profiles in Whitelist before taking further action.")
        case .incomplete(let n):return ("已核实移除 \(n) 个，操作未全部确认。请查看主机，不会重试。","\(n) removals verified. Check the console. No automatic retry.")
        }
    }
}

@MainActor final class ProfileNavigator {
    static let bindings = ["Nexus","RightShoulder","DPadLeft","DPadRight","DPadDown","DPadUp","A","B"]
    enum Stage: String { case openingSettings, readingProfiles, reviewingProfiles, verifyingProfiles, removingProfiles }
    private let link: ProfileSession
    private let id: Int, generation: Int
    private let permission: () -> Bool
    private let progress: (Stage) -> Void
    private let report: (TaskProgress) -> Void
    private let recognize: (Data) async -> ProfileScreen?
    private let pause: (Int) async -> Void
    private let clock: () -> Double
    private let defaults: UserDefaults
    private var deadline = 0.0
    private var presses = 0
    private var submitted = false
    private var completed = 0
    private var active = false

    init(_ link: ProfileSession, id: Int, generation: Int,
         defaults: UserDefaults = .standard, permitted: @escaping () -> Bool,
         progress: @escaping (Stage) -> Void,
         report: @escaping (TaskProgress) -> Void = { _ in },
         recognize: @escaping (Data) async -> ProfileScreen? = { data in
            await Task.detached(priority:.userInitiated) {
                autoreleasepool { try? GuideImage(data)?.profileScreen() }
            }.value
         },
         pause: @escaping (Int) async -> Void = { try? await Task.sleep(nanoseconds:UInt64($0)*1_000_000) },
         clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.link=link; self.id=id; self.generation=generation
        self.defaults=defaults; self.permission=permitted; self.progress=progress; self.report=report
        self.recognize=recognize; self.pause=pause; self.clock=clock
    }

    private func check() throws {
        guard !Task.isCancelled, permission(), link.info.canNavigate, link.sessionGeneration == generation
        else { throw ProfileResult.canceled }
        guard clock() < deadline, presses < 500 else { throw ProfileResult.timeout }
    }

    func valid() async -> Bool {
        guard (try? check()) != nil, await link.accountValid(id,generation) else { return false }
        return (try? check()) != nil
    }

    private func agrees(_ a: ProfileScreen, _ b: ProfileScreen) -> Bool {
        switch (a,b) {
        case (.guide(let p,let x,let t),.guide(let q,let y,let u)):
            return p == q && abs(x-y) < 5 && abs((t ?? 0)-(u ?? 0)) < 5
        case (.cards(let x),.cards(let y)):
            return x.tag == y.tag && x.left == y.left && x.right == y.right
        default:return a == b
        }
    }

    /// Require distinct, fresh decoded frames. A transition frame cannot
    /// authorize a press. Do not infer an end of a list from a timeout.
    private func observe(seconds: Double = 7, accept: (ProfileScreen) -> Bool) async throws -> ProfileScreen {
        let until = min(deadline,clock()+seconds)
        var last: ProfileScreen?
        var count = 0
        while clock() < until {
            try check()
            guard let data = await link.accountFrame(id,generation) else {
                guard await valid() else { throw ProfileResult.canceled }
                await pause(74); continue
            }
            guard let page = await recognize(data) else { throw ProfileResult.menu }
            guard await valid() else { throw ProfileResult.canceled }
            if page != .unknown && accept(page) {
                count = last.map { agrees($0,page) } == true ? count+1 : 1
                last = page
                if count >= (page == .outside ? 3 : 2) { return page }
            } else { last=nil; count=0 }
            await pause(72)
        }
        throw ProfileResult.menu
    }

    private func press(_ step: ProfileStep, at page: ProfileScreen, row: Int = 0) async throws {
        // Only a rejection explicitly made before any input allows a retry.
        for _ in 0..<4 {
            try check()
            guard await valid() else { throw ProfileResult.canceled }
            if step == .confirm { submitted = true }
            switch await link.profileStep(step,id,generation,row:row) {
            case .sent:
                presses += 1
                await pause(step == .confirm ? 800 : step == .openSettings || step == .guide ? 420 : 245)
                return
            case .stopped: throw ProfileResult.canceled
            case .refresh:
                if step == .confirm { submitted=false }
                _ = try await observe { self.agrees($0,page) }
            }
        }
        throw ProfileResult.changed
    }

    // A removal can return to any Settings tile or close Settings entirely.
    // Re-entry only opens the list. It never selects a profile, arms another
    // removal or retries the destructive confirmation.
    private func enterList(_ original: ProfileScreen, reviewing: Bool = false) async throws -> ProfileCard {
        var page = original
        var tabs = Set<GuidePage>()
        for _ in 0..<32 {
            let from = page
            switch from {
            case .cards(let card):return card
            case .outside where presses == 0 || (reviewing && submitted):
                try await press(.guide,at:from)
                page = try await observe(seconds:35) { if case .guide = $0 { return true }; return false }
            case .guide(let tab,let row,let target):
                if tab != .profile {
                    guard tabs.insert(tab).inserted, tabs.count <= 5 else { throw ProfileResult.menu }
                    try await press(.nextTab,at:from,row:row)
                    page = try await observe { if case .guide(let next,_,_) = $0 { return next != tab }; return false }
                } else if let target, abs(row-target) <= 7 {
                    try await press(.openSettings,at:from,row:row)
                    page = try await observe(seconds:14) {
                        switch $0 { case .sidebar,.grid,.cards:return true; default:return false }
                    }
                } else if let target {
                    try await press(row < target ? .down : .up,at:from,row:row)
                    page = try await observe {
                        guard case .guide(.profile,let next,let dest) = $0, let dest, abs(target-dest)<6 else { return false }
                        return (35...100).contains((next-row)*(row<target ? 1 : -1))
                    }
                } else { throw ProfileResult.menu }
            case .sidebar(let row,let target):
                if row == target {
                    try await press(.right,at:from)
                    page = try await observe { if case .grid = $0 { return true }; return false }
                } else {
                    try await press(row<target ? .down : .up,at:from)
                    page = try await observe {
                        guard case .sidebar(let next,let dest) = $0, dest == target else { return false }
                        return (35...77).contains((next-row)*(row<target ? 1 : -1))
                    }
                }
            case .grid(let col,let row):
                if col == 1 && row == 3 {
                    try await press(.openAccounts,at:from,row:467)
                    let opened = clock()
                    page = try await observe(seconds:12) {
                        if case .cards = $0 { return true }
                        // Settings sometimes ignores input while the account
                        // database is refreshing. Only a fresh, unchanged tile
                        // after a grace period permits the focus check below.
                        return reviewing && self.clock() - opened >= 4 && $0 == from
                    }
                    if page == from {
                        try await press(.up,at:from)
                        let above = try await observe { $0 == .grid(1,2) }
                        try await press(.down,at:above)
                        let back = try await observe { $0 == from }
                        try await press(.openAccounts,at:back,row:467)
                        page = try await observe(seconds:12) { if case .cards = $0 { return true }; return false }
                    }
                } else {
                    try await press(col == 0 ? .right : .down,at:from)
                    let expected = ProfileScreen.grid(1,col == 0 ? row : row+1)
                    page = try await observe { $0 == expected }
                }
            default: throw ProfileResult.menu
            }
        }
        throw ProfileResult.menu
    }

    private func move(from old: ProfileCard, right: Bool) async throws -> ProfileCard {
        guard right ? old.right : old.left else { throw ProfileResult.changed }
        try await press(right ? .right : .left,at:.cards(old))
        let next = try await observe { page in
            guard case .cards(let c) = page else { return false }
            return c.tag != old.tag && (right ? c.left : c.right)
        }
        guard case .cards(let card) = next else { throw ProfileResult.menu }
        return card
    }

    private func scan(from initial: ProfileCard, showCount: Bool = false) async throws -> ([XboxTag],ProfileCard) {
        var card=initial, visited=Set<XboxTag>()
        while card.left {
            guard visited.insert(card.tag).inserted, visited.count < 40 else { throw ProfileResult.changed }
            card = try await move(from:card,right:false)
        }
        var tags = [card.tag]
        if showCount { report(.read(1)) }
        while card.right {
            guard tags.count < 40 else { throw ProfileResult.changed }
            card = try await move(from:card,right:true)
            guard !tags.contains(card.tag) else { throw ProfileResult.changed }
            tags.append(card.tag)
            if showCount { report(.read(tags.count)) }
        }
        guard visited.isSubset(of:Set(tags)) else { throw ProfileResult.changed }
        return (tags,card)
    }

    private func remove(_ card: ProfileCard, protected: Set<String>, store: ProfileStore) async throws {
        let tag = card.tag
        guard !protected.contains(store.id(tag)), store.value == protected else { throw ProfileResult.changed }
        try await press(.inspect,at:.cards(card),row:510)
        let cancel = ProfileScreen.prompt(tag,remove:false)
        _ = try await observe { $0 == cancel }
        guard store.value == protected else { throw ProfileResult.changed }
        try await press(.selectRemove,at:cancel,row:518)
        let choice = ProfileScreen.prompt(tag,remove:true)
        _ = try await observe { $0 == choice }
        guard store.value == protected else { throw ProfileResult.changed }
        try await press(.confirm,at:choice,row:518)
    }

    private func remainingRoster(_ expected: Set<XboxTag>, store: ProfileStore,
                                 protected: Set<String>) async throws -> ([XboxTag], ProfileCard) {
        guard submitted, !expected.isEmpty, store.value == protected else { throw ProfileResult.changed }
        let start = clock()
        func plausible(_ card: ProfileCard) -> Bool {
            // Adjacent portraits can linger during the carousel animation.
            // Do not navigate on a stale edge or count a missing account yet.
            expected.contains(card.tag) && (card.left || card.right) == (expected.count > 1)
        }
        let landing = try await observe(seconds:22) { page in
            let elapsed = self.clock() - start
            switch page {
            case .cards(let card): return plausible(card)
            case .grid, .sidebar, .guide: return elapsed >= 0.65
            case .outside: return elapsed >= 2.5
            case .unknown, .prompt: return false
            }
        }
        guard store.value == protected else { throw ProfileResult.changed }
        var initial = try await enterList(landing,reviewing:true)
        if !plausible(initial) {
            let settled = try await observe(seconds:8) {
                if case .cards(let card) = $0 { return plausible(card) }
                return false
            }
            guard case .cards(let card) = settled else { throw ProfileResult.changed }
            initial = card
        }
        let (roster,last) = try await scan(from:initial)
        guard roster.count == expected.count, Set(roster) == expected,
              Set(roster.map(store.id)).isSuperset(of:protected), store.value == protected,
              await valid(), store.value == protected else { throw ProfileResult.changed }
        return (roster,last)
    }

    private func execute(_ mode: ProfilePurpose, _ store: ProfileStore,
                         review: (ProfileReview) async -> ProfileReview.Choice) async throws -> ProfileResult {
        let snapshot = store.value
        if mode == .logout && snapshot == nil { return .reviewFirst }
        progress(.openingSettings)
        report(.settings)
        let start = try await observe(seconds:11) { $0 != .unknown }
        let initial = try await enterList(start)
        progress(.readingProfiles)
        report(.reading)
        let (tags, last) = try await scan(from:initial, showCount:true)
        guard store.value == snapshot else { return .changed }
        guard let proposal = ProfileReview(purpose:mode,tags:tags,store:store) else { return .reviewFirst }
        if mode == .logout && proposal.targets.isEmpty { return .allProtected }
        // Only the whitelist editor exchanges a proposal. A logout has already
        // been requested by two toolbar clicks or the paired owner's command.
        var selection: Set<Int>?
        if mode == .whitelist {
            progress(.reviewingProfiles)
            guard case .save(let selected) = await review(proposal),
                  selected.allSatisfy(tags.indices.contains) else { return .canceled }
            selection = selected
            report(.saving)
        } else {
            report(.logout(done:0, total:proposal.targets.count))
        }
        progress(.verifyingProfiles)
        guard await valid() else { return .canceled }
        guard store.value == snapshot else { return .changed }
        let page = try await observe { self.agrees($0,.cards(last)) }
        guard store.value == snapshot else { return .changed }
        if let selected = selection {
            let list = selected.sorted().map { tags[$0] }
            guard store.save(list) else { return .storage }
            return .saved(list.count)
        }
        guard mode == .logout, let protected = snapshot, case .cards(let end) = page else { return .canceled }
        var (current,card) = try await scan(from:end)
        guard current == tags, store.value == protected, await valid(),
              await link.armProfiles(id,generation,count:proposal.targets.count) else { return .changed }
        // Arming invalidates the previous sample in the renderer.
        _ = try await observe { self.agrees($0,.cards(card)) }
        let planned = Set(proposal.targets)
        progress(.removingProfiles)
        for tag in proposal.targets.reversed() {
            guard planned.contains(tag), current.contains(tag), !protected.contains(store.id(tag)),
                  store.value == protected else { throw ProfileResult.changed }
            var index = current.count-1
            while card.tag != tag {
                guard index > 0 else { throw ProfileResult.changed }
                index -= 1
                card = try await move(from:card,right:false)
                guard card.tag == current[index] else { throw ProfileResult.changed }
            }
            try await remove(card,protected:protected,store:store)
            let remaining = Set(current).subtracting([tag])
            (current,card) = try await remainingRoster(remaining,store:store,protected:protected)
            completed += 1
            submitted = false
            // Count only after re-reading the remaining roster, never on A.
            report(.logout(done:completed, total:proposal.targets.count))
        }
        return .removed(completed)
    }

    func run(_ mode: ProfilePurpose, review: (ProfileReview) async -> ProfileReview.Choice) async -> ProfileResult {
        guard !active, link.info.canNavigate, generation == link.sessionGeneration else { return .noStream }
        guard Self.bindings.allSatisfy({ link.info.keys[$0]?.isEmpty == false }) else { return .mapping }
        active=true
        deadline=clock()+410
        defer { link.endAccount(id,generation) }
        do {
            try check()
            guard let console=await link.beginProfiles(id,generation,write:mode == .logout),
                  let store=ProfileStore(console:console,defaults:defaults) else { return .noStream }
            return try await execute(mode,store,review:review)
        } catch {
            if completed > 0 || submitted { return .incomplete(completed) }
            return error as? ProfileResult ?? .menu
        }
    }
}
