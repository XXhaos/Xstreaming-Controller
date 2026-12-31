import Foundation
import CryptoKit

/// A focused, fully visible Xbox gamertag. Preserve the discriminator. An
/// unfocused name, ellipsis, display name, image or list position is not an ID.
struct XboxTag: Equatable, Hashable {
    let label: String
    let key: String
    init?(_ raw: String) {
        let label = raw.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "＃", with: "#")
            .trimmingCharacters(in: .whitespaces)
        let parts = label.split(separator: "#", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let name = parts.first,
            (1...24).contains(name.count), name.first != " ",
            name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "_" || $0 == "-" }),
            label.utf8.count <= 96 else { return nil }
        var id = String(name).trimmingCharacters(in: .whitespaces)
        if parts.count == 2 {
            let digits = String(parts[1]).trimmingCharacters(in: .whitespaces)
            guard (3...6).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            id += "#" + digits
        }
        self.label = id
        self.key = id.lowercased().filter { !$0.isWhitespace }
    }
    static func == (a: XboxTag, b: XboxTag) -> Bool { a.key == b.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }
}

/// No account names or console IDs are written to defaults. An absent,
/// malformed or stale record is different from a deliberately saved empty list.
struct ProfileStore {
    private let defaults: UserDefaults
    private let namespace: String
    static func digest(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    init?(console: String, defaults: UserDefaults = .standard) {
        guard (12...16).contains(console.count), console.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        self.defaults = defaults
        namespace = "console.whitelist.v1." + Self.digest(console.uppercased())
    }
    func id(_ tag: XboxTag) -> String { Self.digest(namespace + "/" + tag.key) }
    var value: Set<String>? {
        guard let ids = defaults.stringArray(forKey: namespace),
              ids.count <= 40, Set(ids).count == ids.count,
              ids.allSatisfy({ $0.count == 64 && $0.allSatisfy({ $0.isASCII && $0.isHexDigit }) }) else { return nil }
        return Set(ids)
    }
    func save(_ tags: [XboxTag]) -> Bool {
        let ids = tags.map(id)
        guard Set(ids).count == ids.count, ids.count <= 40 else { return false }
        defaults.set(ids.sorted(), forKey: namespace)
        return value == Set(ids)
    }
}

struct ProfileCard: Equatable {
    let tag: XboxTag
    let left: Bool
    let right: Bool
    let signedIn: Bool
}

enum ProfileScreen: Equatable {
    case outside, unknown
    case guide(GuidePage, Int, Int?)
    case sidebar(Int, Int)
    case grid(Int, Int)
    case cards(ProfileCard)
    case prompt(XboxTag, remove: Bool)
}

enum ProfilePurpose: String { case whitelist, logout }

struct ProfileReview {
    let nonce: String
    let purpose: ProfilePurpose
    let tags: [XboxTag]
    let keep: Set<Int>
    let stale: Bool
    var targets: [XboxTag] { tags.indices.filter { !keep.contains($0) }.map { tags[$0] } }
    init?(purpose: ProfilePurpose, tags: [XboxTag], store: ProfileStore) {
        guard !tags.isEmpty, Set(tags).count == tags.count, tags.count <= 40 else { return nil }
        let protected = store.value ?? []
        let keep = Set(tags.indices.filter { protected.contains(store.id(tags[$0])) })
        let stale = protected.count != keep.count
        guard purpose == .whitelist || (store.value != nil && !stale) else { return nil }
        nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        self.purpose = purpose
        self.tags = tags
        self.keep = keep
        self.stale = stale
    }
    var json: [String: Any] {
        ["nonce": nonce, "mode": purpose.rawValue, "tags": tags.map(\.label), "keep": keep.sorted(), "stale": stale]
    }
    enum Choice: Equatable { case save(Set<Int>), approve, cancel }
    func choice(_ data: [String: Any]) -> Choice? {
        guard data["nonce"] as? String == nonce, let action = data["action"] as? String else { return nil }
        if action == "cancel", data.count == 2 { return .cancel }
        if action == "approve", purpose == .logout, !targets.isEmpty, data.count == 2 { return .approve }
        guard purpose == .whitelist, action == "save", data.count == 3,
              let list = data["keep"] as? [NSNumber], list.count <= tags.count else { return nil }
        var checked = Set<Int>()
        for n in list {
            guard CFGetTypeID(n) != CFBooleanGetTypeID(), let i = n as? Int, tags.indices.contains(i),
                  checked.insert(i).inserted else { return nil }
        }
        return .save(checked)
    }
}
