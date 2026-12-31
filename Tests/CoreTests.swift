import AppKit
import Foundation

@main
enum CoreTests {
    static var checks = 0
    static func check(_ success: @autoclosure () -> Bool, _ title: String) {
        checks += 1
        guard success() else { fatalError("Check failed: \(title)") }
    }

    static func main() throws {
        for language in ["en", "zh", "zht", "pt", "jp"] {
            for path in ["/stream", "/stream/", "/stream/?serverid=xcloud_test", "/stream?serverid=test"] {
                check(InputFilter.trustedStream("app://./" + language + path), "Allowed local stream " + language + path)
            }
        }
        for text in ["https://example.com/en/stream/", "file:///en/stream", "app://./en/home",
                     "app://./zh/settings", "app://./zh/login", "app://other.test/zh/stream", "app://user@./zh/stream",
                     "app://.:80/zh/stream", "app://./en/stream/other", "app://./en/%73tream/",
                     "app://./en/../en/stream", "app://./xx/stream", "app://./en/xcloud/?/en/stream",
                     "about:blank", "", "app://./zh/streaming"] {
            check(!InputFilter.trustedStream(text), "Reject unknown scheme, authority or path")
        }
        for name in ["home", "xcloud", "stream"] {
            check(InputFilter.route("app://./zh/" + name + "/?ignored=1") == name, "Match exact allowed route")
            for root in ["https://./zh/", "app://unexpected/en/", "app://./fr/", "app://user@./en/"] {
                check(InputFilter.route(root + name) == nil, "Reject nonlocal route")
            }
        }
        var gate = ToolbarConfirmation()
        check(!gate.click(.close, overlay:1, session:8, at: 10) && gate.armed, "First click never closes")
        check(gate.click(.close, overlay:1, session:8, at: 12.99) && !gate.armed, "Second click before deadline")
        check(!gate.click(.close, overlay:1, session:8, at: 13) && !gate.click(.close, overlay:1, session:8, at: 16), "Exact timeout cannot confirm")
        check(!gate.click(.close, overlay:2, session:8, at: 16.1), "Stale overlay cannot confirm")
        gate.expire(at: 19.2)
        check(!gate.armed && !gate.click(.close, overlay:2, session:8, at: 19.3), "Expired click starts over")
        gate.cancel()
        check(!gate.click(.close, overlay:2, session:8, at: 19.4), "Another action cancels confirmation")
        check(!gate.click(.logout, overlay:2, session:8, at:20) && gate.pending == .logout, "Close does not approve removal")
        check(!gate.click(.close, overlay:2, session:8, at:20.1) && gate.pending == .close, "Logout does not approve close")
        check(!gate.click(.logout, overlay:2, session:8, at:20.2), "New logout needs its own first click")
        check(!gate.click(.logout, overlay:2, session:9, at:20.3), "A different stream cannot receive confirmation")
        check(!gate.click(.logout, overlay:3, session:9, at:20.4), "A different overlay starts over")
        check(!gate.click(.logout, overlay:3, session:9, at:23.4), "Logout expires at the exact deadline")
        gate.expire(at:23.45)
        check(gate.pending == .logout, "Earlier timer cannot clear a new warning")
        gate.cancel()
        check(!gate.click(.logout, overlay:3, session:9, at:24), "A canceled warning cannot confirm removal")
        check(gate.click(.logout, overlay:3, session:9, at:26.99) && !gate.armed, "Two clicks authorize exactly once")
        check(!gate.click(.logout, overlay:3, session:9, at:27), "A third click does not authorize another removal")
        gate.expire(at:30)
        check(!gate.armed, "Timeout clears the visual state")
        for language in ["en", "zh", "zht", "pt", "jp"] {
            for route in ["home", "xcloud", "settings", "login"] {
                check(!InputFilter.trustedStream("app://./" + language + "/" + route + "/"),
                      "Never attach the player bridge before the user selects a stream")
            }
        }
        let records: (String, String) -> [JSONObject] = { route, id in
            [["type": "page", "targetId": id, "url": "app://./zh/" + route]]
        }
        for route in ["home", "xcloud"] {
            var stop = QuitIntent(target: "test", now: 0)
            check(stop.check(records("stream", "test"), at: 1) == .wait, "Cannot quit before route changes")
            check(stop.check(records(route, "test"), at: 2) == .wait, "Let the stop request drain")
            check(stop.check(records(route, "test"), at: 3.55) == .terminate, "Exit only the same page")
            check(stop.check(records(route, "test"), at: 4) == .wait, "Do not request termination twice")
            var idle = QuitIntent(target:"test", now:0, fromList:true)
            check(!idle.requested && idle.check(records(route, "test"), at:1) == .wait, "List requires its own observation")
            check(idle.check(records(route, "test"), at:2.49) == .wait && !idle.requested, "No premature list termination")
            check(idle.check(records(route, "test"), at:2.5) == .terminate && idle.requested, "Stable list can close once")
        }
        var idle = QuitIntent(target:"test", now:0, fromList:true)
        check(idle.check(records("stream","test"), at:0) == .cancel, "Never convert a list close into a stream close")
        check(QuitIntent.localPage(records("home","")) == nil, "No empty target ID")
        let first = QuitIntent.localPage(records("stream/?serverid=one", "same"))
        check(first != nil && first == QuitIntent.localPage(records("stream?serverid=one&other=value", "same")),
              "Only the stream selection matters within one target")
        check(first != QuitIntent.localPage(records("stream?serverid=two", "same")), "Different selection in same window")
        check(QuitIntent.localPage(records("stream?serverid=one&serverid=two", "same")) == nil, "Ambiguous stream selection rejected")
        var replaced = QuitIntent(target:"same", now:0, original:first)
        check(replaced.check(records("stream?serverid=two", "same"), at:0.5) == .cancel, "Never wait out a replacement stream")
        for invalid in [records("settings", "test"), records("home", "other"), [], records("home", "test") + records("stream", "second")] {
            var stop = QuitIntent(target: "test", now: 0)
            check(stop.check(invalid, at: 2) == .cancel, "Never close ambiguous or unrelated pages")
        }
        var stop = QuitIntent(target: "test", now: 0)
        _ = stop.check(records("home", "test"), at: 1)
        check(stop.check(records("stream", "test"), at: 2) == .cancel, "Leave a new session running")
        check(stop.check(records("home", "test"), at: 28) == .cancel, "No late termination after time limit")
        for bad in [-4, 0, 1, 7, 53 * 1024 * 1024] {
            check(FrameBuffer(length: bad) == nil, "Reject invalid frame size")
        }
        let image = Data((0..<(1300 * 1024)).map { UInt8($0 % 251) })
        let encoded = image.base64EncodedString()
        var frame = FrameBuffer(length: encoded.utf8.count)!
        check(frame.image == nil && !frame.append("nope"), "Reject premature or short frames")
        for start in stride(from: 0, to: encoded.utf8.count, by: FrameBuffer.part) {
            let length = min(FrameBuffer.part, encoded.utf8.count - start)
            check(frame.append(String(encoded.dropFirst(start).prefix(length))), "Decode complete part")
        }
        check(frame.complete && frame.image == image && !frame.append("AAAA"), "Exact multi-part frame and no excess bytes")
        var corrupt = FrameBuffer(length: 4)!
        check(!corrupt.append("!!!?") && !corrupt.complete, "Reject bad base64")
        check(InputFilter.all.count == 25, "Exactly 17 buttons and 8 signed axes")
        for action in InputFilter.all {
            check(InputFilter.sanitize([action: 1.0])?[action] == 1, "Pass " + action)
        }
        check(InputFilter.sanitize([String: Double]())?.isEmpty == true, "Neutral message allowed")
        check(InputFilter.sanitize(["A": 1.0, "LeftThumbXAxisMinus": 0.3])?.count == 2, "Mixed input")
        check(InputFilter.sanitize(["RightThumbYAxisPlus": 0.4, "RightThumbYAxisMinus": 0.4]) == nil, "Reject contradictory axes")
        for value: Any in ["x", true, Double.infinity, Double.nan, -0.1, 0.0, 0.1, 1.1, NSNull()] {
            check(InputFilter.sanitize(["B": value]) == nil, "Invalid button pressure")
        }
        for action in ["Enter", "Meta", "dispatchKeyEvent", "GamepadIndex", "Unknown", "__proto__"] {
            check(InputFilter.sanitize([action: 1.0]) == nil, "Unknown action")
        }
        check(InputFilter.sanitize("A") == nil, "Reject plain strings")
        let json = try JSONSerialization.jsonObject(with: Data("{\"A\":1,\"RightThumbYAxisMinus\":0.625}".utf8))
        check(InputFilter.sanitize(json)?["RightThumbYAxisMinus"] == 0.625, "WebKit JSON numeric input")
        let encoder = JSONEncoder()
        var prefs = Preferences()
        prefs.virtual_gamepad_layout = ["leftStick": Location(x: 0.42, y: 0.77)]
        prefs.virtual_gamepad_enabled = false
        prefs.virtual_gamepad_position = "raised"
        prefs.virtual_gamepad_opacity = 0.45
        prefs.virtual_gamepad_scale = 1.25
        let roundtrip = Preferences.decode(try encoder.encode(prefs))!
        check(roundtrip.virtual_gamepad_layout["leftStick"]?.x == 0.42 && !roundtrip.virtual_gamepad_enabled &&
              roundtrip.virtual_gamepad_position == "raised" && roundtrip.virtual_gamepad_scale == 1.25 &&
              roundtrip.virtual_gamepad_opacity == 0.45, "Persist all settings")
        var invalid = prefs
        for opacity in [0.0, 0.149, 1.01] {
            invalid.virtual_gamepad_opacity = opacity
            let data = try encoder.encode(invalid)
            check(Preferences.decode(data) == nil, "Reject opacity outside range")
        }
        invalid = prefs
        invalid.virtual_gamepad_layout = ["surprise": Location(x: 0.5, y: 1)]
        var data = try encoder.encode(invalid)
        check(Preferences.decode(data) == nil, "Reject unrecognized group")
        invalid.virtual_gamepad_layout = ["dpad": Location(x: -0.01, y: 1)]
        data = try encoder.encode(invalid)
        check(Preferences.decode(data) == nil, "Reject offscreen group")
        check(Preferences.decode(nil) == nil && Preferences.decode(Data()) == nil, "Damaged preferences fail safely")
        if let installation = Installation.find() {
            check(installation.executable.lastPathComponent == "XStreaming", "Exact executable")
            check(!installation.matches(NSRunningApplication.current), "Test process cannot be targeted")
            check(!installation.matches(nil), "Nil process cannot be targeted")
        }
        print("Swift process, route, input and settings assertions passed: \(checks)")
    }
}
