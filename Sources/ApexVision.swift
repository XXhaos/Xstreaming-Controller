import Foundation
import Vision

extension GameTile {
    static func isApex(_ key: String) -> Bool {
        ["apexlegends","apex英雄"].contains(key)
    }
}

enum ApexScreen: Equatable {
    case outside, unknown
    case tab(GuidePage, Int)
    case guide(GameGuide), options(GameOptions)
    case libraryShortcut, gamesRail, installed(Int,Int,Bool), playCard
    case welcome, title, lobby, pause, confirmation
    var signedOut: Bool { self == .welcome || self == .title }
    var canOpenGuide: Bool {
        switch self {
        case .outside, .gamesRail, .installed, .playCard: return true
        default: return false
        }
    }
}

extension GuideImage {
    private struct ApexText {
        let text: String
        let x: Int, y: Int
    }
    private func apexText(_ x: Int, _ y: Int, _ w: Int, _ h: Int) throws -> [ApexText] {
        guard let tile=image.cropping(to:CGRect(x:x,y:y,width:w,height:h)) else { return [] }
        let r=VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.recognitionLanguages=["zh-Hans","zh-Hant","en-US"]
        r.usesLanguageCorrection=false
        r.minimumTextHeight=0.012
        try VNImageRequestHandler(cgImage:tile).perform([r])
        return (r.results ?? []).compactMap {
            guard let t=$0.topCandidates(1).first,t.confidence >= 0.29 else { return nil }
            return ApexText(text:GameTile.key(t.string),x:x+Int(CGFloat(w)*$0.boundingBox.minX),
                            y:y+Int(CGFloat(h)*(1-$0.boundingBox.midY)))
        }.sorted { $0.y < $1.y }
    }

    private func apexBorder(_ x: Int,_ y: Int,_ w: Int,_ h: Int) -> Bool {
        // Test all four strokes. A colored thumbnail is not itself a focus ring.
        for offset in -2...2 {
            let ref=color(x+w/2,y+offset)
            guard ref.accent else { continue }
            func stroke(_ horizontal: Bool,_ pos: Int) -> Bool {
                let length=horizontal ? w:h
                let points=stride(from:10,through:length-10,by:5)
                let total=Array(points).count
                let hits=points.filter { i in
                    (-3...3).contains { d in
                        let a=horizontal ? x+i:x+pos+d, b=horizontal ? y+pos+d:y+i
                        let z=color(a,b)
                        return z.accent && z.distance(ref)<80 &&
                            z.distance(color(a+(horizontal ? 0:7),b+(horizontal ? 7:0)))>38 &&
                            z.distance(color(a-(horizontal ? 0:7),b-(horizontal ? 7:0)))>38
                    }
                }.count
                return hits*10 >= total*7
            }
            if stroke(true,0) && stroke(true,h) && stroke(false,0) && stroke(false,w) { return true }
        }
        return false
    }

    private func apexFill(_ x: Int,_ y: Int,_ w: Int,_ h: Int) -> Bool {
        let ref=color(x+13,y+8)
        guard ref.accent else { return false }
        let xs=Array(stride(from:x+12,through:x+w-12,by:8))
        return [y+8,y+h-8].allSatisfy { py in
            xs.filter { px in ref.distance(color(px,py))<70 && ref.distance(color(px,py < y+h/2 ? y-9:y+h+9))>46 }.count * 5 >= xs.count*4
        }
    }

    private func libraryScreen() throws -> ApexScreen? {
        if apexBorder(109,71,347,46) {
            let labels=try apexText(78,46,410,128)
            guard labels.contains(where:{["全部查看","查看全部","檢視全部","全部檢視","seeall"].contains($0.text) && abs($0.y-95)<9}),
                  labels.contains(where:{$0.text=="quickresume" && abs($0.y-143)<10}) else { return .unknown }
            return .libraryShortcut
        }
        if apexFill(48,574,248,76) {
            let name=try apexText(23,35,434,120)
            let button=try apexText(18,540,316,140)
            if name.contains(where:{GameTile.isApex($0.text) && abs($0.y-91)<11 && abs($0.x-52)<13}),
               button.contains(where:{["玩游戏","玩遊戲","遊玩遊戲","playgame","play"].contains($0.text) &&
                   abs($0.y-613)<10 && (80...153).contains($0.x)}) { return .playCard }
        }
        var grid=[(Int,Int)]()
        for col in 0..<6 {
            for row in 0..<3 where apexBorder(345+148*col,198+148*row,144,145) {
                grid.append((col,row))
            }
        }
        let rail=apexFill(0,127,296,37)
        guard rail || !grid.isEmpty else { return nil }
        let header=try apexText(305,30,941,152)
        guard header.contains(where:{["游戏","遊戲","games"].contains($0.text) && abs($0.y-67)<13}),
              header.contains(where:{($0.text.hasPrefix("排序") || $0.text.hasPrefix("sort")) && abs($0.y-147)<11})
        else { return .unknown }
        if rail && grid.isEmpty { return .gamesRail }
        guard grid.count==1, let (col,row)=grid.first else { return .unknown }
        let x=352+148*col, y=270+148*row
        let text=try apexText(x,y,132,70).filter { $0.y > y+5 && $0.x < x+24 }.map(\.text).joined()
        return .installed(col,row,GameTile.isApex(text))
    }

    // This classifier does not grant a press by itself. The navigator checks
    // the active title and permits confirmation only after it sent View.
    static func apexState(_ words: [String], titleMark: Bool) -> ApexScreen {
        let list=words.map(GameTile.key).filter { !$0.isEmpty }
        func has(_ choices:[String]) -> Bool { list.contains { choices.contains($0) } }
        func contains(_ choices:[String]) -> Bool { list.contains { w in choices.contains { w.contains($0) } } }
        if contains(["欢迎来到apexlegends","歡迎來到apexlegends","welcometoapexlegends"]) &&
            contains(["登录或创建ea","登入或建立ea","signinorcreate","接受用户协议","接受使用者協議","useragreement"]) { return .welcome }
        if contains(["用户协议","使用者協議","隐私政策","cookie","useragreement","purchase","购买","購買","购买确认","兑换","payment","leavegame","离开比赛","离开对局","放弃比赛","abandon","退出比赛","leavematch","返回大厅","返回大廳","returntolobby","leaveparty","离开小队"]) { return .unknown }
        if titleMark && (has(["开始","开始游戏","開始","開始遊戲","astart","acontinue","继续","继续游戏","a继续","繼續","a繼續","重试","a重试","重試","aretry","retry","start","continue"]) ||
            contains(["数据中心","資料中心","datacenter","与ea服务器失去连接","unabletoconnect"])) { return .title }
        let back=["返回主菜单","回到主菜单","返回主選單","返回主選單畫面","回到主選單","返回标题画面","返回標題畫面","returntomainmenu","returntotitlescreen","backtomainmenu","退出登录","登出","signout","logout"]
        if contains(back) {
            let confirm=has(["是","确认","確定","确定","是的","接受","好","yes","ok","confirm","ayes","a是","a确定","a确认","a確定","a接受","aconfirm"])
            let cancel=has(["否","取消","返回","no","cancel","bno","b否","b取消","bcancel"])
            if confirm && cancel { return .confirmation }
            if has(["设置","設定","settings","游戏设置","遊戲設定","gamesettings"]) { return .pause }
        }
        let ready=has(["准备就绪","准备","準備就緒","就緒","ready","unready","取消准备","準備","y准备","yready","y准备就绪","y就緒"])
        let tabs=[["挑战","挑戰","challenges"],["传奇储物柜","傳奇儲物櫃","legendlocker"],["游玩","遊玩","玩","游戏","play"],["武器","武器库","裝備","装备","loadout","weapons","arsenal"],["英雄","传奇","傳奇","legends","傳奇角色"],["商城","商店","store","shop"],["赛季","賽季","seasonal","season"],["通行证","戰鬥通行證","battlepass"]]
        if ready && tabs.filter(has).count >= 2 { return .lobby }
        return .unknown
    }

    // On the Series S the cursor sits over the Settings label. The footer
    // stays legible. Require both strokes of the single highlighted item
    // before reading that shortcut. Nothing on this screen grants A.
    private func apexPauseOutline() -> Bool {
        func stroke(_ y: Int) -> Bool {
            (y-3...y+3).contains { line in
                (520...760).filter { x in
                    let c=color(x,line)
                    return c.r>112 && c.r-c.g>42 && c.r-c.b>47 &&
                        c.distance(color(x,line+(line<370 ? -7:7)))>67
                }.count > 155
            }
        }
        return stroke(352) && stroke(387)
    }

    private func apexDialogShape() -> Bool {
        // Two separate buttons, both on the bottom of the modal. Reject
        // short dividers, stripes, and a single wide notification.
        for y in [459,498] {
            for x in [500,648] {
                let found = (y-2...y+2).contains { line in
                    (x+5...x+128).filter { i in
                        let c=color(i,line)
                        return min(c.r,c.g,c.b)>85 && c.distance(color(i,line+(y<480 ? -4:4)))>90
                    }.count > 96
                }
                if !found {return false}
            }
        }
        return true
    }

    private func apexInGameMenu() throws -> ApexScreen? {
        let back=["返回主菜单","回到主菜单","返回主選單","回到主選單","返回标题画面","返回標題畫面","returntomainmenu","returntotitlescreen","backtomainmenu"]
        if apexDialogShape() {
            let parts=try apexText(445,255,390,258)
            let question=parts.filter { abs($0.y-295)<12 && back.contains($0.text) }
            let left=parts.filter { abs($0.y-480)<10 && (513...567).contains($0.x) }
            let right=parts.filter { abs($0.y-480)<10 && (656...715).contains($0.x) }
            guard parts.count==3,question.count==1,left.count==1,right.count==1,
                ["a是","a是的","a确定","a确认","a確定","ayes","aconfirm"].contains(left[0].text),
                ["b取消","b否","bcancel","bno"].contains(right[0].text)
            else {return .unknown}
            return .confirmation
        }
        if apexPauseOutline() {
            let footer=try apexText(827,620,445,94)
            if footer.contains(where:{ part in
                abs(part.y-672)<10 && part.x>850 && back.contains{ part.text.contains($0) }
            }) {return .pause}
        }
        return nil
    }

    private func apexLobby() throws -> Bool {
        let nav=try apexText(200,0,813,65).filter { abs($0.y-29)<12 }
        guard nav.count>=2 else {return false}
        let action=try apexText(452,573,345,121).filter { abs($0.y-646)<17 }
        return Self.apexState((nav+action).map(\.text),titleMark:false) == .lobby
    }

    private func titleLogo() -> Bool {
        // Two thin white bars flank LEGENDS on the title screen. Also require
        // the larger letter strokes above them and a separate action label.
        func white(_ x:Int,_ y:Int)->Bool{
            let c=color(x,y)
            return min(c.r,c.g,c.b)>171 && max(c.r,c.g,c.b)-min(c.r,c.g,c.b)<60
        }
        let bars=(285...327).contains { y in
            [480,747].allSatisfy { x in (x...x+43).filter{white($0,y)}.count>32 }
        }
        guard bars else {return false}
        let hits=stride(from:105,through:256,by:5).reduce(0){sum,y in sum+stride(from:470,through:805,by:5).filter{white($0,y)}.count}
        return hits > 470 && hits < 1640
    }

    func apexScreen(inGame: Bool) throws -> ApexScreen {
        if inGame {
            let logo=titleLogo()
            if logo {
                let labels=try apexText(305,337,670,148)+apexText(5,539,1080,176)
                let p=Self.apexState(labels.map(\.text),titleMark:true)
                if p != .unknown { return p }
            }
            if let menu=try apexInGameMenu() {return menu}
            if try apexLobby() {return .lobby}
            let labels=try apexText(0,0,1280,720)
            let screen=Self.apexState(labels.map(\.text),titleMark:logo)
            // A generic prompt and a game screenshot can both contain the
            // right strings. Only the spatially verified modal grants A.
            return screen == .confirmation ? .unknown : screen
        }
        switch try gameScreen() {
        case .tab(let page, let row):return .tab(page, row)
        case .guide(let g):return .guide(g)
        case .options(let o):return .options(o)
        case .uncertain:
            // The library flyout has an inset outline, like a nested Guide.
            return try libraryScreen() == .libraryShortcut ? .libraryShortcut : .unknown
        case .outside: return try libraryScreen() ?? .outside
        }
    }
}
