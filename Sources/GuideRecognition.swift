import Vision
import Foundation
import CoreText

private let menuLanguages = ["zh-Hans", "zh-Hant", "en-US"]

private func localTextRequest(languages: [String]) -> VNRecognizeTextRequest {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = languages
    request.usesLanguageCorrection = false
    return request
}

extension GuideImage {
    // Vision may need to prepare recognition models once per installation.
    // Prepare each variant off the main thread using only a generated label.
    // This work has no access to the clipboard, player or real screen.
    static func prepareRecognition(digitsOnly: Bool) throws {
        guard let ctx = CGContext(data: nil, width: 480, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x:0, y:0, width:480, height:96))
        let text = NSAttributedString(string:"Xbox Remote Play", attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 24, nil)
        ])
        ctx.textPosition = CGPoint(x: 20, y: 32)
        CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        guard let example = ctx.makeImage() else { return }
        let languages = digitsOnly ? ["en-US"] : menuLanguages
        try VNImageRequestHandler(cgImage:example).perform([localTextRequest(languages:languages)])
    }
}

enum GuidePage: Equatable {
    case unknown, home, people, chats, activity, capture, profile, picker, signIn, blocked
}

struct GuideReading: Equatable {
    var page: GuidePage = .unknown
    var focus: GuideFocus?
    var target: Int?
    var plus = false
    var guest = false
    var content: [UInt8] = []
    var code: DeviceCode?

    func changed(from old: GuideReading) -> Bool {
        if page != old.page || focus?.picker != old.focus?.picker { return true }
        guard let focus, let before = old.focus else { return false }
        if abs(focus.middle - before.middle) > 12 { return true }
        guard page == .picker, !content.isEmpty, content.count == old.content.count else { return false }
        // A scrolling list can keep the highlight in the same place. Compare
        // the row's visual content in memory without retaining names.
        let different = zip(content, old.content).reduce(0) { $0 + (abs(Int($1.0)-Int($1.1)) > 32 ? 1 : 0) }
        return different * 100 > content.count * 4
    }

    var confirmedRow: Int? {
        guard let focus, let target, focus.contains(target), abs(focus.middle-target) <= 8,
              (38...62).contains(focus.bottom-focus.top) else { return nil }
        if page == .profile && !focus.picker { return focus.middle }
        if page == .picker && focus.picker && plus && !guest { return focus.middle }
        return nil
    }
}

extension GuideImage {
    private struct Line {
        let text: String
        let possibleCode: DeviceCode?
        let x: Int, y: Int, width: Int
        let accuracy: Float
    }
    private static func normalized(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace && !"？?！!。".contains($0) }
    }

    private static let add = Set(["添加新用户", "新增使用者", "新增使用者帳戶", "新增帳戶", "新增帳號", "新增", "添加新账户", "添加新帐户", "添加新账号", "addnew"])
    private static let switcher = Set(["添加或切换", "新增或切換", "新增或切换", "addorswitch"])
    private static let guest = Set(["添加访客", "添加来宾", "新增來賓", "新增訪客", "addguest", "addaguest"])
    private static let heading = Set(["您是谁", "你是谁", "您是誰", "你是誰", "whoareyou", "who'splaying", "誰在玩", "谁在玩"])
    private static let profile = Set(["档案和系统", "个人资料和系统", "設定檔與系統", "設定檔和系統", "profile&system", "profileandsystem"])
    private static let homeTitles = Set(["主页","主頁","首頁","首页","主畫面","home"])
    private static let libraryTitles = Set(["我的游戏和应用","我的遊戲和應用程式","我的遊戲和應用","我的游戏和应用程序","mygames&apps","mygamesandapps"])

    private func lines(_ image: CGImage, language: [String]) throws -> [Line] {
        let request = localTextRequest(languages: language)
        request.minimumTextHeight = 0.012
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { item in
            guard let best = item.topCandidates(1).first else { return nil }
            let r = item.boundingBox
            return Line(text: Self.normalized(best.string), possibleCode: DeviceCode(best.string), x: Int(r.minX * CGFloat(image.width)),
                y: Int((1 - r.midY) * CGFloat(image.height)), width: Int(r.width * CGFloat(image.width)), accuracy: best.confidence)
        }
    }

    // Vision sometimes drops the last character of the highlighted Home
    // label on a full Guide image. Read both rows together without the icons.
    // A partial word or focus rectangle alone never authorizes a tab change.
    func verifiedHomeRows(_ focus: GuideFocus) throws -> Bool {
        guard !focus.picker, (143...172).contains(focus.middle),
              (62...82).contains(focus.bottom-focus.top) else { return false }
        let box = CGRect(x:105, y:120, width:280, height:150)
        guard let tile = image.cropping(to: box) else { return false }
        let rows = try lines(tile, language:menuLanguages).filter { $0.x <= 52 && $0.accuracy >= 0.29 }
        let first = rows.filter { abs($0.y + 120 - focus.middle) <= 10 }
        let second = rows.filter { (55...90).contains($0.y + 120 - focus.middle) }
        guard first.count == 1, second.count == 1,
              let home = first.first, let library = second.first else { return false }
        return abs(home.x - library.x) <= 12 && Self.homeTitles.contains(home.text) &&
            Self.libraryTitles.contains(library.text)
    }

    private func rowPrint(_ focus: GuideFocus) -> [UInt8] {
        var result = [UInt8]()
        for y in stride(from: focus.middle-15, through: focus.middle+15, by: 3) {
            for x in stride(from: 125, through: 368, by: 4) {
                let c = color(x,y)
                result.append(UInt8((c.r + c.g * 2 + c.b) / 4))
            }
        }
        return result
    }

    // Xbox renders a plus next to the Add new action. User profiles have
    // an avatar and guest actions have a different glyph. Never select on
    // icon or a substring alone, even if a gamertag resembles the label.
    func hasPlus(at row: Int) -> Bool {
        guard (85...680).contains(row) else { return false }
        for y in (row-4)...(row+4) {
            for x in 138...152 {
                let center = color(x,y)
                let lum = (center.r + center.g + center.b) / 3
                let bg = color(x-13,y+8)
                if abs(lum - (bg.r + bg.g + bg.b) / 3) < 85 { continue }
                func matching(_ dx: Int, _ dy: Int) -> Bool { color(x+dx,y+dy).distance(center) < 195 }
                let arms = (-6...6).filter { matching($0,0) && matching(0,$0) }.count
                let corners = [-5,5].flatMap { dx in [-5,5].map { dy in matching(dx,dy) } }
                if arms >= 11 && !corners.contains(true) { return true }
            }
        }
        return false
    }

    func read(checkLogin: Bool) throws -> GuideReading {
        let focus = focus()
        // During Guide navigation there is nothing actionable without an
        // outline. Exclude the game on the right from routine menu OCR.
        if !checkLogin && focus == nil { return GuideReading() }
        let guide = CGRect(x:0, y:0, width:512, height:720)
        let region = checkLogin ? image : image.cropping(to:guide) ?? image
        let all = try lines(region, language: menuLanguages)
        let left = all.filter { $0.x < 430 && $0.x + $0.width <= 485 }
        if checkLogin {
            let words = all.map(\.text)
            func any(_ terms: [String]) -> Bool { words.contains { word in terms.contains { word.contains($0) } } }
            if any(["无法在远程","远程游戏期间","串流时无法","远端游玩期间","無法在遠端","notavailableduringremoteplay","can'tdothiswhilestreaming","unabletosignin","无法登录","無法登入","出现问题","出現問題","somethingwentwrong"]) {
                return GuideReading(page:.blocked)
            }
            // Recognize only the sign-in prompt and its device-code region.
            // No account name, password, PIN, or QR data leaves this frame.
            let identity = any(["登录","登入","signin","microsoft帐户","microsoft账户","microsoft帳戶","microsoftaccount"])
            let form = any(["电子邮件","电子邮箱","電子郵件","電郵","email,phone","emailaddress","phoneorskype","電子信箱","手机号","手机号或skype","輸入您的","创建一个","建立一個","createone","创建帐户","创建账户","microsoft.com/link","microsoft.com/remoteconnect","輸入代碼","手机或电脑","在其他设备上","使用其他设备","使用其他裝置","useanotherdevice","useadifferentdevice","signinusinganotherdevice","使用手機","使用手机","用其他设备"])
            let brand = any(["microsoft","微软","微軟"])
            let heading = left.contains { line in
                (24...178).contains(line.x) && (132...254).contains(line.y) &&
                    ["登录","登入","signin"].contains(line.text) && line.accuracy >= 0.29
            }
            let identityMark = left.contains { line in
                line.x < 325 && (82...182).contains(line.y) &&
                    (line.text.contains("microsoft") || line.text.contains("xbox"))
            }
            let link = all.contains { line in
                line.x > 830 && (202...384).contains(line.y) &&
                    ["www.microsoft.com/link","microsoft.com/link","https://www.microsoft.com/link"].contains(line.text)
            }
            let labels = all.filter { line in
                guard line.x > 850, (280...432).contains(line.y) else { return false }
                let prompt = line.text.trimmingCharacters(in:CharacterSet(charactersIn:"2:：.、"))
                return ["输入此代码","输入此代码以登录","输入以下代码","輸入此代碼","輸入此程式碼","輸入此驗證碼","輸入以下代碼","enterthiscode","enterthecode"].contains(prompt)
            }
            if link && labels.count == 1 && heading && identityMark {
                let y = labels[0].y
                let values = all.filter { $0.x > 885 && (y+16...y+70).contains($0.y) && $0.width > 115 }.compactMap(\.possibleCode)
                let code = values.count <= 1 ? try readDigits(under:y,fullFrame:values.first) : nil
                return GuideReading(page:.signIn,code:code)
            }
            if identity && form && brand && focus == nil { return GuideReading(page:.signIn) }
        }
        guard let focus else { return GuideReading() }
        if focus.picker {
            guard left.contains(where: { (88...163).contains($0.x) && (23...70).contains($0.y) && Self.heading.contains($0.text) }) else {
                return GuideReading(focus:focus)
            }
            var result = GuideReading(page:.picker,focus:focus,content:rowPrint(focus))
            let labels = left.filter { line in
                guard line.x >= 118 && line.x <= 200 && line.y >= 84 else { return false }
                let label = String(line.text.drop(while: {"+＋十".contains($0)}))
                return Self.add.contains(label)
            }
            if labels.count == 1 { result.target = labels[0].y }
            if focus.bottom-focus.top < 63 {
                result.guest = left.contains { (118...200).contains($0.x) && focus.contains($0.y) &&
                    $0.accuracy >= 0.29 && Self.guest.contains($0.text) }
            }
            if focus.bottom-focus.top < 63 && hasPlus(at: focus.middle) {
                let rect = CGRect(x: 168, y: focus.top+4, width: 270, height: focus.bottom-focus.top-8)
                if let tile = image.cropping(to: rect) {
                    let separate = try lines(tile,language:menuLanguages)
                    if separate.count == 1, let candidate = separate.first,
                       candidate.accuracy >= 0.29, candidate.x <= 26, Self.add.contains(candidate.text),
                       labels.count <= 1, result.target.map({focus.contains($0)}) ?? true {
                        result.plus = true
                        result.target = focus.middle
                    }
                }
            }
            return result
        }
        let main = left.filter { (46...158).contains($0.x) }
        func has(_ terms: [String]) -> Bool { main.contains { terms.contains($0.text) } }
        let headings = main.filter { (88...141).contains($0.y) && $0.x < 115 }.map(\.text)
        func header(_ terms: [String]) -> Bool { headings.contains(where: {terms.contains($0)}) }
        if headings.contains(where: {Self.profile.contains($0)}) {
            let rows = main.filter { $0.x <= 112 && $0.y >= 145 && $0.accuracy >= 0.29 && Self.switcher.contains($0.text) }
            if rows.count == 1 { return GuideReading(page:.profile,focus:focus,target:rows[0].y) }
            return GuideReading(focus:focus)
        }
        if main.contains(where: { Self.homeTitles.contains($0.text) }) &&
            main.contains(where: { Self.libraryTitles.contains($0.text) }) {
            return GuideReading(page:.home,focus:focus)
        }
        if header(["用户","使用者","人員","人员","好友","people"]) && has(["好友","朋友","查找组","寻找群组","friends","findsomeone"]) {
            return GuideReading(page:.people,focus:focus)
        }
        if headings.contains(where: {$0.hasSuffix("聊天") || $0 == "parties&chats" || $0 == "partiesandchats"}) &&
           has(["聊天请求","聊天要求","聊天邀請","訊息要求","聊天","chats","chatrequests","messagerequests","startaparty"]) {
            return GuideReading(page:.chats,focus:focus)
        }
        if header(["游戏活动","遊戲活動","gameactivity"]) { return GuideReading(page:.activity,focus:focus) }
        if header(["捕获和共享","捕获和分享","擷取與分享","擷取和分享","capture&share","captureandshare"]) {
            return GuideReading(page:.capture,focus:focus)
        }
        if try verifiedHomeRows(focus) { return GuideReading(page:.home,focus:focus) }
        return GuideReading(focus:focus)
    }
}

extension GuideImage {
    /// Independent Latin OCR on a tight crop. The caller must also match
    /// Microsoft, the link and the "Enter this code" prompt on the same page.
    func readDigits(under label: Int, fullFrame: DeviceCode?) throws -> DeviceCode? {
        guard (280...432).contains(label),
              let region = image.cropping(to:CGRect(x:900,y:label+14,width:363,height:61)) else { return nil }
        let req = localTextRequest(languages: ["en-US"])
        try VNImageRequestHandler(cgImage:region).perform([req])
        let blocks = (req.results ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        guard !blocks.isEmpty, blocks.count <= 8 else { return nil }
        var literal = ""
        for block in blocks {
            guard let line = block.topCandidates(1).first, line.confidence >= 0.29 else { return nil }
            literal += line.string
        }
        guard let candidate = DeviceCode(literal), fullFrame == nil || candidate == fullFrame else { return nil }
        return candidate
    }
}
