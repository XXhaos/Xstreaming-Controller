import Foundation
import Darwin

/// A local, opt-in rendezvous. Controller never binds or listens. Only the
/// configured macOS launch agent may request a fixed operation. Each socket
/// accepts its own exact frame and can return only the corresponding result.
/// No code, token, address or game information is put in a file or argv.
final class FloorpLink: @unchecked Sendable {
    enum Operation {
        case signIn, stop, screenshot, upload, gameQuit, whitelist, logout
        var filename: String {
            switch self {
            case .signIn: return "request.sock"
            case .stop: return "stop.sock"
            case .screenshot: return "screenshot.sock"
            case .upload: return "upload.sock"
            case .gameQuit: return "quit.sock"
            case .whitelist: return "whitelist.sock"
            case .logout: return "logout.sock"
            }
        }
        var frame: String {
            switch self {
            case .signIn: return "XSC1 SIGNIN\n"
            case .stop: return "XSC1 STOP\n"
            case .screenshot: return "XSC1 SCREENSHOT\n"
            case .upload: return "XSC1 UPLOAD\n"
            case .gameQuit: return "XSC1 QUITGAME\n"
            case .whitelist: return "XSC1 WHITELIST\n"
            // Never interpret a legacy preview request as direct removal.
            case .logout: return "XSC2 LOGOUT\n"
            }
        }

        // Same fixed width as the corresponding result-only frame. Old bots
        // must never receive extra lines or have to retry a command.
        var progressFrame: String? {
            switch self {
            case .gameQuit: return "XSC2 QUITGAME\n"
            case .whitelist: return "XSC2 WHITELIST\n"
            case .logout: return "XSC3 LOGOUT\n"
            default: return nil
            }
        }
    }
    enum GameReply: String { case closed = "GAME_CLOSED", noneRunning = "NO_RUNNING_GAME", apexClosed = "APEX_CLOSED" }
    enum StopReply: String { case stopped = "STOPPED", quit = "QUIT", idle = "IDLE" }
    enum Failure: String {
        case busy, missing, external, launch, selectConsole, cloud, timeout, mapping, connection
        case interrupted, menu, login, restriction, vision, transfer, restore, video, canceled, disconnect, noStream, gameUnconfirmed, apexBlocked
    }
    let operation: Operation
    private var fd: Int32
    private let deadline: TimeInterval
    private let wantsProgress: Bool
    private init(_ fd: Int32, operation: Operation, wantsProgress: Bool) {
        self.wantsProgress = wantsProgress
        self.fd = fd
        self.operation = operation
        deadline = ProcessInfo.processInfo.systemUptime + (operation == .stop ? 43 : operation == .signIn ? 192 : (operation == .whitelist || operation == .logout) ? 435 : operation == .gameQuit ? 182 : 80)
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

    static var paired: Bool { owned(folder, S_IFDIR) && owned(folder.appendingPathComponent("agent"), S_IFREG) }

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
        guard recv(socketFD,&bytes,bytes.count,MSG_WAITALL) == bytes.count else { return nil }
        let wantsProgress = operation.progressFrame.map { bytes.elementsEqual($0.utf8) } ?? false
        guard (bytes == request || wantsProgress),
              fcntl(socketFD,F_SETFL,O_NONBLOCK) == 0 else { return nil }
        let client = FloorpLink(socketFD, operation:operation, wantsProgress:wantsProgress)
        transferred = true
        return client.alive ? client : nil
    }
    // Only fixed, operation-specific stages and bounded counts cross the
    // socket. These lines never contain a title, account name, code or frame.
    func report(_ progress: TaskProgress) {
        guard wantsProgress, !waitingForProfile, alive else { return }
        let body: String
        switch (operation, progress) {
        case (.gameQuit,.findingGame): body = "FIND_GAME"
        case (.gameQuit,.signingOutApex): body = "APEX_SIGNOUT"
        case (.gameQuit,.recheckingApex): body = "APEX_RECHECK"
        case (.gameQuit,.checkingExit): body = "CHECK_EXIT"
        case (.whitelist,.settings), (.logout,.settings): body = "SETTINGS"
        case (.whitelist,.reading), (.logout,.reading): body = "READING"
        case (.whitelist,.read(let count)), (.logout,.read(let count)):
            guard (1...40).contains(count) else { return }
            body = "READ \(count)"
        case (.logout,.logout(let done,let total)):
            guard (1...40).contains(total), (0...total).contains(done) else { return }
            body = "LOGOUT \(done) \(total)"
        case (.whitelist,.saving): body = "SAVE"
        default: return
        }
        let line = "PROGRESS " + body + "\n"
        // Never block navigation for a slow messaging service. A partial
        // frame would corrupt every subsequent reply, so fail closed.
        let sent = line.utf8CString.withUnsafeBytes { Darwin.send(fd,$0.baseAddress,$0.count-1,MSG_DONTWAIT) }
        if sent != line.utf8.count { Darwin.close(fd); fd = -1 }
    }

    // One in-memory review on an authenticated profile socket. Its response
    // cannot carry account names, keys or indices outside this exact proposal.
    private var waitingForProfile = false
    private var sentReview = false
    private var profileBytes = Data()
    func offerProfiles(_ proposal: ProfileReview) -> Bool {
        guard !sentReview, alive, operation == .whitelist, proposal.purpose == .whitelist,
              let body = try? JSONSerialization.data(withJSONObject:proposal.json), body.count <= 8192 else { return false }
        var bytes = Data("REVIEW ".utf8)
        bytes.append(body); bytes.append(10)
        sentReview = true
        waitingForProfile = bytes.withUnsafeBytes { Darwin.send(fd,$0.baseAddress,$0.count,MSG_DONTWAIT) == $0.count }
        return waitingForProfile
    }

    func readProfileChoice(_ proposal: ProfileReview) -> ProfileReview.Choice? {
        guard waitingForProfile, fd >= 0, ProcessInfo.processInfo.systemUptime < deadline else { return .cancel }
        var bytes = [UInt8](repeating:0,count:513)
        let n = recv(fd,&bytes,bytes.count,MSG_DONTWAIT)
        if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) { return nil }
        guard n > 0, profileBytes.count+n <= 512 else { return .cancel }
        profileBytes.append(contentsOf:bytes.prefix(n))
        guard let end = profileBytes.firstIndex(of:10) else { return nil }
        waitingForProfile = false
        defer { profileBytes.removeAll() }
        guard end == profileBytes.count-1, alive,
              let reply = try? JSONSerialization.jsonObject(with:profileBytes) as? [String:Any]
        else { return .cancel }
        return proposal.choice(reply) ?? .cancel
    }

    func profilesFinished(_ result: ProfileResult) {
        guard operation == .whitelist || operation == .logout else { fail(.canceled); return }
        switch result {
        case .saved(let n) where operation == .whitelist: finish("OK SAVED \(n)\n")
        case .removed(let n) where operation == .logout: finish("OK REMOVED \(n)\n")
        case .incomplete(let n) where operation == .logout: finish("ERR INCOMPLETE \(n)\n")
        case .allProtected where operation == .logout: finish("OK PROTECTED\n")
        case .noStream: fail(.noStream)
        case .mapping: fail(.mapping)
        case .reviewFirst: finish("ERR REVIEW_FIRST\n")
        case .changed: finish("ERR CHANGED\n")
        case .storage: finish("ERR STORE\n")
        case .menu: fail(.menu)
        case .timeout: fail(.timeout)
        default: fail(.canceled)
        }
    }

    // Except during review, any further data invalidates a one-shot request.
    var alive: Bool {
        guard fd >= 0, ProcessInfo.processInfo.systemUptime < deadline else { return false }
        var byte: UInt8 = 0
        let n = recv(fd,&byte,1,MSG_PEEK | MSG_DONTWAIT)
        return (waitingForProfile && n > 0) || (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
    }
    func fail(_ reason: Failure) { finish("ERR " + reason.rawValue + "\n") }
    func gameFinished(_ status: GameReply) {
        guard operation == .gameQuit else {fail(.canceled);return}
        finish("OK " + status.rawValue + "\n")
    }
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

    // The caller hands off exclusive ownership of its socket before the
    // blocking work starts. No image is ever returned on a sign-in/stop link.
    static func shareScreenshot(_ png: Data, result: CaptureResult, caller: FloorpLink?) async -> ScreenshotDelivery {
        await Task.detached(priority: .userInitiated) {
            guard let channel = caller ?? take(.upload) else { return paired ? .offline : .localOnly }
            return channel.sendImage(png, result: result)
        }.value
    }

    func sendImage(_ png: Data, result: CaptureResult) -> ScreenshotDelivery {
        guard operation == .screenshot || operation == .upload, alive,
              png.count <= 39 * 1024 * 1024, png.starts(with:[137,80,78,71,13,10,26,10]) else {
            fail(.canceled)
            return .rejected
        }
        let status: String
        switch result.outcome {
        case .copied: status = "copied"
        case .newerCopy: status = "kept"
        case .clipboardChanged: status = "changed"
        case .unconfirmed: status = "unconfirmed"
        case .write, .missing, .unknown, .recovery, .switching: status = "failed"
        default: fail(.video); return .rejected
        }
        let socket = fd
        fd = -1
        defer { Darwin.close(socket) }
        let header = "PNG \(png.count) \(status) \(result.restored ? 1 : 0)\n"
        let sendUntil = min(deadline, ProcessInfo.processInfo.systemUptime + 10)
        func wait(_ events: Int32, until: TimeInterval) -> Bool {
            var entry = pollfd(fd:socket,events:Int16(events),revents:0)
            while true {
                let ms = Int32(max(0, (until - ProcessInfo.processInfo.systemUptime) * 1000))
                guard ms > 0 else { return false }
                let n = Darwin.poll(&entry, 1, ms)
                if n < 0 && errno == EINTR { continue }
                return n > 0 && (entry.revents & Int16(events)) != 0
            }
        }
        func sendAll(_ bytes: Data) -> Bool {
            bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return false }
                var total = 0
                while total < raw.count {
                    guard wait(POLLOUT, until:sendUntil) else { return false }
                    let n = Darwin.send(socket, base.advanced(by:total), raw.count-total, MSG_DONTWAIT)
                    if n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { continue }
                    guard n > 0 else { return false }
                    total += n
                }
                return true
            }
        }
        guard sendAll(Data(header.utf8)), sendAll(png), Darwin.shutdown(socket, SHUT_WR) == 0 else { return .unconfirmed }
        // Await a Telegram API receipt, not merely local socket acceptance.
        let ackUntil = min(deadline, ProcessInfo.processInfo.systemUptime + 43)
        var reply = [UInt8]()
        while reply.count < 16 && wait(POLLIN, until:ackUntil) {
            var byte: UInt8 = 0
            let n = Darwin.recv(socket,&byte,1,MSG_DONTWAIT)
            if n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK) { continue }
            guard n == 1 else { break }
            reply.append(byte)
            if byte == 10 { break }
        }
        switch String(decoding:reply,as:UTF8.self) {
        case "SENT\n": return .sent
        case "REJECTED\n": return .rejected
        default: return .unconfirmed
        }
    }
    private func finish(_ message: String) {
        guard fd >= 0 else { return }
        defer { Darwin.close(fd); fd = -1 }
        guard alive else { return }
        _ = message.utf8CString.withUnsafeBytes { Darwin.send(fd,$0.baseAddress,$0.count-1,MSG_DONTWAIT) }
    }
}
