import Foundation
import Vision

extension GuideImage {
    private struct ProfileText {
        let raw: String
        let x: Int, y: Int, w: Int
        var word: String {
            raw.lowercased().filter { !$0.isWhitespace && !"?？".contains($0) }
        }
    }

    private func profileText(_ x: Int, _ y: Int, _ w: Int, _ h: Int, latin: Bool = false) throws -> [ProfileText] {
        guard let tile = image.cropping(to: CGRect(x:x, y:y, width:w, height:h)) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = latin ? ["en-US"] : ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.012
        try VNImageRequestHandler(cgImage:tile).perform([request])
        return (request.results ?? []).compactMap { item in
            guard let best = item.topCandidates(1).first, best.confidence >= 0.29 else { return nil }
            let box = item.boundingBox
            return ProfileText(raw: best.string, x:x + Int(box.minX * CGFloat(w)),
                y:y + Int((1-box.midY) * CGFloat(h)), w:Int(box.width * CGFloat(w)))
        }
    }

    // Check all four strokes, including the ends of the rectangle. The
    // default selection in the Xbox removal dialog is the Cancel button.
    private func outline(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> Bool {
        // Position reference samples on straight edges, away from rounded corners.
        func edge(_ horizontal: Bool, _ offset: Int) -> Bool {
            let cx = horizontal ? x : x + offset
            let cy = horizontal ? y + offset : y
            let length = horizontal ? width : height
            return (-3...3).contains { adjust in
                let px = cx + (horizontal ? length/2 : adjust)
                let py = cy + (horizontal ? adjust : length/2)
                let ref = color(px,py)
                guard ref.accent else { return false }
                let points = Array(stride(from: 10, through: length-10, by: 6))
                let count = points.filter { d in
                    let xx = cx + (horizontal ? d : adjust)
                    let yy = cy + (horizontal ? adjust : d)
                    let c = color(xx,yy)
                    let b = color(xx+(horizontal ? 0 : 8),yy+(horizontal ? 8 : 0))
                    let a = color(xx-(horizontal ? 0 : 8),yy-(horizontal ? 8 : 0))
                    return c.accent && c.distance(ref) < 105 && c.distance(b) > 43 && c.distance(a) > 43
                }.count
                return count*4 >= points.count*3
            }
        }
        return edge(true,0) && edge(true,height) && edge(false,0) && edge(false,width)
    }

    private func selectedPortrait() -> Bool {
        let ref = color(640,228)
        guard ref.accent else { return false }
        let hits = (0..<32).filter { n in
            let a = Double(n) * .pi / 16
            return (128...133).contains { r in
                let sample = color(Int((639.5 + Double(r)*cos(a)).rounded()), Int((359 + Double(r)*sin(a)).rounded()))
                return sample.accent && ref.distance(sample) < 113
            }
        }
        return hits.count >= 28
    }

    private func neighbor(_ x: Int) -> Bool? {
        // Require either a populated neighboring portrait/name or a clean
        // empty margin. Never infer an end from a missing OCR observation.
        let backdrop = color(x,178)
        var portrait = 0, label = 0
        for y in stride(from:270, through:449, by:5) {
            for px in stride(from:x-86, through:x+86, by:5) where color(px,y).distance(backdrop) > 55 { portrait += 1 }
        }
        for y in stride(from:498, through:527, by:2) {
            for px in stride(from:x-97, through:x+97, by:2) where color(px,y).distance(backdrop) > 132 { label += 1 }
        }
        if portrait < 6 && label < 3 { return false }
        if portrait >= 34 && label >= 8 { return true }
        return nil
    }

    /// The multilingual recognizer can confuse narrow Latin glyphs next to
    /// the much smaller discriminator. Use independent English passes for
    /// Latin labels. Never substitute a known name or infer missing digits.
    static func reconcileLatin(_ raw: XboxTag, _ a: XboxTag?, _ b: XboxTag?) -> XboxTag? {
        guard let a, a == b, a.key.allSatisfy(\.isASCII),
              raw.key.count == a.key.count,
              raw.key.drop(while: { $0 != "#" }) == a.key.drop(while: { $0 != "#" }) else { return nil }
        return a
    }

    // A narrow CJK glyph can be dropped even when the discriminator is
    // intact. Reject this frame instead of guessing from a saved profile.
    static func reconcileMultilingual(_ first: XboxTag, _ second: XboxTag?) -> XboxTag? {
        guard first == second else { return nil }
        return first
    }

    private func focusedName() throws -> XboxTag? {
        func read(_ x: Int, _ y: Int, _ w: Int, _ h: Int, latin: Bool) throws -> XboxTag? {
            let names = try profileText(x,y,w,h,latin:latin).filter { abs($0.y-510) < 9 }
            guard names.count == 1, let line = names.first,
                  abs(line.x+line.w/2-640) < 15, line.x > x+1, line.x+line.w < x+w-1
            else { return nil }
            return XboxTag(line.raw)
        }
        guard let raw = try read(475,488,330,50,latin:false) else { return nil }
        if !raw.key.allSatisfy(\.isASCII) {
            let check = try read(482,486,316,52,latin:false)
            return Self.reconcileMultilingual(raw,check)
        }
        let a = try read(482,486,316,52,latin:true)
        let b = try read(470,483,340,54,latin:true)
        return Self.reconcileLatin(raw,a,b)
    }

    private func cardScreen() throws -> ProfileScreen {
        let heading = try profileText(415,78,450,93)
        guard heading.contains(where: { abs($0.y-125) <= 9 && abs($0.x+$0.w/2-640) < 12 &&
            ["你想移除谁","您想移除谁","你想移除誰","您想移除誰","whodoyouwanttoremove"].contains($0.word) }),
            let left = neighbor(375), let right = neighbor(903) else { return .unknown }
        guard let tag = try focusedName() else { return .unknown }
        let status = try profileText(490,177,300,55)
        let signed = status.contains { ["已登录","已登入","signedin"].contains($0.word) }
        return .cards(ProfileCard(tag:tag, left:left, right:right, signedIn:signed))
    }

    static func confirmationTag(_ title: String) -> XboxTag? {
        let compact = title.lowercased().filter { !$0.isWhitespace && !"?？".contains($0) }
        for (head,tail) in [("将","从此xbox主机移除"),("將","從此xbox主機移除"),
                            ("remove","fromthisxbox"),("remove","fromthisconsole")] {
            guard compact.hasPrefix(head), compact.hasSuffix(tail), compact.count > head.count + tail.count else { continue }
            return XboxTag(String(compact.dropFirst(head.count).dropLast(tail.count)))
        }
        return nil
    }

    private func removalScreen(_ remove: Bool) throws -> ProfileScreen {
        let title = try profileText(71,148,1127,59).filter { abs($0.y-175) < 10 && abs($0.x-100)<16 }
        let buttons = try profileText(83,477,456,82)
        guard title.count == 1, let text = title.first, let tag = Self.confirmationTag(text.raw),
              buttons.contains(where: { abs($0.x+$0.w/2-198) < 12 && abs($0.y-518) < 8 &&
                  ["移除","删除","刪除","remove"].contains($0.word) }),
              buttons.contains(where: { abs($0.x+$0.w/2-412) < 12 && abs($0.y-518) < 8 &&
                  ["取消","cancel"].contains($0.word) }) else { return .unknown }
        let body = try profileText(75,218,1118,90)
        guard body.contains(where: { $0.word.hasPrefix(tag.key) && $0.word.contains("xbox") }),
              body.contains(where: { $0.word.hasPrefix(tag.key) && $0.word.contains("microsoft") })
        else { return .unknown }
        return .prompt(tag,remove:remove)
    }

    private static let accountWords = ["帐户","账户","帳戶","账号","帳號","account"]
    private static let removeWords = ["删除帐户","删除账户","删除账号","移除帳戶","移除帳號","刪除帳戶","removeaccounts"]
    private func settingsScreen() throws -> ProfileScreen? {
        // Pages with no left settings rail take a cheaper path.
        let rows = [139,206,251,296,342,387,432]
        let choices = rows.filter { y in
            let a = color(318,y)
            return a.accent && (y-15...y+15).filter { a.distance(color(318,$0)) < 68 }.count >= 26
        }
        guard choices.count == 1, let y = choices.first else { return nil }
        let menu = try profileText(30,151,270,320)
        let accounts = menu.filter { Self.accountWords.contains($0.word) }
        guard accounts.count == 1, let account = accounts.first,
              menu.contains(where: { ["常规","一般","general"].contains($0.word) }),
              menu.contains(where: { ["系统","系統","system"].contains($0.word) }),
              let target = rows.first(where: { abs(account.y-$0)<10 }) else { return nil }
        if [16,50,230,281,304].allSatisfy({ color($0,y).distance(color(318,y)) < 78 }) {
            return .sidebar(y,target)
        }
        guard y == target else { return .unknown }
        let labels = try profileText(736,122,385,413)
        guard labels.contains(where: { Self.removeWords.contains($0.word) && abs($0.y-467)<11 && $0.x < 772 }),
              labels.contains(where: { ["家庭设置","家庭設定","familysettings"].contains($0.word) && abs($0.y-369)<11 })
        else { return .unknown }
        var boxes = [(Int,Int)]()
        for x in 0...1 {
            for row in 0...3 where outline(376 + 303*x,123 + 99*row,299,95) { boxes.append((x,row)) }
        }
        guard boxes.count == 1, let box = boxes.first else { return .unknown }
        return .grid(box.0,box.1)
    }

    func profileScreen() throws -> ProfileScreen {
        if selectedPortrait() { return try cardScreen() }
        let remove = outline(94,482,208,73), cancel = outline(307,482,208,73)
        if remove || cancel { return remove == cancel ? .unknown : try removalScreen(remove) }
        if let focus = focus() {
            let guide = try read(checkLogin:false)
            switch guide.page {
            case .home, .people, .chats, .activity, .capture:
                return .guide(guide.page, focus.middle, nil)
            case .profile:
                let items = try profileText(95,160,295,420)
                let settings = items.filter { ["设置","設定","settings"].contains($0.word) && $0.x <= 122 }
                guard settings.count == 1, let item = settings.first, let switcher = guide.target,
                      item.y > switcher + 24 && (290...520).contains(item.y) else { return .unknown }
                return .guide(.profile,focus.middle,item.y)
            default: return .unknown
            }
        }
        if let settings = try settingsScreen() { return settings }
        return .outside
    }
}
