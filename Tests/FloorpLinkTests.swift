import Foundation
import Darwin

/// Two processes, a real macOS Unix socket and invented data. Does not
/// access a launch agent, player, pasteboard, Telegram or the user's pairing.
@main enum LocalLinkTests {
    static var count = 0
    static let large = Data([137,80,78,71,13,10,26,10]) + Data(repeating:0x31,count:3_100_011)
    static func check(_ ok: Bool, _ title: String) {
        guard ok else { print("FAIL companion " + title); exit(1) }
        count += 1
    }
    static func client(_ folder: URL, _ mode: String) {
        let peer = mode == "wrong" ? getpid() : getppid()
        let isStop = mode.hasPrefix("stop")
        let operation: FloorpLink.Operation = mode.hasPrefix("whitelist") ? .whitelist :
            mode.hasPrefix("logout") ? .logout : mode.hasPrefix("game") ? .gameQuit : mode.hasPrefix("shot") ? .screenshot :
            mode.hasPrefix("upload") ? .upload : isStop ? .stop : .signIn
        let link = FloorpLink.connectToBot(folder,owner:peer,operation:operation)
        if ["wrong","malformed","extra","eof","stopExtra","stopSignIn","stopShort","shotExtra","uploadBad","gameStop","gameExtra","logoutLegacy","logoutExtra","logoutWhitelist"].contains(mode) {
            check(link == nil, "reject invalid request " + mode)
            return
        }
        guard let link else { print("FAIL companion authenticated connection"); exit(1) }
        if mode == "signinImage" || mode == "stopImage" {
            check(link.sendImage(large,result:CaptureResult(.copied)) == .rejected,"no image via text operation")
            return
        }
        if operation == .whitelist || operation == .logout {
            let domain="local.xsc.ipc."+UUID().uuidString
            let defs=UserDefaults(suiteName:domain)!
            defer { defs.removePersistentDomain(forName:domain) }
            let store=ProfileStore(console:"AAAABBBBCCCC",defaults:defs)!
            let tags=[XboxTag("Meadow#1101")!,XboxTag("Meadow#1102")!]
            check(store.save([tags[1]]),"temporary fixture")
            let proposal=ProfileReview(purpose:operation == .whitelist ? .whitelist : .logout,tags:tags,store:store)!
            link.report(.findingGame)
            link.report(.settings)
            link.report(.reading)
            link.report(.read(0))
            link.report(.read(41))
            link.report(.read(1))
            link.report(.read(2))
            if operation == .logout {
                link.report(.saving)
                link.report(.logout(done:-1,total:1))
                link.report(.logout(done:1,total:0))
                link.report(.logout(done:2,total:1))
                link.report(.logout(done:0,total:41))
                if mode == "logoutProgress" || mode == "logoutDirect" {
                    link.report(.logout(done:0,total:1))
                    link.report(.logout(done:1,total:1))
                }
                check(!link.offerProfiles(proposal),"logout never exposes profile names")
                switch mode {
                case "logoutDirect","logoutProgress":link.profilesFinished(.removed(1))
                case "logoutIncomplete":link.profilesFinished(.incomplete(0))
                case "logoutProtected":link.profilesFinished(.allProtected)
                case "logoutFirst":link.profilesFinished(.reviewFirst)
                case "logoutIdle":link.profilesFinished(.noStream)
                default:fatalError("invalid logout operation")
                }
                check(!link.alive,"one terminal profile result")
                return
            }
            check(link.offerProfiles(proposal) && !link.offerProfiles(proposal),"single private review")
            link.report(.reading) // no traffic while a choice is pending
            let end=ProcessInfo.processInfo.systemUptime+3
            while ProcessInfo.processInfo.systemUptime<end {
                if let reply=link.readProfileChoice(proposal) {
                    switch reply {
                    case .save(let ids):check(ids == [0,1],"both IDs");link.report(.saving);link.profilesFinished(.saved(ids.count))
                    case .cancel:link.profilesFinished(.canceled)
                    }
                    return
                }
                usleep(2000)
            }
            check(false,"expected review reply")
        }
        if operation == .gameQuit {
            link.report(.logout(done:0,total:3))
            link.report(.settings)
            link.report(.findingGame)
            switch mode {
            case "gameProgress":
                link.report(.signingOutApex)
                link.report(.recheckingApex)
                link.report(.checkingExit)
                link.gameFinished(.apexClosed)
                link.report(.findingGame)
            case "gameClosed":link.gameFinished(.closed)
            case "gameNone":link.gameFinished(.noneRunning)
            case "gameApex":link.gameFinished(.apexClosed)
            case "gameProtected":link.fail(.apexBlocked)
            case "gameAmbiguous":link.fail(.gameUnconfirmed)
            case "gameIdle":link.fail(.noStream)
            case "gameWrong":link.stopped(.stopped)
            case "gameCode":link.deliver(DeviceCode("TEST1234")!,result:CaptureResult(.copied))
            default:fatalError("invalid fixture")
            }
            check(!link.alive,"game result sent only once")
            return
        }
        if operation == .screenshot || operation == .upload {
            if mode == "shotIdle" { link.fail(.noStream); return }
            if mode == "shotCode" { link.deliver(DeviceCode("TEST1234")!,result:CaptureResult(.copied)); return }
            if mode == "uploadBadData" {
                check(link.sendImage(Data([3]),result:CaptureResult(.copied)) == .rejected,"require PNG header")
                return
            }
            let result = mode == "shotKept" ? CaptureResult(.newerCopy) : mode == "uploadFailed" ?
                CaptureResult(.write,restored:false) : CaptureResult(.copied)
            let expected: ScreenshotDelivery = mode == "shotMissing" || mode == "uploadUnknown" ? .unconfirmed :
                mode == "shotRejected" ? .rejected : .sent
            check(link.sendImage(large,result:result) == expected && !link.alive,"receipt and single-use image")
            return
        }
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
        try scenario(dir, operation:.screenshot)
        try scenario(dir, operation:.upload)
        try scenario(dir, operation:.gameQuit)
        try scenario(dir, operation:.whitelist)
        try scenario(dir, operation:.logout)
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
        let cases = operation == .screenshot ? [
            ("shotIdle","ERR noStream\n"),("shotCode","ERR canceled\n"),("shotExtra",""),
            ("shotOk","copied 1"),("shotKept","kept 1"),("shotRejected","copied 1"),("shotMissing","copied 1")
        ] : operation == .upload ? [
            ("uploadBad",""),("uploadBadData","ERR canceled\n"),("uploadOk","copied 1"),
            ("uploadFailed","failed 0"),("uploadUnknown","copied 1")
        ] : operation == .whitelist ? [
            ("whitelistProgress","PROGRESS SAVE\nOK SAVED 2\n"),
            ("whitelistSave","OK SAVED 2\n"),("whitelistWrong","ERR canceled\n"),("whitelistStale","ERR canceled\n")
        ] : operation == .logout ? [
            ("logoutProgress","PROGRESS SETTINGS\nPROGRESS READING\nPROGRESS READ 1\nPROGRESS READ 2\nPROGRESS LOGOUT 0 1\nPROGRESS LOGOUT 1 1\nOK REMOVED 1\n"),
            ("logoutDirect","OK REMOVED 1\n"),("logoutIncomplete","ERR INCOMPLETE 0\n"),
            ("logoutProtected","OK PROTECTED\n"),("logoutFirst","ERR REVIEW_FIRST\n"),("logoutIdle","ERR noStream\n"),
            ("logoutLegacy",""),("logoutExtra",""),("logoutWhitelist","")
        ] : operation == .gameQuit ? [
            ("gameProgress","PROGRESS FIND_GAME\nPROGRESS APEX_SIGNOUT\nPROGRESS APEX_RECHECK\nPROGRESS CHECK_EXIT\nOK APEX_CLOSED\n"),
            ("gameStop",""),("gameExtra",""),("gameClosed","OK GAME_CLOSED\n"),
            ("gameApex","OK APEX_CLOSED\n"),("gameProtected","ERR apexBlocked\n"),
            ("gameNone","OK NO_RUNNING_GAME\n"),("gameAmbiguous","ERR gameUnconfirmed\n"),
            ("gameIdle","ERR noStream\n"),("gameWrong","ERR canceled\n"),("gameCode","ERR canceled\n")
        ] : operation == .stop ? [
            ("stopImage","ERR canceled\n"),
            ("stop","OK STOPPED\n"),("stopIdle","OK IDLE\n"),("stopQuit","OK QUIT\n"),
            ("stopFail","ERR disconnect\n"),("stopExternal","ERR external\n"),("stopWrongReply","ERR canceled\n"),
            ("stopExtra",""),("stopSignIn",""),("stopShort","")
        ] : [
            ("wrongReply","ERR canceled\n"),("signinImage","ERR canceled\n"),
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
            let frames = ["logoutLegacy":"XSC1 LOGOUT\n","logoutExtra":"XSC2 LOGOUT\nX","logoutWhitelist":"XSC1 WHITELIST\n",
                          "malformed":"XSC1 OTHER!\n", "extra":"XSC1 SIGNIN\nX",
                          "gameStop":"XSC1 STOP\n", "gameExtra":"XSC1 QUITGAME\nX",
                          "shotExtra":"XSC1 SCREENSHOT\nX", "uploadBad":"XSC1 SCREENSHOT\n",
                          "stopExtra":"XSC1 STOP\nX", "stopSignIn":"XSC1 SIGNIN\n", "stopShort":"XSC1 ST"]
            let frame = mode.hasSuffix("Progress") ? operation.progressFrame! : (frames[mode] ?? operation.frame)
            if mode == "eof" { shutdown(conn,SHUT_WR) }
            else if mode != "wrong" {
                _ = frame.utf8CString.withUnsafeBytes { send(conn,$0.baseAddress,$0.count-1,0) }
                if mode == "stopShort" { shutdown(conn,SHUT_WR) }
            }
            var data = [UInt8](repeating:0,count:32768)
            if operation == .whitelist {
                var message=Data()
                while message.last != 10 && message.count < 8200 {
                    let n=recv(conn,&data,data.count,0);if n<=0 {break}
                    message.append(contentsOf:data.prefix(n))
                }
                if mode == "whitelistProgress" {
                    let prefix=Data("PROGRESS SETTINGS\nPROGRESS READING\nPROGRESS READ 1\nPROGRESS READ 2\n".utf8)
                    while message.count <= prefix.count || message.last != 10 {
                        let n=recv(conn,&data,data.count,0);if n<=0 {break}
                        message.append(contentsOf:data.prefix(n))
                    }
                    check(message.starts(with:prefix), "counts precede whitelist review")
                    message=Data(message.dropFirst(prefix.count))
                }
                check(message.starts(with:Data("REVIEW ".utf8)), "private review")
                let parsed=try JSONSerialization.jsonObject(with:Data(message.dropFirst(7))) as! [String:Any]
                var reply:[String:Any] = ["nonce":mode=="whitelistStale" ? "stale" : parsed["nonce"]!, "action":"approve"]
                if mode=="whitelistSave" || mode=="whitelistProgress" || mode=="whitelistStale" {reply["action"]="save";reply["keep"]=[0,1]}
                for b in try JSONSerialization.data(withJSONObject:reply)+Data([10]) {
                    var byte=b
                    _=Darwin.send(conn,&byte,1,0)
                }
            }
            var response = Data()
            while true {
                let n = recv(conn,&data,data.count,0)
                if n <= 0 { break }
                response.append(contentsOf:data.prefix(n))
            }
            if expected.hasSuffix(" 1") || expected.hasSuffix(" 0") {
                check(response == Data("PNG \(large.count) \(expected)\n".utf8) + large, "all original bytes " + mode)
                let reply = mode == "shotMissing" ? "" : mode == "shotRejected" ? "REJECTED\n" :
                    mode == "uploadUnknown" ? "UNKNOWN\n" : "SENT\n"
                for byte in reply.utf8 { var piece = byte; _ = Darwin.send(conn,&piece,1,0) }
            } else { check(String(decoding:response,as:UTF8.self) == expected,"result " + mode) }
            close(conn)
            child.waitUntilExit()
            check(child.terminationStatus == 0,"client " + mode)
        }
    }
}
