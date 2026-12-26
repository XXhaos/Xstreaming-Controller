import Foundation

/// The second click must belong to the same overlay generation and arrive
/// before a monotonic deadline. Never infer a confirmation from clickCount.
struct CloseConfirmation {
    private var generation: Int?
    private var deadline: TimeInterval = 0
    var armed: Bool { generation != nil }
    mutating func cancel() { generation = nil; deadline = 0 }
    mutating func click(_ id: Int, at now: TimeInterval) -> Bool {
        if generation == id, now < deadline {
            cancel()
            return true
        }
        generation = id
        deadline = now + 3
        return false
    }
    mutating func expire(at now: TimeInterval) {
        if now >= deadline { cancel() }
    }
}

struct QuitIntent {
    let target: String
    let until: TimeInterval
    private var leftAt: TimeInterval?
    private var requested = false
    enum Next { case wait, terminate, cancel }
    init(target: String, now: TimeInterval) { self.target = target; until = now + 27 }
    mutating func check(_ pages: [JSONObject], at now: TimeInterval) -> Next {
        guard now < until else { return .cancel }
        guard !requested else { return .wait }
        let local = pages.filter { $0["type"] as? String == "page" && ($0["url"] as? String)?.hasPrefix("app://./") == true }
        guard local.count == 1, let current = local.first, current["targetId"] as? String == target,
              let url = current["url"] as? String else { return .cancel }
        if InputFilter.trustedStream(url) { return leftAt == nil ? .wait : .cancel }
        guard InputFilter.route(url) == "home" || InputFilter.route(url) == "xcloud" else { return .cancel }
        // The normal callback navigates after stopStream. Its fallback sends
        // stopStream before navigating. Give that IPC time to drain as well.
        if leftAt == nil { leftAt = now }
        guard let leftAt, now - leftAt >= 1.5 else { return .wait }
        requested = true
        return .terminate
    }
}
