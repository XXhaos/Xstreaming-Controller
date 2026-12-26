import Foundation

struct Location: Codable {
    var x: Double
    var y: Double
}

struct Preferences: Codable {
    var virtual_gamepad_enabled = true
    var virtual_gamepad_opacity = 0.60
    var virtual_gamepad_scale = 1.0
    var virtual_gamepad_position = "standard"
    var virtual_gamepad_layout: [String: Location] = [:]

    static let defaultsKey = "VirtualGamepad.v1"
    static let groups: Set<String> = ["leftTop", "rightTop", "dpad", "face", "leftStick", "rightStick", "system"]

    static func decode(_ data: Data?) -> Preferences? {
        guard let data, let value = try? JSONDecoder().decode(Preferences.self, from: data),
              (0.15...1).contains(value.virtual_gamepad_opacity), (0.65...1.5).contains(value.virtual_gamepad_scale),
              ["standard", "raised", "inset"].contains(value.virtual_gamepad_position),
              value.virtual_gamepad_layout.allSatisfy({ groups.contains($0.key) &&
                  (0...1).contains($0.value.x) && (0...1).contains($0.value.y) }) else { return nil }
        return value
    }

    static func read() -> Preferences {
        decode(UserDefaults.standard.data(forKey: defaultsKey)) ?? Preferences()
    }

    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.defaultsKey) }

    var json: JSONObject {
        guard let data = try? JSONEncoder().encode(self),
              let value = try? JSONSerialization.jsonObject(with: data) as? JSONObject else { return [:] }
        return value
    }
}
