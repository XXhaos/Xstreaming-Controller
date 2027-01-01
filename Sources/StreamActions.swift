import Foundation

/// Both clicks must target the same action, overlay and player session.
/// Only one action can be pending. Never infer consent from clickCount.
struct ToolbarConfirmation {
    enum Action { case close, logout }
    private(set) var pending: Action?
    private var overlay = 0
    private var session = 0
    private var deadline: TimeInterval = 0
    var armed: Bool { pending != nil }
    mutating func cancel() { pending = nil; deadline = 0 }
    mutating func click(_ action: Action, overlay id: Int, session epoch: Int, at now: TimeInterval) -> Bool {
        if pending == action, overlay == id, session == epoch, now < deadline {
            cancel()
            return true
        }
        pending = action
        overlay = id
        session = epoch
        deadline = now + 3
        return false
    }
    mutating func expire(at now: TimeInterval) {
        if now >= deadline { cancel() }
    }
}

struct QuitIntent {
    struct Page: Equatable {
        let id: String
        let route: String
        // The official app can change consoles without changing its window.
        // Keep only a process-local comparison value, never the URL or ID.
        fileprivate let selection: Int?
    }
    let target: String
    private let original: Page?
    let until: TimeInterval
    let fromList: Bool
    private var leftAt: TimeInterval?
    private(set) var requested = false
    enum Next { case wait, terminate, cancel }
    init(target: String, now: TimeInterval, fromList: Bool = false, original: Page? = nil) {
        self.target = target
        self.original = original
        self.fromList = fromList
        until = now + 27
    }
    static func localPage(_ pages: [JSONObject]) -> Page? {
        let local = pages.filter { $0["type"] as? String == "page" && ($0["url"] as? String)?.hasPrefix("app://./") == true }
        guard local.count == 1, let current = local.first,
              let id = current["targetId"] as? String, !id.isEmpty,
              let url = current["url"] as? String, let route = InputFilter.route(url) else { return nil }
        let selections = route == "stream" ?
            URLComponents(string: url)?.queryItems?.filter { $0.name == "serverid" } ?? [] : []
        guard selections.isEmpty || (selections.count == 1 && selections.first?.value?.isEmpty == false) else { return nil }
        return Page(id:id, route:route, selection:selections.first?.value?.hashValue)
    }
    mutating func check(_ pages: [JSONObject], at now: TimeInterval) -> Next {
        guard now < until else { return .cancel }
        guard !requested else { return .wait }
        guard let page = Self.localPage(pages), page.id == target else { return .cancel }
        if page.route == "stream" {
            return !fromList && leftAt == nil && (original == nil || page == original) ? .wait : .cancel
        }
        guard page.route == "home" || page.route == "xcloud" else { return .cancel }
        // The normal callback navigates after stopStream. Its fallback sends
        // stopStream before navigating. Give that IPC time to drain as well.
        if leftAt == nil { leftAt = now }
        guard let leftAt, now - leftAt >= 1.5 else { return .wait }
        requested = true
        return .terminate
    }
}

/// The only actions available to the private account navigation session.
/// Selecting is distinct and requires a freshly verified focus row.
enum GuideStep: Int { case guide, next, down, up, select }
/// Distinct allowlist for a game menu. These indices are never accepted by
/// an account operation. Only quit may press A, once per request.
enum GameStep: Int {
    case guide, menu, down, up, quit, back, optionDown, optionUp, dismiss
    case closeInitialOptions, closeInitialTab, recoverGuide
}
/// Matches Web/lib/apex.ts. The launch path has no exit or profile actions.
enum ApexStep: Int {
    case guide, down, up, inspect, back, openRecent, library, seeAll
    case enterGrid, right, nextRow, left, openInstalled, play
    case leaveOptions, resume, menu, view, confirmSignOut, reopenGuide
    case closeInitialOptions, closeInitialTab
}
enum ProfileStep: Int {
    case guide, nextTab, up, down, left, right, openSettings, openAccounts, inspect, selectRemove, confirm, back
}
enum StepResult { case sent, refresh, stopped }
enum AccountStart { case ready, waiting, rejected }

/// This temporary intent exists only while a verified local bot request is
/// alive. Normal launches and all uses of the regular overlay remain passive.
struct SignInStart {
    enum Issue { case ambiguous, cloud, failed }
    let id = UUID()
    let script: String
    let deadline: TimeInterval
    let authorized: () -> Bool
    var preferredSince: TimeInterval?
    var sent = false
    var issue: Issue?
    func current(_ now: TimeInterval) -> Bool { !sent && issue == nil && now < deadline && authorized() }
    func allowConfigured(_ now: TimeInterval) -> Bool {
        if let preferredSince { return now - preferredSince >= 2.5 }
        return false
    }
    mutating func received(_ answer: String?, now: TimeInterval) {
        switch answer {
        case "configured":
            if preferredSince == nil { preferredSince = now }
            sent = false
        case "wait": sent = false
        case "choose": issue = .ambiguous
        case "started": sent = true
        default: issue = .failed
        }
    }
}
