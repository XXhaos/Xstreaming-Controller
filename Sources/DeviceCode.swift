import Foundation

/// A transient, local result. Description and debugDescription intentionally
/// don't return the contents. Nothing here accepts or redeems a sign-in code.
struct DeviceCode: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    let value: String
    var description: String { "<Xbox device code>" }
    var debugDescription: String { description }
    init?(_ text: String) {
        let clean = text.filter { !$0.isWhitespace }
        guard clean.utf8.count == 8, clean.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else { return nil }
        value = clean
    }
}

struct CodeConsensus {
    private var previous: DeviceCode?
    mutating func accept(_ candidate: DeviceCode?) -> DeviceCode? {
        defer { previous = candidate }
        guard let candidate, candidate == previous else { return nil }
        return candidate
    }
}
