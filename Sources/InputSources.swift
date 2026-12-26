import AppKit
import Carbon.HIToolbox
import Darwin

struct KeyboardSource: Equatable {
    let id: String
    let bundle: String
    let selectable: Bool
    var isWeType: Bool { bundle == "com.tencent.inputmethod.wetype" }
}

protocol SourceSwitching {
    func current() -> KeyboardSource?
    func weType() -> KeyboardSource?
    func select(_ id: String) -> Bool
}

/// All TIS calls run on the main thread. An enabled input method can be a
/// nonselectable container; select the actual keyboard mode, not its parent.
struct SystemSources: SourceSwitching {
    private func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
        guard let ptr = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
    }
    private func describe(_ source: TISInputSource) -> KeyboardSource? {
        guard let id = property(source, kTISPropertyInputSourceID) as? String, !id.isEmpty,
              property(source, kTISPropertyInputSourceCategory) as? String == kTISCategoryKeyboardInputSource as String
        else { return nil }
        let enabled = (property(source, kTISPropertyInputSourceIsEnabled) as? NSNumber)?.boolValue == true
        let canSelect = (property(source, kTISPropertyInputSourceIsSelectCapable) as? NSNumber)?.boolValue == true
        return KeyboardSource(id: id, bundle: property(source, kTISPropertyBundleID) as? String ?? "",
                              selectable: enabled && canSelect)
    }
    private var sources: [TISInputSource] {
        guard let list = TISCreateInputSourceList(nil, false)?.takeRetainedValue() else { return [] }
        return (list as NSArray).map { $0 as! TISInputSource }
    }
    func current() -> KeyboardSource? {
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return describe(current)
    }
    func weType() -> KeyboardSource? {
        let modes = sources.compactMap(describe).filter { $0.isWeType && $0.selectable }
        return modes.first { $0.id == "com.tencent.inputmethod.wetype.pinyin" } ?? modes.first
    }
    func select(_ id: String) -> Bool {
        for item in sources {
            if let source = describe(item), source.id == id && source.selectable {
                return TISSelectInputSource(item) == noErr
            }
        }
        return false
    }
}

@MainActor protocol RestorationGuard: AnyObject {
    func prepare(_ id: String) async -> Bool
    func finish(restored: Bool)
}

/// A short-lived child of this exact executable takes its own read-only TIS
/// snapshot BEFORE the parent switches. No input-source ID can be supplied to
/// the child by arguments. It watches only an anonymous pipe, has no windows,
/// and can restore only its own recorded source if the parent dies in WeType.
@MainActor final class InputRestorer: RestorationGuard {
    static let flag = "--watch-input-restoration"
    private(set) var worker: Process?
    private var control: FileHandle?

    func prepare(_ id: String) async -> Bool {
        guard worker == nil, let url = Bundle.main.executableURL else { return false }
        let process = Process()
        let commands = Pipe(), replies = Pipe()
        process.executableURL = url
        process.arguments = [Self.flag]
        process.standardInput = commands
        process.standardOutput = replies
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        worker = process
        control = commands.fileHandleForWriting
        let read = replies.fileHandleForReading
        defer { try? read.close() }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline && !Task.isCancelled {
            var check = pollfd(fd: read.fileDescriptor, events: Int16(POLLIN), revents: 0)
            if Darwin.poll(&check, 1, 0) == 1 {
                var bytes = [UInt8](repeating: 0, count: 1024)
                let count = Darwin.read(read.fileDescriptor, &bytes, bytes.count)
                if count > 0, String(decoding: bytes.prefix(count), as: UTF8.self) == id,
                   let control, Darwin.write(control.fileDescriptor, "a", 1) == 1 { return true }
                break
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        finish(restored: true)
        return false
    }

    func finish(restored: Bool) {
        if let control {
            if restored { _ = Darwin.write(control.fileDescriptor, "x", 1) }
            try? control.close()
        }
        control = nil
        worker = nil
    }

    static func run(sources: SourceSwitching = SystemSources()) -> Int32 {
        func executable(_ pid: pid_t) -> String? {
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            return String(cString: path)
        }
        var input = stat()
        guard getppid() > 1, let own = executable(getpid()), executable(getppid()) == own,
              fstat(STDIN_FILENO, &input) == 0, input.st_mode & S_IFMT == S_IFIFO else { return 2 }
        guard let original = sources.current(), original.selectable, !original.isWeType,
              original.id.utf8.count < 1024 else { return 3 }
        let record = Data(original.id.utf8)
        do { try FileHandle.standardOutput.write(contentsOf: record) } catch { return 4 }
        func readCommand(_ timeout: Int32) -> UInt8? {
            var wait = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            var byte: UInt8 = 0
            while true {
                let count = Darwin.poll(&wait, 1, timeout)
                if count < 0 && errno == EINTR { continue }
                guard count > 0, Darwin.read(STDIN_FILENO, &byte, 1) == 1 else { return nil }
                return byte
            }
        }
        guard readCommand(3000) == 97 else { return 0 }
        if readCommand(25_000) == 120 { return 0 }
        return recover(original, with: sources) { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) } ? 0 : 5
    }

    static func recover(_ original: KeyboardSource, with sources: SourceSwitching, wait: () -> Void) -> Bool {
        guard !original.isWeType, original.selectable else { return false }
        // Do not override a different input source deliberately chosen later.
        for i in 0..<20 {
            if let active = sources.current() {
                if active.id == original.id && i >= 3 { return true }
                if active.isWeType {
                    if i % 3 == 0 { _ = sources.select(original.id) }
                } else if active.id != original.id { return false }
            }
            wait()
        }
        return sources.current()?.id == original.id
    }
}
