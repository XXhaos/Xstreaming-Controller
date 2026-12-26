import AppKit
import Foundation
import Darwin

// Exercises the shipping pipe implementation with a child copy of THIS test.
// It never looks up an installed player or accesses the network or a display.
@main
enum PipeTests {
    static func require(_ ok: @autoclosure () -> Bool, _ what: String) {
        if !ok() { print("FAIL offline pipe: " + what); exit(1) }
    }

    static func serve() throws {
        alarm(12)
        let output = FileHandle(fileDescriptor: 4, closeOnDealloc: false)
        var buffer = Data()
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 2048)
        while true {
            let n = Darwin.read(3, &chunk, chunk.count)
            guard n > 0 else { exit(2) }
            buffer.append(contentsOf: chunk.prefix(n))
            while let end = buffer.firstIndex(of: 0) {
                let packet = try JSONSerialization.jsonObject(with: buffer.prefix(upTo: end)) as! JSONObject
                buffer.removeSubrange(...end)
                let id = packet["id"] as! Int
                let command = packet["method"] as! String
                let params = packet["params"] as! JSONObject
                var result: JSONObject = ["name": command]
                if let value = params["size"] as? String { result["length"] = value.count }
                if let slice = params["slice"] as? Int {
                    // Screenshot-sized base64 replies. Include '/' so JSON
                    // escaping and arbitrary pipe read boundaries are exercised.
                    result["slice"] = slice
                    result["part"] = String(repeating: "Q/7a", count: 128 * 1024)
                }
                if let session = packet["sessionId"] { result["session"] = session }
                var bytes = try JSONSerialization.data(withJSONObject: ["id":id,"result":result])
                bytes.append(0)
                switch command {
                case "Target.getTargets":
                    pending = bytes
                case "Target.attachToTarget":
                    // Return two results out of order plus unsolicited traffic,
                    // dividing the first frame across writes.
                    try output.write(contentsOf: Data("{\"method\":\"ignore\"}\0".utf8))
                    try output.write(contentsOf: bytes.prefix(3))
                    usleep(12000)
                    try output.write(contentsOf: bytes.dropFirst(3) + pending)
                    pending.removeAll()
                case "Runtime.callFunctionOn":
                    var error = try JSONSerialization.data(withJSONObject: ["id":id, "error":["code":-1]])
                    error.append(0)
                    try output.write(contentsOf:error)
                case "Runtime.releaseObjectGroup":
                    continue // exercise the per-request timeout
                case "Target.detachFromTarget":
                    // Simulate a child exiting with a pending request.
                    exit(0)
                default:
                    try output.write(contentsOf:bytes)
                }
            }
        }
    }

    static func main() throws {
        if CommandLine.arguments.dropFirst().elementsEqual(["--remote-debugging-pipe"]) {
            try serve()
            return
        }
        signal(SIGPIPE, SIG_IGN)
        let ourFile = URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL
        let fixture = Installation(bundleURL:ourFile.deletingLastPathComponent(),executable:ourFile,version:"offline-fixture")
        let pipe = try PrivatePipe(installation:fixture)
        var order = [String]()
        var largeFrame = false, malformed = false, timeout = false, closed = false, exited = false
        pipe.onExit = { exited = true }
        for method in [PrivatePipe.Method.targets, .attach] {
            pipe.request(method) { response in
                if case let .success(value) = response, let name = value["name"] as? String {
                    order.append(name)
                }
            }
        }
        pipe.request(.open, ["size":String(repeating:"v",count:130000)], session:"test-session") { response in
            if case let .success(value) = response {
                largeFrame = value["length"] as? Int == 130000 && value["session"] as? String == "test-session"
            }
        }
        var parts = Set<Int>()
        let expected = String(repeating: "Q/7a", count: 128 * 1024)
        for index in 0..<16 {
            pipe.request(.open, ["slice": index]) { response in
                if case let .success(value) = response, value["slice"] as? Int == index,
                   value["part"] as? String == expected { parts.insert(index) }
            }
        }
        pipe.request(.call) { response in
            if case .failure(.malformed) = response { malformed = true }
        }
        pipe.request(.release) { response in
            if case .failure(.timedOut) = response { timeout = true }
            pipe.request(.detach) { response in
                if case .failure(.closed) = response { closed = true }
            }
        }
        let end = Date().addingTimeInterval(7)
        while !exited && Date() < end { RunLoop.current.run(until:Date().addingTimeInterval(0.02)) }
        require(order == ["Target.attachToTarget", "Target.getTargets"], "split, coalesced and reordered replies")
        require(largeFrame, "large request and session routing")
        require(parts.count == 16, "16 full 512 KiB screenshot replies")
        print("PASS offline anonymous pipe: 16 full 512 KiB screenshot replies")
        require(malformed, "malformed reply rejected")
        require(timeout, "timeout resolved")
        require(exited && closed, "child exit cancels pending requests")
        var denied = false
        pipe.request(.targets) { if case .failure(.closed) = $0 { denied = true } }
        require(denied, "no sends after close")
        print("PASS offline anonymous pipe: framing, ordering, large request, session, errors, timeout, child exit and closure")
    }
}
