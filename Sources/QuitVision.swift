import CoreGraphics
import Foundation
import Vision

/// All positions refer to the normalized 1280×720 video. Labels exist only
/// while this operation is active and never cross the companion connection.
struct GameTile: Equatable {
    let row: Int
    let title: String
    static func key(_ raw: String) -> String {
        raw.lowercased().replacingOccurrences(of: "™m", with: "").filter { $0.isLetter || $0.isNumber }
    }
    static func matches(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        // Treat a sequel or similarly named edition as a different game.
        // If the dashboard truncates a name we cannot prove the match.
        return a == b
    }
}

struct GameGuide: Equatable {
    let row: Int
    let tiles: [GameTile]
    var selected: GameTile? { tiles.first { abs($0.row - row) <= 10 } }

    // A refresh in the other recent titles must not stall the focused row.
    // The target and any selected title still need two independent readings.
    func agrees(with other: GameGuide, target: GameTile?, otherTarget: GameTile?) -> Bool {
        func same(_ a: GameTile?, _ b: GameTile?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return abs(a.row - b.row) < 8 && GameTile.matches(a.title, b.title)
        }
        guard abs(row - other.row) < 6, same(selected, other.selected),
              same(target, otherTarget) else { return false }
        if target != nil { return true }
        // A missing target can lead to the library or a "no game" result.
        // Don't make either decision from an incomplete, changing list.
        return tiles.count == other.tiles.count && zip(tiles, other.tiles).allSatisfy { same($0, $1) }
    }
}

struct GameOptions: Equatable {
    let title: String
    let row: Int
    let quit: Int?
    // Absence of OCR text is never evidence that a game stopped.
    let inactive: Bool
    var application = false
    var onQuit: Bool { quit.map { abs($0 - row) <= 5 } == true }
    var isVerifiedMenu: Bool {
        !title.isEmpty && (130...625).contains(row) &&
            (application || (inactive && quit == nil) || (!inactive && quit != nil))
    }
}

extension GuidePage {
    var canDismissForGames: Bool {
        switch self {
        case .people, .chats, .activity, .capture, .profile: return true
        default: return false
        }
    }
}

enum GameScreen: Equatable {
    case outside, uncertain
    case tab(GuidePage, Int)
    case guide(GameGuide)
    case options(GameOptions)
}

extension GuideImage {
    private struct Label {
        let raw: String
        let x: Int, y: Int
        var key: String { GameTile.key(raw) }
        var text: String { raw.lowercased().filter { !$0.isWhitespace } }
    }
    private func labels(_ x: Int, _ y: Int, _ width: Int, _ height: Int, scale: Int = 1) throws -> [Label] {
        guard var tile = image.cropping(to: CGRect(x: x, y: y, width: width, height: height)) else { return [] }
        if scale > 1 {
            guard let ctx = CGContext(data: nil, width: width * scale, height: height * scale,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
            ctx.interpolationQuality = .high
            ctx.draw(tile, in: CGRect(x: 0, y: 0, width: width * scale, height: height * scale))
            guard let enlarged = ctx.makeImage() else { return [] }
            tile = enlarged
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.019
        try VNImageRequestHandler(cgImage: tile).perform([request])
        return (request.results ?? []).compactMap {
            guard let best = $0.topCandidates(1).first, best.confidence >= 0.29 else { return nil }
            return Label(
                raw: best.string, x: x + Int($0.boundingBox.minX * CGFloat(width)),
                y: y + Int((1 - $0.boundingBox.midY) * CGFloat(height)))
        }.sorted { $0.y < $1.y }
    }

    // The Guide over an HDR game can be far darker than the dashboard.
    // Require a complete, symmetric outline at the expected panel edges,
    // with two horizontal bands, rather than relying on Xbox green.
    func gameFocus(center: Bool) -> Int? {
        let l = center ? 485 : 58
        let r = center ? 794 : 404
        let h = center ? 45 : 70
        func accent(_ c: Color) -> Bool {
            let hi = max(c.r, c.g, c.b)
            let lo = min(c.r, c.g, c.b)
            return (hi >= 72 && hi - lo >= 26) || lo > 157
        }
        var bands = [[(Int, Color)]]()
        for y in 84...662 {
            let c = color(l + 54, y)
            guard accent(c), c.distance(color(l + 54, y - 6)) > 37, c.distance(color(l + 54, y + 6)) > 37 else {
                continue
            }
            var count = 0
            var match = 0
            for x in stride(from: l + 18, through: r - 18, by: 8) {
                count += 1
                let sample = color(x, y)
                if accent(sample), c.distance(sample) <= 56 { match += 1 }
            }
            guard match * 100 >= count * 83 else { continue }
            if let last = bands.last?.last, y - last.0 <= 2 {
                bands[bands.count - 1].append((y, c))
            } else {
                bands.append([(y, c)])
            }
        }
        // An active game's HDR and SDR menus have different amounts of
        // glow. Use the solid stroke, not the midpoint of the glow band.
        let edges = bands.filter { (1...14).contains($0.count) }.compactMap { band in
            band.max { a, b in
                let ca = a.1
                let cb = b.1
                return ca.r + ca.g + ca.b < cb.r + cb.g + cb.b
            }
        }
        var valid = [Int]()
        for (i, edge) in edges.enumerated() {
            for next in edges.dropFirst(i + 1) where abs(next.0 - edge.0 - h) <= 5 && next.1.distance(edge.1) < 68 {
                func side(_ axis: Int) -> Bool {
                    (axis - 5...axis + 5).contains { x in
                        let ys = stride(from: edge.0 + 7, through: next.0 - 7, by: 3)
                        let n = ys.filter {
                            let v = color(x, $0)
                            return accent(v) && v.distance(edge.1) < 72
                        }.count
                        return n >= (next.0 - edge.0 - 14) / 4
                    }
                }
                if side(l), side(r) { valid.append((edge.0 + next.0) / 2) }
            }
        }
        return valid.count == 1 ? valid[0] : nil
    }

    // The Xbox Quit glyph consists of two bright diagonal strokes. Check
    // each arm and the darker gaps, including when the row is selected.
    func hasQuitMark(_ y: Int) -> Bool {
        guard (130...625).contains(y) else { return false }
        func level(_ a: Int, _ b: Int) -> Int {
            let v = color(a, b)
            return (v.r + 2 * v.g + v.b) / 4
        }
        for cy in y - 3...y + 3 {
            for cx in 517...522 {
                let background = [level(cx - 8, cy), level(cx + 8, cy), level(cx, cy - 8), level(cx, cy + 8)].sorted()[
                    2]
                guard level(cx, cy) > background + 32 else { continue }
                let matches = [(-1, -1), (1, -1), (-1, 1), (1, 1)].allSatisfy { dx, dy in
                    (2...6).filter { d in
                        let px = cx + dx * d
                        let py = cy + dy * d
                        return max(level(px - 1, py), level(px, py), level(px + 1, py)) > background + 35
                    }.count >= 4
                }
                if matches { return true }
            }
        }
        return false
    }

    private static let homes: Set<String> = ["主页", "主頁", "首頁", "首页", "主畫面", "home"]
    private static let libraries: Set<String> = [
        "我的游戏和应用", "我的遊戲和應用程式", "我的遊戲和應用", "我的游戏和应用程序", "mygames&apps", "mygamesandapps",
    ]
    private static let disconnects: Set<String> = ["断开连接", "中斷連線", "中断连接", "斷開連線", "disconnect"]
    private static let cards: Set<String> = ["游戏卡片", "遊戲卡片", "遊戲卡", "gamecard"]
    private static let manages: Set<String> = [
        "管理游戏和附加内容", "管理遊戲和附加元件", "管理遊戲和附加內容", "managegameandadd-ons", "managegame&add-ons",
    ]
    private static let appCards: Set<String> = ["应用卡片", "應用程式卡片", "應用程式卡", "appcard"]
    private static let appManagers: Set<String> = ["管理应用", "管理應用程式", "manageapp"]
    private static let exits: Set<String> = ["退出", "結束", "離開", "quit"]
    private static let supports: Set<String> = ["xboxsupport", "xbox支持", "xbox支援"]

    private func verifiedHomeRows(_ top: [Label]) -> Bool {
        let home = top.filter { abs($0.y - 158) < 12 && abs($0.x - 131) < 15 }
        let library = top.filter { abs($0.y - 230) < 12 && abs($0.x - 131) < 15 }
        return home.count == 1 && library.count == 1 && Self.homes.contains(home[0].text)
            && Self.libraries.contains(library[0].text) && abs(home[0].x - library[0].x) <= 12
    }

    private func gameHomeVisible() throws -> Bool {
        for scale in [1, 2] {
            if try verifiedHomeRows(labels(105, 120, 280, 150, scale: scale)) { return true }
        }
        // In compressed video the icon can merge with the first character.
        // The two independent line crops must still agree on both axes.
        let home = try labels(118, 137, 200, 42, scale: 2)
        let library = try labels(118, 208, 267, 46, scale: 2)
        return verifiedHomeRows(home + library)
    }

    private func otherPanel(or fallback: GameScreen) throws -> GameScreen {
        // Other Guide tabs have different focus heights. Opening Guide over
        // one of them would actually close it. Exclude nested profile pickers.
        guard let focus = focus() else { return fallback }
        guard !focus.picker else { return .uncertain }
        let page = try read(checkLogin: false).page
        return page.canDismissForGames ? .tab(page, focus.middle) : .uncertain
    }

    func gameScreen() throws -> GameScreen {
        let side = gameFocus(center: false)
        let center = gameFocus(center: true)
        guard side == nil || center == nil else { return .uncertain }
        if let row = center { return try optionScreen(row) }
        guard let row = side else { return try otherPanel(or: .outside) }
        // Low bitrate frames often yield only "主". Never accept a fragment.
        guard try gameHomeVisible() else {
            return try otherPanel(or: .uncertain)
        }
        let labels = try labels(124, 281, 269, 309).filter { (124...156).contains($0.x) }
        // A two-line remote-play/disconnect entry, when present, occupies
        // one whole slot. Never open options on it or use its owner's name.
        let ignore = labels.filter { Self.disconnects.contains($0.text) }.map(\.y)
        var tiles = [GameTile]()
        for label in labels {
            guard !ignore.contains(where: { abs($0 - label.y) < 45 }),
                !labels.contains(where: { abs($0.y - label.y) > 0 && abs($0.y - label.y) < 32 }),
                (303...565).contains(label.y), !label.key.isEmpty,
                !Self.disconnects.contains(label.text)
            else { continue }
            tiles.append(GameTile(row: label.y, title: label.key))
        }
        guard tiles.count <= 4, zip(tiles, tiles.dropFirst()).allSatisfy({ $1.row - $0.row > 55 }) else {
            return .uncertain
        }
        return .guide(GameGuide(row: row, tiles: tiles))
    }

    private func optionScreen(_ row: Int) throws -> GameScreen {
        let menu = try labels(539, 145, 243, 455).filter { $0.x <= 564 }
        let original = try parseOptions(menu, row: row)
        guard original == .uncertain else { return original }
        // Re-read only the body of a compact menu. Each pass must prove the
        // entire structure by itself. Never fill gaps with guessed words, or
        // turn a possible app or a visible Quit action into an inactive game.
        guard (245...530).contains(row),
              !menu.contains(where: { Self.appCards.contains($0.text) || Self.appManagers.contains($0.text) }),
              menu.contains(where: { Self.supports.contains($0.text) && (490...530).contains($0.y) })
        else { return .uncertain }
        // The full panel, its text column and its compact body have different
        // padding around the glyphs. Re-read them at 2x, then use 3x with a
        // narrow or wide margin for small text. Stop before the renderer's
        // freshness deadline even on a slower Mac.
        let deadline = ProcessInfo.processInfo.systemUptime + 0.85
        let crops = [(539,145,243,455,2), (540,225,235,331,2), (537,240,232,296,2),
                     (537,240,232,296,3), (542,242,230,306,3), (535,209,246,340,3)]
        for (x, y, w, h, scale) in crops {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { break }
            let body = try labels(x, y, w, h, scale: scale).filter { $0.x <= 564 }
            if body.contains(where: { Self.appCards.contains($0.text) || Self.appManagers.contains($0.text) }) {
                return .uncertain
            }
            if case .options(let options) = try parseOptions(body, row: row),
               !options.application, !(options.inactive && menu.contains(where: { Self.exits.contains($0.text) })) {
                return .options(options)
            }
        }
        return .uncertain
    }

    private func parseOptions(_ menu: [Label], row: Int) throws -> GameScreen {
        let cards = menu.filter { Self.cards.contains($0.text) }
        // Vision can mix the traditional 遊 with simplified 戏 in one label.
        // Normalize script only for the fixed action, never for game titles.
        let manage = menu.filter {
            Self.manages.contains($0.text) || Self.manages.contains($0.text.replacingOccurrences(of: "遊", with: "游"))
        }
        let exits = menu.filter { Self.exits.contains($0.text) }
        let help = menu.filter { Self.supports.contains($0.text) }
        // Apps such as Settings can precede a running game and also have
        // an X-shaped Quit action. Only ever back out of an app card.
        if cards.isEmpty, manage.isEmpty, help.count == 1,
            let app = menu.first(where: { Self.appCards.contains($0.text) }),
            let manager = menu.first(where: { Self.appManagers.contains($0.text) }),
            let support = help.first, app.y < manager.y, manager.y < support.y, abs(row - app.y) <= 6 {
            let header = try labels(499, app.y - 78, 282, 51).filter {
                $0.x < 534 && abs($0.y - app.y + 54) < 12 && !$0.key.isEmpty
            }
            guard header.count == 1, let title = header.first?.key else { return .uncertain }
            return .options(GameOptions(title: title, row: row, quit: nil, inactive: false, application: true))
        }
        guard cards.count == 1, manage.count == 1, exits.count <= 1, help.count == 1,
            let first = cards.first, let games = manage.first, let last = help.first,
            games.y > first.y, last.y > games.y, row >= first.y - 8, row <= last.y + 8
        else { return .uncertain }
        let header = try labels(499, first.y - 78, 282, 51).filter {
            $0.x < 534 && abs($0.y - first.y + 54) < 12 && !$0.key.isEmpty
        }
        guard header.count == 1, let title = header.first?.key else { return .uncertain }
        if let exit = exits.first {
            guard (42...55).contains(exit.y - games.y), (54...73).contains(last.y - exit.y),
                hasQuitMark(exit.y)
            else { return .uncertain }
            return .options(GameOptions(title: title, row: row, quit: exit.y, inactive: false))
        }
        guard (54...73).contains(last.y - games.y),
            !menu.contains(where: { $0.y > games.y + 10 && $0.y < last.y - 10 })
        else { return .uncertain }
        return .options(GameOptions(title: title, row: row, quit: nil, inactive: true))
    }
}
