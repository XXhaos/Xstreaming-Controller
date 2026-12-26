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
