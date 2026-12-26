import Foundation

struct FrameBuffer {
    static let part = 512 * 1024
    private var remaining: Int
    private var bytes = Data()
    init?(length: Int) {
        guard length > 0, length <= 52 * 1024 * 1024, length % 4 == 0 else { return nil }
        remaining = length
    }
    var complete: Bool { remaining == 0 }
    mutating func append(_ chunk: String) -> Bool {
        let count = chunk.utf8.count
        guard remaining > 0, count == min(remaining, Self.part),
              let data = Data(base64Encoded: chunk), !data.isEmpty,
              remaining <= Self.part || data.count == Self.part * 3 / 4 else { return false }
        remaining -= count
        bytes.append(data)
        return true
    }
    var image: Data? { complete ? bytes : nil }
}
