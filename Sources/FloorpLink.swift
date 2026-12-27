import Foundation
import Darwin

/// A local, opt-in rendezvous. Controller never binds or listens. Only the
/// configured macOS launch agent may request a fixed operation. Each socket
/// accepts its own exact frame and can return only the corresponding result.
/// No code, token, address or game information is put in a file or argv.
final class FloorpLink: @unchecked Sendable {
    enum Operation {
        case signIn, stop
        var filename: String { self == .signIn ? "request.sock" : "stop.sock" }
        var frame: String { self == .signIn ? "XSC1 SIGNIN\n" : "XSC1 STOP\n" }
    }
    enum StopReply: String { case stopped = "STOPPED", quit = "QUIT", idle = "IDLE" }
    enum Failure: String {
        case busy, missing, external, launch, selectConsole, cloud, timeout, mapping, connection
        case interrupted, menu, login, restriction, vision, transfer, restore, video, canceled, disconnect
    }
    let operation: Operation
    private var fd: Int32
    private let deadline: TimeInterval
    private init(_ fd: Int32, operation: Operation) {
        self.fd = fd
        self.operation = operation
        deadline = ProcessInfo.processInfo.systemUptime + (operation == .stop ? 43 : 192)
    }
    deinit { if fd >= 0 { Darwin.close(fd) } }

    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/XStreaming Controller/Floorp", isDirectory:true)
    }
    private static func owned(_ file: URL, _ type: mode_t) -> Bool {
        var status = stat()
        return lstat(file.path, &status) == 0 && status.st_uid == getuid() &&
            status.st_mode & S_IFMT == type && status.st_mode & 0o077 == 0 &&
            (type == S_IFDIR || status.st_nlink == 1)
    }
    static func ticketPending(in directory: URL = folder, operation: Operation = .signIn) -> Bool {
        owned(directory,S_IFDIR) && owned(directory.appendingPathComponent(operation.filename),S_IFSOCK)
    }

    private static func jobPID(_ label: String) -> pid_t? {
        guard label.range(of:#"^[a-zA-Z0-9][a-zA-Z0-9_.-]{2,100}$"#, options:.regularExpression) != nil else { return nil }
        let task = Process(), reply = Pipe()
        task.executableURL = URL(fileURLWithPath:"/bin/launchctl")
        task.arguments = ["list",label]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = reply
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        let bytes = reply.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0, bytes.count < 262144 else { return nil }
        for line in String(decoding:bytes,as:UTF8.self).split(separator:"\n") {
            let parts = line.split(separator:"=",maxSplits:1)
            guard parts.count == 2, parts[0].trimmingCharacters(in:.whitespaces) == "\"PID\"" else { continue }
            let number = parts[1].trimmingCharacters(in:CharacterSet(charactersIn:" \t;"))
            if let pid = pid_t(number), pid > 1 { return pid }
        }
        return nil
    }

    static func take(_ operation: Operation = .signIn) -> FloorpLink? {
        #if QA
        return nil
        #else
        let directory = folder
        guard ticketPending(in:directory,operation:operation), directory.resolvingSymlinksInPath().path == directory.path else { return nil }
        let config = directory.appendingPathComponent("agent")
        guard owned(config,S_IFREG), let data = try? Data(contentsOf:config), data.count <= 110,
              let name = String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines),
              let owner = jobPID(name) else { return nil }
        return connectToBot(directory, owner:owner, operation:operation)
        #endif
    }

    static func connectToBot(_ directory: URL, owner: pid_t, operation: Operation = .signIn) -> FloorpLink? {
        guard owner > 1, ticketPending(in:directory,operation:operation) else { return nil }
        let path = directory.appendingPathComponent(operation.filename).path
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard path.utf8.count + 1 <= MemoryLayout.size(ofValue:addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of:&addr.sun_path) { raw in raw.copyBytes(from:path.utf8CString.map { UInt8(bitPattern:$0) }) }
        let socketFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socketFD >= 0 else { return nil }
        var transferred = false
        defer { if !transferred { Darwin.close(socketFD) } }
        var one: Int32 = 1
        // The bot verifies the installed signature before it sends the frame.
        // This wait is off the UI thread and bounded on cold launches.
        var limit = timeval(tv_sec:8,tv_usec:0)
        guard fcntl(socketFD,F_SETFD,FD_CLOEXEC) == 0,
              setsockopt(socketFD,SOL_SOCKET,SO_NOSIGPIPE,&one,socklen_t(MemoryLayout.size(ofValue:one))) == 0,
              setsockopt(socketFD,SOL_SOCKET,SO_RCVTIMEO,&limit,socklen_t(MemoryLayout.size(ofValue:limit))) == 0,
              setsockopt(socketFD,SOL_SOCKET,SO_SNDTIMEO,&limit,socklen_t(MemoryLayout.size(ofValue:limit))) == 0 else { return nil }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        guard withUnsafePointer(to:&addr, { ptr in
            ptr.withMemoryRebound(to:sockaddr.self,capacity:1) { Darwin.connect(socketFD,$0,length) }
        }) == 0 else { return nil }
        var peer: pid_t = 0
        var size = socklen_t(MemoryLayout.size(ofValue:peer))
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(socketFD,&uid,&gid) == 0, uid == getuid(),
              getsockopt(socketFD,SOL_LOCAL,LOCAL_PEERPID,&peer,&size) == 0, peer == owner else { return nil }
        let request = Array(operation.frame.utf8)
        var bytes = [UInt8](repeating:0,count:request.count)
        guard recv(socketFD,&bytes,bytes.count,MSG_WAITALL) == bytes.count, bytes == request,
              fcntl(socketFD,F_SETFL,O_NONBLOCK) == 0 else { return nil }
        let client = FloorpLink(socketFD, operation:operation)
        transferred = true
        return client.alive ? client : nil
    }
    // No second command or cancellation payload. Closing the socket cancels.
    var alive: Bool {
        guard fd >= 0, ProcessInfo.processInfo.systemUptime < deadline else { return false }
        var byte: UInt8 = 0
        return recv(fd,&byte,1,MSG_PEEK | MSG_DONTWAIT) < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)
    }
    func fail(_ reason: Failure) { finish("ERR " + reason.rawValue + "\n") }
    func stopped(_ status: StopReply) {
        guard operation == .stop else { fail(.canceled); return }
        finish("OK " + status.rawValue + "\n")
    }
    func deliver(_ code: DeviceCode, result: CaptureResult) {
        guard operation == .signIn else { fail(.canceled); return }
        guard result.restored else { fail(.restore); return }
        switch result.outcome {
        case .copied: finish("OK " + code.value + "\n")
        // This is the two-frame result owned by this request, never data
        // obtained from the pasteboard. Clipboard ownership only affects the
        // local copy and its status. Preserve the user's newer content.
        case .newerCopy: finish("OK " + code.value + " kept\n")
        case .clipboardChanged: finish("OK " + code.value + " changed\n")
        case .unconfirmed: finish("OK " + code.value + " unconfirmed\n")
        case .interrupted: fail(.interrupted)
        default: fail(.transfer)
        }
    }
    private func finish(_ message: String) {
        guard fd >= 0 else { return }
        defer { Darwin.close(fd); fd = -1 }
        guard alive else { return }
        _ = message.utf8CString.withUnsafeBytes { Darwin.send(fd,$0.baseAddress,$0.count-1,MSG_DONTWAIT) }
    }
}
