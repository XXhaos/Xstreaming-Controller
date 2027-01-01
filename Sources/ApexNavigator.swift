import Foundation

enum ApexResult: Error, Equatable {
    case started, already, notFound, otherGame, mapping, menu, unconfirmed, canceled, noStream
    var messages: (String,String) {
        switch self {
        case .started:return ("已打开 Apex Legends。","Opened Apex Legends.")
        case .already:return ("Apex Legends 已在前台。","Apex Legends is already open.")
        case .notFound:return ("未找到可确认的 Apex Legends，请检查是否已安装。","Apex Legends was not found. Check your installed games.")
        case .otherGame:return ("另一个游戏正在运行。请先存档并退出该游戏。","Another game is running. Save and quit it first.")
        case .mapping:return ("请检查 Guide、Menu、A、B 和十字键的映射。","Check the Guide, Menu, A, B and D-pad mappings.")
        case .menu:return ("未确认 Apex 或「玩游戏」，已停止。","Could not verify Apex or Play game. Stopped.")
        case .unconfirmed:return ("已请求启动 Apex，尚未确认游戏状态。请查看主机。","Launch requested. Check the console for the result.")
        case .canceled:return ("已停止打开 Apex。","Stopped opening Apex.")
        case .noStream:return ("需要已连接的 Xbox 主机串流。","An active Xbox console stream is required.")
        }
    }
}

/// Reuses one console session. This type has neither a launcher for the
/// streaming client nor a way to approve EA, change profile or enter a match.
@MainActor final class ApexNavigator {
    let link: GameQuitSession
    let id: Int, generation: Int
    let permitted: () -> Bool
    let clock: () -> Double
    let pause: (Int) async -> Void
    let recognize: (Data,Bool) async -> ApexScreen?
    private var deadline: Double = 0
    private var submitted = false
    private(set) var needsView = false
    private var presses = 0
    nonisolated static func read(_ data: Data, _ game: Bool) async -> ApexScreen? {
        await Task.detached(priority: .userInitiated) {
            autoreleasepool { try? GuideImage(data)?.apexScreen(inGame: game) }
        }.value
    }
    init(_ link: GameQuitSession, id: Int, generation: Int, permitted: @escaping () -> Bool,
         clock: @escaping () -> Double = {ProcessInfo.processInfo.systemUptime},
         pause: @escaping (Int) async -> Void = {try? await Task.sleep(nanoseconds:UInt64($0)*1_000_000)},
         recognize: @escaping (Data,Bool) async -> ApexScreen? = ApexNavigator.read) {
        self.link=link; self.id=id; self.generation=generation; self.permitted=permitted
        self.clock=clock; self.pause=pause; self.recognize=recognize
    }

    private func check() throws {
        guard !Task.isCancelled, permitted(), link.info.canNavigate,
              generation == link.sessionGeneration else {throw ApexResult.canceled}
        guard clock() < deadline, presses<78 else {throw ApexResult.menu}
        guard link.info.activeGame != .other else {throw ApexResult.otherGame}
    }
    private func valid() async throws {
        try check()
        guard await link.accountValid(id,generation) else {throw ApexResult.canceled}
        try check()
    }
    private func same(_ a:ApexScreen, _ b:ApexScreen) -> Bool {
        switch (a,b) {
        case (.tab(let p,let x),.tab(let q,let y)):return p == q && abs(x-y)<6
        case (.guide(let x),.guide(let y)):
            let a=x.tiles.filter{GameTile.isApex($0.title)}, b=y.tiles.filter{GameTile.isApex($0.title)}
            return a.count == b.count && a.count <= 1 && x.agrees(with:y,target:a.first,otherTarget:b.first)
        case (.options(let x),.options(let y)):
            return x.title == y.title && abs(x.row-y.row)<6 && x.application==y.application &&
                x.inactive==y.inactive && abs((x.quit ?? 0)-(y.quit ?? 0))<6
        default:return a==b
        }
    }
    private func observe(_ seconds:Double=8, game:Bool=false, accept:(ApexScreen)->Bool) async throws -> ApexScreen {
        let until=min(clock()+seconds,deadline)
        var previous:ApexScreen?, count=0
        while clock()<until {
            try check()
            guard let data=await link.accountFrame(id,generation) else {
                try await valid();await pause(85);continue
            }
            guard let page=await recognize(data,game) else {throw ApexResult.menu}
            try await valid()
            if page != .unknown && accept(page) {
                count=previous.map {same($0,page)} == true ? count+1:1
                previous=page
                if count >= (page == .outside ? 3:2) {return page}
            } else {previous=nil;count=0}
            await pause(game ? 120:75)
        }
        throw ApexResult.menu
    }
    private func press(_ step:ApexStep,_ row:Int,from page:ApexScreen,game:Bool=false) async throws {
        for _ in 0..<4 {
            try await valid()
            if game && link.info.activeGame != .apex {throw ApexResult.menu}
            let launch = step == .openRecent || step == .openInstalled || step == .play
            switch await link.apexStep(step,id,generation,row:row) {
            case .refresh:
                _=try await observe(game:game) { self.same(page,$0) }
            case .stopped:
                throw launch ? ApexResult.unconfirmed : ApexResult.canceled
            case .sent:
                if launch { submitted=true }
                presses+=1
                await pause([.guide,.inspect,.openRecent,.openInstalled,.resume,.reopenGuide,.seeAll,.play,
                             .closeInitialOptions,.closeInitialTab].contains(step) ? 460:255)
                return
            }
        }
        throw ApexResult.menu
    }
    private func move(_ g:GameGuide, to target:Int) async throws -> GameGuide {
        var current=g
        for _ in 0..<8 {
            if abs(current.row-target)<12 {return current}
            let old=current, sign=target>current.row ? 1 : -1
            try await press(sign==1 ? .down:.up,old.row,from:.guide(old))
            let next=try await observe { page in
                guard case .guide(let h)=page else{return false}
                return (50...111).contains((h.row-old.row)*sign)
            }
            guard case .guide(let nextGuide)=next else{throw ApexResult.menu}
            current=nextGuide
        }
        throw ApexResult.menu
    }

    private func openRecent(_ guide:GameGuide, _ tile:GameTile) async throws {
        let selected=try await move(guide,to:tile.row)
        guard let current=selected.selected, current.title==tile.title else {throw ApexResult.menu}
        try await press(.inspect,selected.row,from:.guide(selected))
        let info=try await observe { p in
            guard case .options(let menu)=p else{return false}
            return menu.title==tile.title && !menu.application && (menu.inactive || menu.quit != nil)
        }
        guard case .options(let menu)=info else {throw ApexResult.menu}
        try await press(.back,menu.row,from:info)
        let ready=try await observe { p in
            guard case .guide(let h)=p else {return false}
            return h.selected?.title==tile.title && abs(h.row-selected.row)<7
        }
        try await press(.openRecent,selected.row,from:ready)
    }

    private func library(_ g:GameGuide) async throws {
        let page=try await move(g,to:229)
        guard abs(page.row-229)<9 else {throw ApexResult.menu}
        try await press(.library,page.row,from:.guide(page))
        let all=try await observe { $0 == .libraryShortcut }
        try await press(.seeAll,94,from:all)
        let rail=try await observe(15) { $0 == .gamesRail }
        try await press(.enterGrid,146,from:rail)
        var tile=try await observe { p in if case .installed(0,0,_)=p{return true};return false }
        // Inspect only visibly focused titles. Never select a guessed tile.
        var direction=1
        for _ in 0..<36 {
            guard case .installed(let x,let y,let found)=tile else{throw ApexResult.menu}
            let row=270+y*148
            if found {
                try await press(.openInstalled,row,from:tile)
                return
            }
            let descend=(x==5 && direction==1) || (x==0 && direction == -1)
            let nextX=descend ? x : x+direction
            if descend {direction = -direction}
            try await press(descend ? .nextRow : direction==1 ? .right:.left,row,from:tile)
            do {
                tile=try await observe(3.5) { p in
                    guard case .installed(let col,let r,_)=p, col==nextX else {return false}
                    return descend ? r==y+1 : r==y
                }
            } catch ApexResult.menu {throw ApexResult.notFound}
        }
        throw ApexResult.notFound
    }

    private func waitForLaunch() async throws {
        let until=min(deadline,clock()+32)
        var active=0, card=0, played=false
        while clock()<until {
            try await valid()
            guard let data=await link.accountFrame(id,generation) else {await pause(90);continue}
            if link.info.activeGame == .apex {
                // The series console reports the running title immediately
                // after Play. Two samples and a closed Guide are required.
                guard let page=await recognize(data,false) else {throw ApexResult.unconfirmed}
                try await valid()
                active=(page == .outside && link.info.activeGame == .apex) ? active+1:0
                if active>=2 {return}
            } else if !played {
                guard let page=await recognize(data,false) else {throw ApexResult.unconfirmed}
                try await valid()
                card=page == .playCard ? card+1:0
                if card>=2 {
                    try await press(.play,613,from:.playCard)
                    played=true
                }
            }
            await pause(160)
        }
        throw ApexResult.unconfirmed
    }
    func launch(progress:(String)->Void) async -> ApexResult {
        guard link.info.canNavigate && link.sessionGeneration==generation else{return .noStream}
        guard link.info.activeGame != .other else{return .otherGame}
        guard GameQuit.bindings.allSatisfy({link.info.keys[$0]?.isEmpty==false}) else {return .mapping}
        deadline=clock()+105
        defer {link.endAccount(id,generation)}
        do {
            try check()
            guard await link.beginApex(id,generation) else {return .noStream}
            var page=try await observe(12){ $0 != .unknown }
            // An earlier operation may have left a context menu or a
            // non-Home Guide tab open. B is allowed once, before navigation.
            // An existing menu never grants a launch without a fresh inspect.
            switch page {
            case .tab(let tab,let row) where tab.canDismissForGames:
                try await press(.closeInitialTab,row,from:page)
                page=try await observe { $0.canOpenGuide }
            case .options(let menu) where menu.isVerifiedMenu:
                try await press(.closeInitialOptions,menu.row,from:page)
                page=try await observe {
                    guard case .guide(let g)=$0,let selected=g.selected else{return false}
                    return GameTile.matches(selected.title,menu.title)
                }
            default: break
            }
            // When the Xbox library or a details page is already open,
            // start from Guide again instead of activating the current tile.
            if page.canOpenGuide {
                if page == .outside && link.info.activeGame == .apex {
                    if let bytes=await link.accountFrame(id,generation),
                       let visible=await recognize(bytes,true), visible != .unknown {
                        try await valid()
                        if link.info.activeGame == .apex {return .already}
                    }
                }
                try await press(.guide,0,from:page)
                page=try await observe(27){if case .guide=$0{return true};return false}
            }
            guard case .guide(let guide)=page else {return .menu}
            let matches=guide.tiles.filter{GameTile.isApex($0.title)}
            guard matches.count<=1 else{return .menu}
            if let tile=matches.first {
                try await openRecent(guide,tile)
            } else {
                guard ["DPadLeft","DPadRight"].allSatisfy({link.info.keys[$0]?.isEmpty==false}) else{return .mapping}
                progress("apex_library")
                try await library(guide)
            }
            progress("apex_opening")
            try await waitForLaunch()
            return .started
        } catch { return submitted ? .unconfirmed : error as? ApexResult ?? .menu }
    }

    /// Start on a verified running Apex context menu. B only dismisses that
    /// menu. A resumes the very same, freshly re-read Guide tile. Inside the
    /// game A is available only after Menu > View and a verified sign-out.
    func signOut(from options:GameOptions) async -> Bool {
        deadline=clock()+68
        do {
            guard GameTile.isApex(options.title), options.quit != nil, !options.application, !options.inactive
            else {return false}
            try await press(.leaveOptions,options.row,from:.options(options))
            let ready=try await observe { page in
                guard case .guide(let g)=page else {return false}
                return g.selected?.title==options.title
            }
            guard case .guide(let current)=ready else{return false}
            try await press(.resume,current.row,from:ready)
            // Xbox reports the title before the studio logos and server
            // connection finish. Wait only on a newly observed launch.
            // This changes the observation budget, never the button gates.
            let timeLeft = (link.info.apexStartedAt ?? -.infinity) + 65 - clock()
            let initialWait = max(19, min(55, timeLeft))
            var screen=try await observe(initialWait,game:true) { p in
                self.link.info.activeGame == .apex && (p.signedOut || p == .lobby || p == .pause)
            }
            if (screen == .lobby || screen == .pause) && link.info.keys["View"]?.isEmpty != false {
                needsView=true
                return false
            }
            if screen == .lobby {
                try await press(.menu,0,from:screen,game:true)
                screen=try await observe(game:true) { $0 == .pause }
            }
            if screen == .pause {
                try await press(.view,0,from:screen,game:true)
                screen=try await observe(game:true) { $0 == .confirmation || $0.signedOut }
                if screen == .confirmation {
                    try await press(.confirmSignOut,360,from:screen,game:true)
                    screen=try await observe(25,game:true) { $0.signedOut }
                }
            }
            guard screen.signedOut else {return false}
            try await press(.reopenGuide,0,from:screen,game:true)
            return true
        } catch {return false}
    }
}
