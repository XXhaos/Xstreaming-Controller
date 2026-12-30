import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor protocol TransferClipboard {
    func prepare(_ png: Data) async -> NSPasteboardItem?
    func put(_ item: NSPasteboardItem, replacing token: Int) -> Int?
    func containsImage(_ token: Int) -> Bool
    func containsText(_ token: Int) -> Bool
    func clearTextIfOwned(_ token: Int)
    var changeCount: Int { get }
}

/// Decode and prepare the item before the last authorization check. Only
/// metadata (generation and available types) is read from the pasteboard.
@MainActor final class TransferPasteboard: TransferClipboard {
    private let target: NSPasteboard?
    private var board: NSPasteboard { target ?? .general }
    init(_ board: NSPasteboard? = nil) { target = board }
    var changeCount: Int { board.changeCount }
    private struct ValidImage: Sendable { let tiff: Data? }
    nonisolated private static func validate(_ png: Data) -> ValidImage? {
        guard png.count <= 39 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(png as CFData, nil), CGImageSourceGetCount(source) == 1,
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (2...8192).contains(width), (2...8192).contains(height), width * height <= 4096 * 2304,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        let data = NSMutableData()
        if let destination = CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(destination, image, nil)
            if CGImageDestinationFinalize(destination) { return ValidImage(tiff: data as Data) }
        }
        return ValidImage(tiff: nil)
    }
    func prepare(_ png: Data) async -> NSPasteboardItem? {
        // ImageIO decoding and TIFF conversion must not block AppKit, input
        // processing or stream heartbeats. AppKit pasteboard calls stay local.
        let work = Task.detached(priority: .userInitiated) { Self.validate(png) }
        guard let image = await work.value else { return nil }
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png) else { return nil }
        if let tiff = image.tiff { item.setData(tiff, forType: .tiff) }
        return item
    }
    func put(_ item: NSPasteboardItem, replacing token: Int) -> Int? {
        guard board.changeCount == token else { return nil }
        let generation = board.clearContents()
        guard board.changeCount == generation, board.writeObjects([item]) else { return nil }
        // The type list can lag behind a successful write. Check it during
        // observation, never clear and repost just to retry a metadata read.
        return generation
    }
    func containsImage(_ token: Int) -> Bool {
        board.changeCount == token && board.availableType(from: [.png, .tiff]) != nil && board.changeCount == token
    }
    func containsText(_ token: Int) -> Bool {
        board.changeCount == token && board.availableType(from: [.string]) != nil && board.changeCount == token
    }
    func clearTextIfOwned(_ token: Int) {
        if containsText(token) { board.clearContents() }
    }
}

enum CaptureOutcome: Equatable {
    case copied, missing, unknown, recovery, switching, unavailable, invalidImage, write, interrupted
    case newerCopy, clipboardChanged, unconfirmed, busy
}

enum ScreenshotDelivery: Equatable {
    case localOnly, sent, offline, rejected, unconfirmed
}

struct CaptureResult: Equatable {
    let outcome: CaptureOutcome
    let restored: Bool
    let telegram: ScreenshotDelivery
    init(_ outcome: CaptureOutcome, restored: Bool = true, telegram: ScreenshotDelivery = .localOnly) {
        self.outcome = outcome
        self.restored = restored
        self.telegram = telegram
    }
}

/// Each shutter request starts its own snapshot immediately. Only the delivery
/// step is serialized: subsequent shots cannot displace an earlier clipboard
/// image or a verified sign-in code before WeType has had time to see it.
/// Only the explicit account action accepts a DeviceCode. No generic text
/// message, clipboard readback or saved image/code history is exposed.
@MainActor final class CaptureCoordinator {
    typealias Pause = (Int) async -> Void
    private let sources: SourceSwitching
    private let clipboard: TransferClipboard
    private let guardian: RestorationGuard
    private let pause: Pause
    private var original: KeyboardSource?
    private var attemptedChange = false
    private var cancelled = false
    static let capacity = 3
    private enum Payload {
        case image(Task<Data?, Never>, (Data) -> Void)
        case code(DeviceCode)
        var isCode: Bool { if case .code = self { return true }; return false }
    }
    private struct Transfer {
        let payload: Payload
        let available: () -> Bool
        let completion: (CaptureResult) -> Void
        var expectedClipboard: Int
    }
    private var pending: [Transfer] = []
    private var draining = false
    private var lastCodeWrite: Int?
    var clipboardVersion: Int { clipboard.changeCount }
    var count: Int { pending.filter { !$0.payload.isCode }.count }
    var syncingCode: Bool { pending.contains { $0.payload.isCode } }
    var busy: Bool { !pending.isEmpty }

    init(sources: SourceSwitching, clipboard: TransferClipboard, guardian: RestorationGuard,
         pause: @escaping Pause = { ms in try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }) {
        self.sources = sources
        self.clipboard = clipboard
        self.guardian = guardian
        self.pause = pause
    }

    private var valid: Bool { !cancelled && !Task.isCancelled }
    // TIS can temporarily return no record. A real, different source is
    // authoritative immediately. Never substitute a cached positive read.
    private func readSource() async -> KeyboardSource? {
        for delay in [0, 35, 70, 105] {
            if delay > 0 { await pause(delay) }
            guard valid else { return nil }
            if let source = sources.current(), !source.id.isEmpty { return source }
        }
        return nil
    }

    @discardableResult
    func submit(available: @escaping () -> Bool, frame: @escaping () async -> Data?,
                verifiedImage: @escaping (Data) -> Void = { _ in },
                completion: @escaping (CaptureResult) -> Void) -> Bool {
        guard count < Self.capacity, !cancelled || !busy else { return false }
        if !busy { cancelled = false }
        // Start the media request before touching TIS or waiting on another
        // clipboard transaction. Only this task may obtain this shot's pixels.
        let task = Task { @MainActor () -> Data? in
            guard !Task.isCancelled && available() else { return nil }
            return await frame()
        }
        enqueue(Transfer(payload: .image(task, verifiedImage), available: available, completion: completion,
                         expectedClipboard: clipboard.changeCount))
        return true
    }

    @discardableResult
    func submitCode(_ code: DeviceCode, replacing version: Int, available: @escaping () -> Bool,
                    completion: @escaping (CaptureResult) -> Void) -> Bool {
        guard !syncingCode, !cancelled || !busy else { return false }
        if !busy { cancelled = false }
        enqueue(Transfer(payload: .code(code), available: available, completion: completion,
                         expectedClipboard: version))
        return true
    }

    private func enqueue(_ job: Transfer) {
        pending.append(job)
        if !draining {
            draining = true
            Task { @MainActor in await self.drain() }
        }
    }

    private func drain() async {
        while let shot = pending.first {
            let result = await deliver(shot)
            pending.removeFirst()
            if !result.restored { cancel() }
            shot.completion(result)
        }
        draining = false
    }

    private func deliver(_ shot: Transfer) async -> CaptureResult {
        defer { attemptedChange = false; original = nil }
        let item: NSPasteboardItem
        switch shot.payload {
        case .image(let image, let verifiedImage):
            let data = await image.value
            guard valid && shot.available() else { return CaptureResult(.interrupted) }
            guard let data else { return CaptureResult(.unavailable) }
            guard let prepared = await clipboard.prepare(data) else { return CaptureResult(.invalidImage) }
            guard valid && shot.available() else { return CaptureResult(.interrupted) }
            // Give the paired receiver the exact, validated video PNG. Never
            // re-read a clipboard that could now belong to another app.
            verifiedImage(data)
            item = prepared
        case .code(let code):
            item = NSPasteboardItem()
            guard item.setString(code.value, forType: .string) else { return CaptureResult(.write) }
        }
        guard valid && shot.available() else { return CaptureResult(.interrupted) }
        guard clipboard.changeCount == shot.expectedClipboard else { return CaptureResult(.newerCopy) }
        guard let saved = await readSource() else { return CaptureResult(valid ? .unknown : .interrupted) }
        original = saved
        let result = await perform(saved, previous: shot.expectedClipboard, available: shot.available,
                                   item: item, text: shot.payload.isCode)
        let restored = await restore()
        return CaptureResult(result, restored: restored)
    }

    private func perform(_ saved: KeyboardSource, previous: Int, available: () -> Bool,
                         item: NSPasteboardItem, text: Bool) async -> CaptureOutcome {
        guard valid && available() else { return .interrupted }
        if !saved.isWeType {
            guard saved.selectable else { return .unknown }
            guard let target = sources.weType(), target.isWeType && target.selectable else { return .missing }
            // The helper independently reads TIS. A transient disagreement
            // must be resolved before either process is allowed to switch.
            if !(await guardian.prepare(saved.id)) {
                await pause(90)
                guard await readSource()?.id == saved.id, valid, available() else { return .interrupted }
                guard await guardian.prepare(saved.id) else { return .recovery }
            }
            // noErr is not proof of activation. Only fresh reads authorize
            // a write. An observed third source is never a switch target.
            switchLoop: for _ in 0..<3 {
                let current = await readSource()
                if !attemptedChange && (!valid || !available() || current?.id != saved.id) {
                    guardian.finish(restored: true)
                    return valid && available() ? .switching : .interrupted
                }
                guard valid && available() else { return .interrupted }
                if current?.isWeType == true { break }
                guard current?.id == saved.id else { return .switching }
                attemptedChange = true
                let accepted = sources.select(target.id)
                for _ in 0..<(accepted ? 7 : 3) {
                    await pause(80)
                    guard valid && available() else { return .interrupted }
                    if let source = sources.current() {
                        if source.isWeType { break switchLoop }
                        if source.id != saved.id { return .switching }
                    }
                }
            }
        }

        // Never publish an item before an actual WeType readback. Let a
        // newly activated input method settle, then check again before writing.
        if attemptedChange { await pause(100) }
        let current = await readSource()
        guard valid && available() else { return .interrupted }
        guard current?.isWeType == true else { return .switching }
        guard clipboard.changeCount == previous else { return .newerCopy }
        guard let token = clipboard.put(item, replacing: previous) else { return .write }
        // Only advance tickets across our own writes. A different clipboard
        // generation belongs to the user and cancels any stale queued image.
        for index in pending.indices where pending[index].expectedClipboard == previous {
            pending[index].expectedClipboard = token
        }
        if text {
            lastCodeWrite = token
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                guard let self, self.lastCodeWrite == token else { return }
                self.expireCode()
            }
        }
        return await observe(token, text: text)
    }

    func expireCode() {
        guard let token = lastCodeWrite else { return }
        lastCodeWrite = nil
        clipboard.clearTextIfOwned(token)
    }

    private func observe(_ token: Int, text: Bool) async -> CaptureOutcome {
        func present() -> Bool { text ? clipboard.containsText(token) : clipboard.containsImage(token) }
        // Count the observation window from the first visible item, not
        // from an accepted write whose type list may not be ready yet.
        var visible = present()
        for delay in [35, 70, 120, 200, 250] {
            if visible { break }
            await pause(delay)
            guard await readSource()?.isWeType == true else { return .unconfirmed }
            guard clipboard.changeCount == token else { return .clipboardChanged }
            visible = present()
        }
        guard clipboard.changeCount == token else { return .clipboardChanged }
        guard visible else { return .unconfirmed }
        // A transient metadata miss should not cut the wait short. Recheck
        // an uncertain final sample, never repost to the general clipboard.
        for delay in Array(repeating: 250, count: 12) + [60, 120] {
            if delay != 250 && visible { break }
            await pause(delay)
            guard await readSource()?.isWeType == true else { return .unconfirmed }
            guard clipboard.changeCount == token else { return .clipboardChanged }
            visible = present()
        }
        guard clipboard.changeCount == token else { return .clipboardChanged }
        return visible ? .copied : .unconfirmed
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

    func cancel() {
        cancelled = true
        for job in pending {
            if case .image(let image, _) = job.payload { image.cancel() }
        }
    }

    func shutdown() {
        cancel()
        expireCode()
        guard attemptedChange, let original else { return }
        if sources.current()?.id != original.id { _ = sources.select(original.id) }
        // The child verifies even a late asynchronous TIS change after EOF.
        guardian.finish(restored: false)
    }
}
