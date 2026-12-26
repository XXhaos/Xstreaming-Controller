import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor protocol ImageClipboard {
    func put(_ png: Data) -> Int?
    func containsImage(_ token: Int) -> Bool
    var changeCount: Int { get }
}

/// Encode both public image types before touching the pasteboard. Never read
/// the user's old clipboard or overwrite a newer copy during the waiting period.
@MainActor final class PasteboardImages: ImageClipboard {
    private let board: NSPasteboard
    init(_ board: NSPasteboard) { self.board = board }
    var changeCount: Int { board.changeCount }
    func put(_ png: Data) -> Int? {
        guard png.count <= 39 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(png as CFData, nil), CGImageSourceGetCount(source) == 1,
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (2...8192).contains(width), (2...8192).contains(height), width * height <= 4096 * 2304,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let tiff = NSBitmapImageRep(cgImage: image).representation(using: .tiff, properties: [:])
        else { return nil }
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png), item.setData(tiff, forType: .tiff) else { return nil }
        board.clearContents()
        guard board.writeObjects([item]) else { return nil }
        let token = board.changeCount
        return containsImage(token) ? token : nil
    }
    func containsImage(_ token: Int) -> Bool {
        board.changeCount == token && board.availableType(from: [.png, .tiff]) != nil && board.changeCount == token
    }
}

enum CaptureOutcome: Equatable {
    case copied, missing, unknown, switching, unavailable, write, interrupted, clipboardChanged, unconfirmed, busy
}

struct CaptureResult: Equatable {
    let outcome: CaptureOutcome
    let restored: Bool
    init(_ outcome: CaptureOutcome, restored: Bool = true) {
        self.outcome = outcome
        self.restored = restored
    }
}

/// A single capture transaction owns the input source until cleanup. Only the
/// verified branch can call the frame provider. The wait is an opportunity for
/// WeType to observe the clipboard, never a cross-device delivery receipt.
@MainActor final class CaptureCoordinator {
    typealias Pause = (Int) async -> Void
    private let sources: SourceSwitching
    private let clipboard: ImageClipboard
    private let guardian: RestorationGuard
    private let pause: Pause
    private var original: KeyboardSource?
    private var attemptedChange = false
    private var cancelled = false
    private(set) var busy = false

    init(sources: SourceSwitching, clipboard: ImageClipboard, guardian: RestorationGuard,
         pause: @escaping Pause = { ms in try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }) {
        self.sources = sources
        self.clipboard = clipboard
        self.guardian = guardian
        self.pause = pause
    }

    private var valid: Bool { !cancelled && !Task.isCancelled }
    private func verified() -> Bool { valid && sources.current()?.isWeType == true }

    func run(available: () -> Bool, frame: (_ verified: @escaping () -> Bool) async -> Data?) async -> CaptureResult {
        guard !busy else { return CaptureResult(.busy) }
        busy = true
        cancelled = false
        defer { busy = false; attemptedChange = false; original = nil }
        guard let saved = sources.current(), !saved.id.isEmpty else { return CaptureResult(.unknown) }
        original = saved
        let result = await perform(saved, available: available, frame: frame)
        let restored = await restore()
        return CaptureResult(result, restored: restored)
    }

    private func perform(_ saved: KeyboardSource, available: () -> Bool,
                         frame: (_ verified: @escaping () -> Bool) async -> Data?) async -> CaptureOutcome {
        if !saved.isWeType {
            guard saved.selectable else { return .unknown }
            guard let target = sources.weType(), target.isWeType && target.selectable else { return .missing }
            guard await guardian.prepare(saved.id) else { return .unknown }
            guard valid, available(), sources.current()?.id == saved.id else {
                guardian.finish(restored: true)
                return .interrupted
            }
            attemptedChange = true
            // noErr by itself proves nothing. Only a fresh TIS read can
            // authorize a capture. Retry up to three times with bounded polls.
            for attempt in 0..<3 {
                if verified() { break }
                guard valid && available() else { return .interrupted }
                let accepted = sources.select(target.id)
                for _ in 0..<(accepted ? 7 : 3) {
                    await pause(80)
                    guard valid && available() else { return .interrupted }
                    if verified() { break }
                }
                if attempt == 2 && !verified() { return .switching }
            }
        }
        guard valid && available() else { return .interrupted }
        guard verified() else { return .switching }
        guard let data = await frame({ [weak self] in self?.verified() == true }) else {
            return !valid || !available() ? .interrupted : !verified() ? .switching : .unavailable
        }
        guard valid && available() else { return .interrupted }
        guard verified() else { return .switching }
        guard let token = clipboard.put(data) else { return .write }

        // Keep WeType active for ~3 seconds. Retry transient type-list misses
        // without reposting image data or replacing a newer user copy.
        var misses = 0
        for _ in 0..<12 {
            await pause(250)
            guard clipboard.changeCount == token else { return .clipboardChanged }
            guard verified() else { return .unconfirmed }
            misses = clipboard.containsImage(token) ? 0 : misses + 1
            if misses >= 3 { return .unconfirmed }
        }
        return misses == 0 ? .copied : .unconfirmed
    }

    private func restore() async -> Bool {
        guard attemptedChange, let original else { return true }
        var stable = 0
        for i in 0..<18 {
            if sources.current()?.id == original.id {
                stable += 1
                if stable == 3 { guardian.finish(restored: true); return true }
            } else {
                stable = 0
                if i % 3 == 0 { _ = sources.select(original.id) }
            }
            await pause(80)
        }
        let restored = sources.current()?.id == original.id
        guardian.finish(restored: restored)
        return restored
    }

    func cancel() { cancelled = true }

    func shutdown() {
        cancelled = true
        guard attemptedChange, let original else { return }
        if sources.current()?.id != original.id { _ = sources.select(original.id) }
        // The child verifies even a late asynchronous TIS change after EOF.
        guardian.finish(restored: false)
    }
}
