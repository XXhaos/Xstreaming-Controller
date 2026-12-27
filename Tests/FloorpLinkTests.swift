import Foundation
import Darwin

/// Two processes, a real macOS Unix socket and invented data. Does not
/// access a launch agent, player, pasteboard, Telegram or the user's pairing.
@main enum LocalLinkTests {
    static var count = 0
    static func check(_ ok: Bool, _ title: String) {
        guard ok else { print("FAIL companion " + title); exit(1) }
        count += 1
    }
    static func client(_ folder: URL, _ mode: String) {
        let peer = mode == "wrong" ? getpid() : getppid()
        let isStop = mode.hasPrefix("stop")
        let link = FloorpLink.connectToBot(folder,owner:peer,operation:isStop ? .stop : .signIn)
        if ["wrong","malformed","extra","eof","stopExtra","stopSignIn","stopShort"].contains(mode) {
            check(link == nil, "reject invalid request " + mode)
            return
        }
        guard let link else { print("FAIL companion authenticated connection"); exit(1) }
        if isStop {
            check(link.operation == .stop, "separate stop channel")
            switch mode {
            case "stopIdle": link.stopped(.idle)
            case "stopQuit": link.stopped(.quit)
            case "stopFail": link.fail(.disconnect)
            case "stopExternal": link.fail(.external)
            case "stopWrongReply": link.deliver(DeviceCode("TEST1234")!,result:CaptureResult(.copied))
            default: link.stopped(.stopped)
            }
            check(!link.alive, "stop socket consumed")
            link.stopped(.stopped)
            return
        }
        if mode == "wrongReply" { link.stopped(.stopped); return }
        let result: CaptureResult
        switch mode {
        case "write": result = CaptureResult(.write)
        case "restore": result = CaptureResult(.copied,restored:false)
        case "changed": result = CaptureResult(.clipboardChanged)
        case "kept": result = CaptureResult(.newerCopy)
        case "canceledCopy": result = CaptureResult(.interrupted)
        case "changedRestore": result = CaptureResult(.clipboardChanged,restored:false)
        case "uncertain": result = CaptureResult(.unconfirmed)
        case "cancel":
            link.fail(.interrupted)
            return
        default: result = CaptureResult(.copied)
        }
        link.deliver(DeviceCode("TEST1234")!,result:result)
        check(!link.alive, "socket consumed")
        link.deliver(DeviceCode("TEST5678")!,result:CaptureResult(.copied))
    }
    static func main() throws {
        signal(SIGPIPE,SIG_IGN)
        let args = CommandLine.arguments
        if args.count == 3 { client(URL(fileURLWithPath:args[1]),args[2]); return }
        let fm = FileManager.default
        let dir = URL(fileURLWithPath:"/private/tmp/xsc-test-" + UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:dir) }
        try scenario(dir, operation:.signIn)
        try scenario(dir, operation:.stop)
        print("PASS local companion: \(count) checks using disposable processes")
    }
    static func scenario(_ dir: URL, operation: FloorpLink.Operation) throws {
        let fm = FileManager.default
        let args = CommandLine.arguments
        let path = dir.appendingPathComponent(operation.filename).path
        defer { try? fm.removeItem(atPath:path) }
        func pending() -> Bool { FloorpLink.ticketPending(in:dir,operation:operation) }
        check(!pending(),"empty private directory")
        check(fm.createFile(atPath:path,contents:Data(),attributes:[.posixPermissions:0o600]),"test regular file")
        check(!pending(),"reject a file")
        try fm.removeItem(atPath:path)
        let fd = socket(AF_UNIX,SOCK_STREAM,0)
        defer { close(fd) }
        check(fd >= 0 && fcntl(fd,F_SETFD,FD_CLOEXEC) == 0,"local socket")
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of:&address.sun_path) { dest in
            dest.copyBytes(from:path.utf8CString.map{UInt8(bitPattern:$0)})
        }
        let bound = withUnsafePointer(to:&address) { pointer in
            pointer.withMemoryRebound(to:sockaddr.self,capacity:1) {
                bind(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        check(bound == 0 && listen(fd,1) == 0,"private test server")
        check(chmod(path,0o660) == 0 && !pending(),"reject shared socket")
        check(chmod(path,0o600) == 0 && chmod(dir.path,0o755) == 0 && !pending(),"reject shared directory")
        check(chmod(dir.path,0o700) == 0 && pending(),"accept private socket")
        check(!FloorpLink.ticketPending(in:dir,operation:operation == .stop ? .signIn : .stop), "no cross-channel detection")
        var duration = timeval(tv_sec:5,tv_usec:0)
        check(setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&duration,socklen_t(MemoryLayout.size(ofValue:duration))) == 0,"bounded read")
        let cases = operation == .stop ? [
            ("stop","OK STOPPED\n"),("stopIdle","OK IDLE\n"),("stopQuit","OK QUIT\n"),
            ("stopFail","ERR disconnect\n"),("stopExternal","ERR external\n"),("stopWrongReply","ERR canceled\n"),
            ("stopExtra",""),("stopSignIn",""),("stopShort","")
        ] : [
            ("wrongReply","ERR canceled\n"),
            ("wrong",""),("malformed",""),("extra",""),("eof",""),
            ("write","ERR transfer\n"),("restore","ERR restore\n"),("changed","OK TEST1234 changed\n"),
            ("kept","OK TEST1234 kept\n"),("changedRestore","ERR restore\n"),
            ("canceledCopy","ERR interrupted\n"),("uncertain","OK TEST1234 unconfirmed\n"),
            ("cancel","ERR interrupted\n"),("ok","OK TEST1234\n")
        ]
        for (mode, expected) in cases {
            let child = Process()
            child.executableURL = URL(fileURLWithPath:args[0])
            child.arguments = [dir.path,mode]
            try child.run()
            let conn = accept(fd,nil,nil)
            check(conn >= 0,"accept " + mode)
            let frames = ["malformed":"XSC1 OTHER!\n", "extra":"XSC1 SIGNIN\nX",
                          "stopExtra":"XSC1 STOP\nX", "stopSignIn":"XSC1 SIGNIN\n", "stopShort":"XSC1 ST"]
            let frame = frames[mode] ?? operation.frame
            if mode == "eof" { shutdown(conn,SHUT_WR) }
            else if mode != "wrong" {
                _ = frame.utf8CString.withUnsafeBytes { send(conn,$0.baseAddress,$0.count-1,0) }
                if mode == "stopShort" { shutdown(conn,SHUT_WR) }
            }
            var data = [UInt8](repeating:0,count:128)
            var response = Data()
            while true {
                let n = recv(conn,&data,data.count,0)
                if n <= 0 { break }
                response.append(contentsOf:data.prefix(n))
            }
            close(conn)
            child.waitUntilExit()
            check(child.terminationStatus == 0 && String(decoding:response,as:UTF8.self) == expected,"result " + mode)
        }
    }
}
