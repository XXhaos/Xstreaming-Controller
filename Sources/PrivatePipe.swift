import AppKit
import Foundation
import Darwin

typealias JSONObject = [String: Any]

enum PipeError: Error { case missingApplication, cannotLaunch, closed, malformed, timedOut }

/// Only the official installation in Applications is a candidate. There is
/// no configurable process ID, remote host, browser endpoint or listening port.
struct Installation {
    static let id = "com.Geocld.xstreaming"
    let bundleURL: URL
    let executable: URL
    let version: String

    static func find() -> Installation? {
        #if QA
        // The offline surface harness must never open or quit a real player.
        return nil
        #else
        let apps = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for parent in apps {
            let url = parent.resolvingSymlinksInPath().appendingPathComponent("XStreaming.app")
            guard url.resolvingSymlinksInPath().path == url.path,
                  let bundle = Bundle(url: url), bundle.bundleIdentifier == id,
                  let executable = bundle.executableURL, executable.lastPathComponent == "XStreaming",
                  executable.resolvingSymlinksInPath().path == url.appendingPathComponent("Contents/MacOS/XStreaming").path,
                  FileManager.default.isExecutableFile(atPath: executable.path) else { continue }
            return Installation(bundleURL: url, executable: executable,
                                version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
        }
        return nil
        #endif
    }

    func matches(_ app: NSRunningApplication?) -> Bool {
        guard let app, !app.isTerminated, app.bundleIdentifier == Self.id else { return false }
        return app.executableURL?.resolvingSymlinksInPath().path == executable.path
    }
    var running: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.id).filter { matches($0) }
    }
}

private func highPipe() throws -> (Int32, Int32) {
    var raw: [Int32] = [0, 0]
    guard Darwin.pipe(&raw) == 0 else { throw PipeError.cannotLaunch }
    defer { raw.forEach { Darwin.close($0) } }
    let readEnd = fcntl(raw[0], F_DUPFD_CLOEXEC, 16)
    let writeEnd = fcntl(raw[1], F_DUPFD_CLOEXEC, 16)
    if readEnd == -1 || writeEnd == -1 {
        if readEnd >= 0 { Darwin.close(readEnd) }
        if writeEnd >= 0 { Darwin.close(writeEnd) }
        throw PipeError.cannotLaunch
    }
    return (readEnd, writeEnd)
}

private func spawnPlayer(_ install: Installation, _ fromController: (Int32, Int32),
                         _ toController: (Int32, Int32)) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    var attr: posix_spawnattr_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else { throw PipeError.cannotLaunch }
    defer { posix_spawn_file_actions_destroy(&actions) }
    guard posix_spawnattr_init(&attr) == 0 else { throw PipeError.cannotLaunch }
    defer { posix_spawnattr_destroy(&attr) }
    // A separate session keeps a terminal, test runner or crashing helper
    // from terminating the user's player via a process-group signal.
    let flags = Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID)
    guard posix_spawnattr_setflags(&attr, flags) == 0 else { throw PipeError.cannotLaunch }
    for fd: Int32 in 0...2 {
        guard posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0) == 0 else {
            throw PipeError.cannotLaunch
        }
    }
    // Chromium reads fd 3 and writes fd 4. Its default on client EOF is to
    // quit the entire application. Keep inert peer descriptors inside that
    // same child so quitting Controller neither kills a game nor leaves a
    // background service. All descriptors die with XStreaming.
    for (index, fd) in [fromController.0, toController.1, fromController.1, toController.0].enumerated() {
        guard posix_spawn_file_actions_adddup2(&actions, fd, Int32(3 + index)) == 0 else {
            throw PipeError.cannotLaunch
        }
    }
    let args = [install.executable.path, "--remote-debugging-pipe"]
    // Do not inherit an injected Node runtime, inspector, logging or CI mode.
    let allowed = ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TMPDIR", "PATH", "SHELL", "__CF_USER_TEXT_ENCODING"]
    var env = ProcessInfo.processInfo.environment.compactMap { key, value in
        allowed.contains(key) ? strdup(key + "=" + value) : nil
    }.map { Optional($0) } + [nil]
    var argv = args.map { strdup($0) } + [nil]
    defer {
        argv.forEach { free($0) }
        env.forEach { free($0) }
    }
    var child: pid_t = 0
    guard posix_spawn(&child, install.executable.path, &actions, &attr, &argv, &env) == 0 else {
        throw PipeError.cannotLaunch
    }
    return child
}

/// Framed JSON over two anonymous, inherited pipes. Only the fixed commands
/// below can cross the boundary. The WKWebView never receives this object.
final class PrivatePipe {
    enum Method: String {
        case targets = "Target.getTargets", attach = "Target.attachToTarget", detach = "Target.detachFromTarget"
        case open = "Runtime.evaluate", call = "Runtime.callFunctionOn", release = "Runtime.releaseObjectGroup"
    }
    typealias Reply = (Result<JSONObject, PipeError>) -> Void
    let pid: pid_t
    let installation: Installation
    var onExit: (() -> Void)?
    private var serial = 0
    private var pending: [Int: (TimeInterval, Reply)] = [:]
    private var input: FileHandle
    private var output: FileHandle
    private let writeQueue = DispatchQueue(label: "local.controller.pipe.write", qos: .userInteractive)
    private let readQueue = DispatchQueue(label: "local.controller.pipe.read", qos: .userInteractive)
    private var process: DispatchSourceProcess?
    private var open = true
    private var timeout: Timer?
    private static let limit = 2 * 1024 * 1024

    init(installation: Installation) throws {
        self.installation = installation
        let requests = try highPipe()
        defer { Darwin.close(requests.0) }
        output = FileHandle(fileDescriptor: requests.1, closeOnDealloc: true)
        let results = try highPipe()
        defer { Darwin.close(results.1) }
        input = FileHandle(fileDescriptor: results.0, closeOnDealloc: true)
        pid = try spawnPlayer(installation, requests, results)
        let child = pid
        let watcher = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .main)
        watcher.setEventHandler { [weak self] in
            _ = waitpid(child, nil, WNOHANG)
            self?.shutdown()
            self?.onExit?()
        }
        process = watcher
        watcher.resume()
        let reader = input
        readQueue.async { [weak self] in
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                // Foundation file reads may wait for a full buffer on a pipe.
                // One POSIX read returns whichever complete bytes are ready.
                let count = Darwin.read(reader.fileDescriptor, &chunk, chunk.count)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { break }
                buffer.append(contentsOf: chunk.prefix(count))
                if buffer.count > PrivatePipe.limit { break }
                while let end = buffer.firstIndex(of: 0) {
                    let bytes = buffer.prefix(upTo: end)
                    if let message = try? JSONSerialization.jsonObject(with: bytes) as? JSONObject,
                       let id = message["id"] as? Int {
                        let result = message["result"] as? JSONObject
                        DispatchQueue.main.async { [weak self] in
                            guard let callback = self?.pending.removeValue(forKey: id)?.1 else { return }
                            if let result { callback(.success(result)) } else { callback(.failure(.malformed)) }
                        }
                    }
                    buffer.removeSubrange(...end)
                }
            }
            DispatchQueue.main.async { [weak self] in self?.shutdown() }
        }
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let expired = self.pending.filter { $0.value.0 < now }.map { $0.key }
            for id in expired { self.pending.removeValue(forKey: id)?.1(.failure(.timedOut)) }
        }
        timeout = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    var application: NSRunningApplication? {
        let app = NSRunningApplication(processIdentifier: pid)
        return installation.matches(app) ? app : nil
    }

    func request(_ command: Method, _ params: JSONObject = [:], session: String? = nil,
                 reply: @escaping Reply = { _ in }) {
        guard open, pending.count < 256 else { reply(.failure(.closed)); return }
        serial += 1
        let id = serial
        var message: JSONObject = ["id": id, "method": command.rawValue, "params": params]
        if let session { message["sessionId"] = session }
        guard var bytes = try? JSONSerialization.data(withJSONObject: message) else {
            reply(.failure(.malformed)); return
        }
        bytes.append(0)
        pending[id] = (ProcessInfo.processInfo.systemUptime + 2.5, reply)
        let packet = bytes
        let writer = output
        writeQueue.async { [weak self] in
            do { try writer.write(contentsOf: packet) }
            catch { DispatchQueue.main.async { [weak self] in self?.shutdown() } }
        }
    }

    func shutdown(flush: Bool = false) {
        guard open else { return }
        open = false
        timeout?.invalidate()
        let writer = output
        let drained = DispatchSemaphore(value: 0)
        writeQueue.async { try? writer.close(); drained.signal() }
        // At normal app termination AppKit may exit before an asynchronous
        // release reaches the pipe. Never block indefinitely on a hung child.
        if flush { _ = drained.wait(timeout: .now() + 0.25) }
        let callbacks = pending.values
        pending.removeAll()
        callbacks.forEach { $0.1(.failure(.closed)) }
    }

    deinit { timeout?.invalidate(); process?.cancel() }
}
