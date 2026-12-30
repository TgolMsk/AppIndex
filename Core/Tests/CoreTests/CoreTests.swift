import Testing
import Foundation
@testable import Core

func app(_ name: String, _ id: String, _ cat: String = "") -> AppRecord {
    AppRecord(path: "/Applications/\(name).app", bundleID: id, name: name, altName: name, systemCategory: cat, stamp: "1")
}

@Suite struct SearchTests {
    @Test(arguments: [("微信", "wx"), ("微信", "weixin"), ("微信", "weix"), ("微信", "微"), ("微信开发者工具", "wxkf"), ("无线诊断", "wx"),
                      ("QQ音乐", "yy"), ("QQ音乐", "qqyinyue"), ("音乐", "yinle"), ("网易云音乐", "w'y'y"), ("Visual Studio Code", "vsc"),
                      ("Visual Studio Code", "code"), ("Google Chrome", "chr"), ("嘉立创EDA(专业版)", "jlc"), ("HBuilderX", "hbx"), ("Final Cut Pro", "finalcut")])
    func hits(_ name: String, _ query: String) { #expect(SearchName(name).match(query) != nil) }

    @Test(arguments: [("Xcode", "wx"), ("News", "wx"), ("微信", "xw"), ("网易云音乐", "wx"), ("Safari", "sf"), ("微信", "")])
    func misses(_ name: String, _ query: String) { #expect(SearchName(name).match(query) == nil) }

    @Test func highlight() {
        #expect(SearchName("微信开发者工具").match("wx")?.matched == [0, 1])
        #expect(SearchName("Visual Studio Code").match("vsc")?.matched == [0, 7, 14])
    }
    @Test func prefixBeatsMiddle() {
        #expect(SearchName("音乐").match("yy")!.score > SearchName("QQ音乐").match("yy")!.score)
    }
}

@Suite struct LayoutTests {
    let mine = [23, 7, 8, 15, 7, 13, 10, 10, 4, 34].enumerated().map { (id: "\($0)", count: $1) }

    func check(_ sections: [(id: String, count: Int)], _ l: IndexLayout) {
        for s in sections {
            let covered = l.columns.flatMap { $0 }.filter { $0.categoryID == s.id }.flatMap { Array($0.range) }.sorted()
            #expect(covered == Array(0..<s.count))
        }
    }
    @Test func fitsOneScreen() {
        let l = IndexLayout.make(sections: mine, width: 1336, height: 724)
        #expect(!l.scrolls); #expect(l.columns.count <= 7); check(mine, l)
        for c in l.columns {
            let h = c.reduce(CGFloat(0)) { $0 + IndexLayout.headerHeight + CGFloat($1.range.count) * l.rowHeight } + CGFloat(c.count - 1) * IndexLayout.sectionGap
            #expect(h <= 724)
        }
    }
    @Test func smallScreenScrolls() {
        let l = IndexLayout.make(sections: mine, width: 900, height: 500)
        #expect(l.scrolls); check(mine, l)
    }
    @Test func tinyDoesNotCrash() { check(mine, IndexLayout.make(sections: mine, width: 100, height: 20)) }
}

@Suite struct CategoryTests {
    @Test func priority() {
        var s = LibraryState()
        let vscode = app("Code", "com.microsoft.VSCode", "games")
        #expect(s.categoryID(for: vscode) == "dev")
        #expect(s.categoryID(for: app("X", "a.b.c", "games")) == "game")
        #expect(s.categoryID(for: app("X", "a.b.c")) == "other")
        s.move(vscode, to: "ai")
        #expect(s.categoryID(for: vscode) == "ai")
        s.categories.removeAll { $0.id == "ai" }
        #expect(s.categoryID(for: vscode) == "dev")
    }
}

@Suite struct AtlasTests {
    @Test func roundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "atlas-\(UUID()).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let maps = (0..<3).map { IconAtlas.Bitmap(path: "/\($0)", stamp: "s\($0)", bytes: Data(repeating: UInt8($0 + 1), count: IconAtlas.tileBytes)) }
        try IconAtlas.write(maps, environment: "e", to: url)
        let a = try #require(IconAtlas.load(url))
        #expect(a.environment == "e"); #expect(a.stamp(for: "/2") == "s2")
        let icon = try #require(a.icon(for: "/2"))
        #expect(icon.large.width == 104)
        #expect((icon.small.dataProvider!.data! as Data).allSatisfy { $0 == 3 })
        #expect(a.bitmap(for: "/1")?.bytes == maps[1].bytes)
        try Data("坏文件坏文件坏文件坏文件".utf8).write(to: url)
        #expect(IconAtlas.load(url) == nil)
    }
}

@Suite struct OrganizerTests {
    let apps = [app("微信", "com.tencent.xinWeChat"), app("Foo", "x.foo"), app("Bar", "x.bar"), app("Xcode", "com.apple.dt.Xcode")]

    @Test func keepMode() throws {
        var s = LibraryState(); s.move(apps[2], to: "life")
        let o = Organizer(apps: apps, state: s, options: .init())
        #expect(o.apps.map(\.name) == ["微信", "Foo", "Xcode"])
        #expect(!o.userPrompt.contains("/Applications"))
        let p = try o.proposal(from: "好的：```json\n{\"categories\":[{\"name\":\"沟通\",\"apps\":[0,99]},{\"name\":\"游戏\",\"apps\":[\"1\",0]},{\"name\":\"瞎编\",\"apps\":[2]}]}\n```")
        #expect(p.changes.map(\.name) == ["Foo"]); #expect(p.skipped == ["Xcode"])
        #expect(p.categories == s.categories)
        let next = Organizer.apply(p, rejecting: [], to: s, apps: apps)
        #expect(next.categoryID(for: apps[1]) == "game"); #expect(next.categoryID(for: apps[2]) == "life"); #expect(next.categoryID(for: apps[3]) == "dev")
        #expect(Organizer.apply(p, rejecting: ["x.foo"], to: s, apps: apps).categoryID(for: apps[1]) == "other")
    }
    @Test func redesign() throws {
        var s = LibraryState(); s.move(apps[2], to: "life")
        let o = Organizer(apps: apps, state: s, options: .init(redesign: true))
        #expect(o.userPrompt.contains("日常生活"))
        let p = try o.proposal(from: #"{"categories":[{"name":"聊天","apps":[0]},{"name":"编程开发","apps":[2]},{"name":"空的","apps":[]}]}"#)
        #expect(p.categories.map(\.name) == ["聊天", "编程开发", "日常生活"])
        let next = Organizer.apply(p, rejecting: ["com.tencent.xinWeChat"], to: s, apps: apps)
        #expect(next.categoryID(for: apps[0]) == "chat"); #expect(next.categoryID(for: apps[2]) == "life")
        #expect(next.categories.contains { $0.id == "chat" })
    }
    @Test func hiddenAppsDoNotKeepOldCategories() throws {
        var s = LibraryState(); s.hidden.insert("com.apple.dt.Xcode")
        let o = Organizer(apps: apps, state: s, options: .init(redesign: true))
        let p = try o.proposal(from: #"{"categories":[{"name":"全部","apps":[0,1,2]}]}"#)
        #expect(Organizer.apply(p, rejecting: [], to: s, apps: apps).categories.map(\.name) == ["全部"])
    }
    @Test func rejectsGarbage() {
        let o = Organizer(apps: apps, state: LibraryState(), options: .init())
        #expect(throws: AIError.self) { try o.proposal(from: "抱歉，我不能") }
        #expect(throws: AIError.self) { try o.proposal(from: #"{"categories":[]}"#) }
    }
}

@Suite struct AIClientTests {
    func client(_ p: AIProvider, _ model: String, base: String? = nil, key: String = "k") -> AIClient {
        AIClient(AIEndpoint(provider: p, baseURL: base ?? p.defaultBaseURL, model: model, key: key))
    }
    @Test func bodies() {
        let ds = client(.deepseek, "deepseek-flash").openAIBody(system: "s", user: "u", jsonMode: true)
        #expect((ds["thinking"] as? [String: String]) == ["type": "disabled"])
        #expect(client(.openai, "m").openAIBody(system: "s", user: "u", jsonMode: false)["response_format"] == nil)
        let opus = client(.claude, "claude-opus-5-6").claudeRequest(system: "s", user: "u", schema: Organizer.schema)
        #expect(opus.body["fallbacks"] as? String == "default"); #expect(opus.headers["anthropic-version"] == "2026-10-21")
        #expect(JSONSerialization.isValidJSONObject(opus.body))
        let old = client(.claude, "claude-haiku-4-5").claudeRequest(system: "s", user: "u", schema: Organizer.schema)
        #expect(old.body["fallbacks"] == nil); #expect((old.body["output_config"] as! [String: Any])["effort"] == nil)
    }
    @Test func missing() {
        #expect(client(.deepseek, "m", key: "").endpoint.missing == "还没有填 API 密钥")
        #expect(client(.custom, "m", base: "http://example.com/v1").endpoint.missing == "带密钥的接口地址必须用 https")
        #expect(client(.custom, "m", base: "http://127.0.0.1:9/v1").endpoint.missing == nil)
        #expect(client(.ollama, "", key: "").endpoint.missing == "还没有选模型")
    }
    @Test func claudeCLI() throws {
        #expect(throws: AIError("Claude Code 还没登录：在终端运行 claude，输入 /login")) { try AIClient.parseClaudeCLI(#"{"is_error":true,"result":"Not logged in · Please run /login"}"#) }
        #expect(try AIClient.parseClaudeCLI(#"{"is_error":false,"result":"","structured_output":{"a":1}}"#) == #"{"a":1}"#)
    }
}

@Suite struct ReleaseTests {
    func json(_ tag: String, _ url: String, name: String? = nil) -> Data {
        Data(#"{"tag_name":"\#(tag)","body":" 说明 ","assets":[{"name":"\#(name ?? "AppIndex-\(tag.dropFirst()).zip")","browser_download_url":"\#(url)","digest":"sha256:ab"}]}"#.utf8)
    }
    @Test func parses() {
        let r = Release.parse(json("v0.2.0", "https://github.com/TgolMsk/AppIndex/releases/download/v0.2.0/AppIndex-0.2.0.zip"))
        #expect(r?.version == "0.2.0"); #expect(r?.sha256 == "ab"); #expect(r?.notes == "说明")
        #expect(Release.parse(json("v0.2.0", "https://evil.com/TgolMsk/AppIndex/x.zip")) == nil)
        #expect(Release.parse(json("v0.2.0", "http://github.com/TgolMsk/AppIndex/x.zip")) == nil)
        #expect(Release.parse(json("latest", "https://github.com/TgolMsk/AppIndex/x.zip")) == nil)
        #expect(Release.parse(json("v0.2.0", "https://github.com/TgolMsk/AppIndex/x.zip", name: "其他.zip")) == nil)
    }
    @Test func redirect() {
        let r = Release.parse(redirected: URL(string: "https://github.com/TgolMsk/AppIndex/releases/tag/v1.10.0")!)
        #expect(r?.download.absoluteString == "https://github.com/TgolMsk/AppIndex/releases/download/v1.10.0/AppIndex-1.10.0.zip")
        #expect(Release.parse(redirected: URL(string: "https://github.com/TgolMsk/AppIndex/releases")!) == nil)
        #expect(Release.parse(redirected: URL(string: "https://github.com/TgolMsk/AppIndex/releases/tag/v1..x")!) == nil)
    }
    @Test func order() {
        #expect(Release.isNewer("0.10.0", than: "0.9.9")); #expect(!Release.isNewer("0.1.0", than: "0.1.0")); #expect(!Release.isNewer("0.1.0", than: "0.2"))
    }
    /// 别人签名的应用不能通过
    @Test func rejectsOtherDevelopers() {
        let safari = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        #expect(!UpdateInstaller.verify(safari, bundleID: "com.apple.calculator"))
        #expect(throws: AIError("新版的开发者签名不对，已停止更新")) {
            try UpdateInstaller.check(safari, bundleID: "com.apple.calculator", release: Release(version: "99", notes: "", download: Release.page, sha256: nil), currentVersion: "1")
        }
    }
}

@Suite struct MergeTests {
    let apps = [app("微信", "com.tencent.xinWeChat"), app("Foo", "x.foo"), app("Bar", "x.bar"), app("Xcode", "com.apple.dt.Xcode")]

    func keep(_ reply: String, _ s: LibraryState) throws -> Organizer.Proposal { try Organizer(apps: apps, state: s, options: .init()).proposal(from: reply) }

    @Test func editsMadeWhileWaitingSurvive() throws {
        let start = LibraryState()
        let p = try keep(#"{"categories":[{"name":"游戏","apps":[0,1,2,3]}]}"#, start)
        var now = start
        now.categories.append(AppCategory(id: "mine", name: "我的"))
        now.categories[0].name = "写代码"
        now.categories.removeAll { $0.id == "life" }
        now.move(apps[1], to: "mine")
        let next = Organizer.apply(p, rejecting: [], to: now, apps: apps)
        #expect(next.categories.contains { $0.id == "mine" })
        #expect(next.categories.first?.name == "写代码")
        #expect(!next.categories.contains { $0.id == "life" })
        #expect(next.categoryID(for: apps[1]) == "mine")
        #expect(next.assignments["x.foo"]?.source == .manual)
        #expect(next.categoryID(for: apps[0]) == "game")
    }

    @Test func undoKeepsLaterEdits() throws {
        let before = LibraryState()
        let p = try keep(#"{"categories":[{"name":"游戏","apps":[0,1,2,3]}]}"#, before)
        let after = Organizer.apply(p, rejecting: [], to: before, apps: apps)
        var now = after
        now.categories.append(AppCategory(id: "mine", name: "我的"))
        now.move(apps[1], to: "mine")
        let back = Organizer.revert(now, before: before, after: after)
        #expect(back.categoryID(for: apps[0]) == "chat")
        #expect(back.categoryID(for: apps[1]) == "mine")
        #expect(back.categoryID(for: apps[3]) == "dev")
        #expect(back.categories.contains { $0.id == "mine" })
    }

    @Test func redesignMapsBuiltinsAndUndoRestores() throws {
        let before = LibraryState()
        let o = Organizer(apps: apps, state: before, options: .init(redesign: true))
        let p = try o.proposal(from: #"{"categories":[{"name":"聊天","apps":[0,1]},{"name":"写程序","apps":[2,3]}]}"#)
        let after = Organizer.apply(p, rejecting: [], to: before, apps: apps)
        #expect(after.categories.map(\.name) == ["聊天", "写程序"])
        let newApp = app("VS Code", "com.microsoft.VSCode")
        #expect(after.categories.first { $0.id == after.categoryID(for: newApp) }?.name == "写程序")
        let back = Organizer.revert(after, before: before, after: after)
        #expect(back.categories == before.categories); #expect(back.assignments.isEmpty); #expect(back.fallbacks == nil)
    }

    @Test func rejectingEverythingChangesNothing() throws {
        let before = LibraryState()
        let p = try Organizer(apps: apps, state: before, options: .init(redesign: true)).proposal(from: #"{"categories":[{"name":"聊天","apps":[0,1,2,3]}]}"#)
        let next = Organizer.apply(p, rejecting: Set(apps.map(\.key)), to: before, apps: apps)
        #expect(!next.categories.contains { $0.name == "聊天" })
        for a in apps { #expect(next.categoryID(for: a) == before.categoryID(for: a)) }
    }

    @Test func moveToOtherSticks() throws {
        var s = LibraryState()
        s.move(apps[3], to: Builtin.other.id)
        #expect(s.categoryID(for: apps[3]) == "other")
        let p = try keep(#"{"categories":[{"name":"未分类","apps":[0]},{"name":"游戏","apps":[1,2,3]}]}"#, LibraryState())
        #expect(Organizer.apply(p, rejecting: [], to: LibraryState(), apps: apps).categoryID(for: apps[0]) == "other")
    }
}

@Suite struct DuplicateTests {
    @Test func copiesAreTrackedSeparately() {
        let two = AppScanner.disambiguate([AppRecord(path: "/Applications/Python 3.10/IDLE.app", bundleID: "org.python.IDLE", name: "IDLE", altName: "IDLE", systemCategory: "", stamp: ""),
                                           AppRecord(path: "/Applications/Python 3.11/IDLE.app", bundleID: "org.python.IDLE", name: "IDLE", altName: "IDLE", systemCategory: "", stamp: "")])
        #expect(two.map(\.name) == ["IDLE 3.10", "IDLE 3.11"])
        var s = LibraryState()
        s.setHidden(two[0], true)
        #expect(s.isHidden(two[0])); #expect(!s.isHidden(two[1]))
        // 以前按标识记下的仍然认，取消隐藏时一并清掉
        s.hidden = ["org.python.IDLE"]
        #expect(s.isHidden(two[1]))
        s.setHidden(two[1], false)
        #expect(!s.isHidden(two[0]))
    }
}

@Suite struct RemovalTests {
    @Test func obstacles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "rm-\(UUID())").resolvingSymlinksInPath()
        let apps = root.appending(path: "Applications"), elsewhere = root.appending(path: "elsewhere")
        for d in [apps.appending(path: "A.app"), elsewhere.appending(path: "B.app")] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try FileManager.default.createSymbolicLink(at: apps.appending(path: "B.app"), withDestinationURL: elsewhere.appending(path: "B.app"))
        defer { try? FileManager.default.removeItem(at: root) }
        let a = apps.appending(path: "A.app").path, folders = [apps.path + "/"]
        #expect(AppRemoval.obstacle(path: a, ownPath: "/x.app", running: [], folders: folders) == nil)
        #expect(AppRemoval.obstacle(path: a, ownPath: a, running: [], folders: folders) != nil)
        #expect(AppRemoval.obstacle(path: a, ownPath: "/x.app", running: [a + "/Contents/Helper.app"], folders: folders) != nil)
        #expect(AppRemoval.obstacle(path: apps.appending(path: "B.app").path, ownPath: "/x.app", running: [], folders: folders) != nil)
        #expect(AppRemoval.obstacle(path: "/System/Applications/Calculator.app", ownPath: "/x.app", running: []) == "这是系统自带的应用，删不掉")
    }
}

@Suite struct EndpointTests {
    @Test func keyBindsToHost() {
        let a = AIEndpoint.keyAccount(.custom, "https://a.example/v1")
        #expect(a == AIEndpoint.keyAccount(.custom, "https://A.example/v2"))
        #expect(a != AIEndpoint.keyAccount(.custom, "https://b.example/v1"))
        #expect(a != AIEndpoint.keyAccount(.custom, "http://a.example/v1"))
    }
    @Test func shellOutput() {
        let data = Data("打印的杂项\n\(ShellEnvironment.marker)\0PATH=/a:/b\0HTTPS_PROXY=http://127.0.0.1:1\0MULTI=1=2\0".utf8)
        let env = ShellEnvironment.parse(data)
        #expect(env["PATH"] == "/a:/b"); #expect(env["MULTI"] == "1=2")
    }
    @Test func customCommandPath() {
        #expect(AIProvider.codexCLI.commandURL(custom: "/bin/ls")?.path == "/bin/ls")
        #expect(AIProvider.codexCLI.commandURL(custom: "/nope/codex") == nil)
    }
    @Test func largeRowsStillCoverEverything() {
        let sections = [(id: "a", count: 40), (id: "b", count: 7)]
        let l = IndexLayout.make(sections: sections, width: 1336, height: 724, large: true)
        #expect(l.rowHeight >= 31)
        #expect(l.columns.flatMap { $0 }.reduce(0) { $0 + $1.range.count } == 47)
    }
}

@Suite struct FollowUpTests {
    func copy(_ path: String, _ dup: Bool?) -> AppRecord {
        AppRecord(path: path, bundleID: "com.x.app", name: "X", altName: "X", systemCategory: "", stamp: "", duplicate: dup)
    }
    @Test func recordsFollowTheRemainingCopy() {
        let a = copy("/Applications/A.app", true), b = copy("/Applications/B.app", true)
        var s = LibraryState()
        s.move(a, to: "ai"); s.setPinned(a, true); s.setHidden(a, true)
        let single = copy("/Applications/A.app", nil)
        s.mergeCopies(from: [a, b], to: [single])
        #expect(s.categoryID(for: single) == "ai"); #expect(s.isPinned(single)); #expect(s.isHidden(single))
    }

    @Test func orderChangedWhileWaitingSurvives() throws {
        let apps = [app("微信", "com.tencent.xinWeChat"), app("Foo", "x.foo")]
        let start = LibraryState()
        let p = try Organizer(apps: apps, state: start, options: .init()).proposal(from: #"{"categories":[{"name":"游戏","apps":[0,1]}]}"#)
        var now = start
        now.categories.insert(now.categories.removeLast(), at: 0)
        #expect(Organizer.apply(p, rejecting: [], to: now, apps: apps).categories.map(\.id) == now.categories.map(\.id))
    }

    @Test func aiRecordsOfGoneAppsDoNotKeepCategories() throws {
        let apps = [app("Foo", "x.foo")]
        var s = LibraryState()
        s.categories.append(AppCategory(id: "old", name: "旧的"))
        s.assignments["x.gone"] = Assignment(categoryID: "old", source: .ai)
        let p = try Organizer(apps: apps, state: s, options: .init(redesign: true)).proposal(from: #"{"categories":[{"name":"新的","apps":[0]}]}"#)
        #expect(Organizer.apply(p, rejecting: [], to: s, apps: apps).categories.map(\.name) == ["新的"])
    }

    @Test func emptyCategoriesStayVisibleWhenFlowing() {
        let full = [23, 9, 17, 16, 14, 12, 11, 30].enumerated().map { (id: "\($0)", count: $1) } + [(id: "empty", count: 0)]
        for extra in 0..<60 {
            var sections = full
            sections[0].count += extra
            let l = IndexLayout.make(sections: sections, width: 1340, height: 720)
            #expect(l.columns.flatMap { $0 }.contains { $0.categoryID == "empty" }, "总数 \(sections.reduce(0) { $0 + $1.count })")
        }
    }

    @Test func claudeSettingsOnlyConnectionKeys() {
        let env = ShellEnvironment.claudeSettings(Data(#"{"env":{"HTTPS_PROXY":"p","ANTHROPIC_AUTH_TOKEN":"t","ANTHROPIC_API_KEY":"k","FOO":"1"}}"#.utf8))
        #expect(env == ["HTTPS_PROXY": "p", "ANTHROPIC_AUTH_TOKEN": "t"])
    }

    @Test func relayNeedsItsOwnCredential() {
        let url = "ANTHROPIC_BASE_URL", token = "ANTHROPIC_AUTH_TOKEN", key = "ANTHROPIC_API_KEY"
        #expect(ShellEnvironment.claudeConnection(shell: [url: "u"], settings: [:]).isEmpty)
        #expect(ShellEnvironment.claudeConnection(shell: [:], settings: [url: "u"]).isEmpty)
        #expect(ShellEnvironment.claudeConnection(shell: [url: "u", token: "t"], settings: [:]) == [url: "u", token: "t"])
        let relay = ShellEnvironment.claudeSettings(Data(#"{"env":{"ANTHROPIC_BASE_URL":"u","ANTHROPIC_API_KEY":"k"}}"#.utf8))
        #expect(ShellEnvironment.claudeConnection(shell: [:], settings: relay) == [url: "u", key: "k"])
    }
}

@Suite struct PolishTests {
    func score(_ name: String, _ query: String, usage: Int, remembered: Bool = false) -> Int {
        SearchRanking.score(match: SearchName(name).match(query)!.score, usage: usage, topUsage: 29292, opened: 0, remembered: remembered)
    }

    @Test func frequentAppsWinShortQueries() {
        #expect(score("Google Chrome", "c", usage: 29292) > score("查找", "c", usage: 0))
        #expect(score("Google Chrome", "ch", usage: 29292) > score("查找", "ch", usage: 0))
        // 完整打出名字时不能被用得更多的长名称抢走
        #expect(score("微信", "wx", usage: 5576) > score("微信开发者工具", "wx", usage: 7317))
        // 记住上次的选择
        #expect(score("查找", "c", usage: 0, remembered: true) > score("Google Chrome", "c", usage: 29292))
    }

    @Test func fullWidthInput() {
        #expect(SearchName.normalize("Ｗ'x ") == "wx")
        #expect(SearchName("微信").match("ｗｘ") != nil)
    }

    @Test func rememberIsBounded() {
        var s = LibraryState()
        for i in 0..<500 { s.remember("q\(i)", app("A", "x.a")) }
        #expect(s.choices!.count <= 401)
    }

    static let real = [23, 7, 8, 15, 7, 15, 9, 10, 3, 33].enumerated().map { (id: "\($0)", count: $1) }
    func columnsByID(_ l: IndexLayout) -> [String: [Int]] {
        var out: [String: [Int]] = [:]
        for (i, c) in l.columns.enumerated() { for b in c { out[b.categoryID, default: []].append(i) } }
        return out
    }

    @Test func addingOrRemovingOneAppKeepsPositions() {
        let base = IndexLayout.make(sections: Self.real, width: 1336, height: 724)
        for i in Self.real.indices {
            for delta in [-1, 1] {
                var changed = Self.real
                changed[i].count += delta
                let next = IndexLayout.make(sections: changed, width: 1336, height: 724, previous: base.plan)
                #expect(columnsByID(next) == columnsByID(base), "分类 \(i) 变化 \(delta)")
                #expect(next.columns.flatMap { $0 }.reduce(0) { $0 + $1.range.count } == changed.reduce(0) { $0 + $1.count })
            }
        }
    }

    @Test func rearrangesWhenItNoLongerFits() {
        let base = IndexLayout.make(sections: Self.real, width: 1336, height: 724)
        var grown = Self.real
        grown[0].count += 30
        let next = IndexLayout.make(sections: grown, width: 1336, height: 724, previous: base.plan)
        #expect(next.columns.flatMap { $0 }.reduce(0) { $0 + $1.range.count } == grown.reduce(0) { $0 + $1.count })
        for c in next.columns where !next.scrolls {
            #expect(c.reduce(CGFloat(0)) { $0 + IndexLayout.headerHeight + CGFloat($1.range.count) * next.rowHeight } + CGFloat(max(0, c.count - 1)) * IndexLayout.sectionGap <= 724)
        }
        var fewer = Self.real
        fewer.removeLast()
        #expect(columnsByID(IndexLayout.make(sections: fewer, width: 1336, height: 724, previous: base.plan))["9"] == nil)
    }
}

@Suite struct LayoutStabilityTests {
    static let full = [27, 7, 8, 15, 7, 15, 9, 10, 3, 33].enumerated().map { (id: "\($0)", count: $1) }
    func placed(_ l: IndexLayout) -> Int { l.columns.flatMap { $0 }.reduce(0) { $0 + $1.range.count } }
    func firstColumn(_ l: IndexLayout) -> [String: Int] {
        var out: [String: Int] = [:]
        for (i, c) in l.columns.enumerated() { for b in c where b.showsTitle { out[b.categoryID] = i } }
        return out
    }
    func checkHeights(_ l: IndexLayout, _ height: CGFloat) {
        guard !l.scrolls else { return }
        for c in l.columns {
            let h = c.reduce(CGFloat(0)) { $0 + IndexLayout.headerHeight + CGFloat($1.range.count) * l.rowHeight } + CGFloat(max(0, c.count - 1)) * IndexLayout.sectionGap
            #expect(h <= height)
        }
    }

    /// 某一栏超高时只挪超出的部分
    @Test func overflowMovesOnlyTheTail() {
        let base = IndexLayout.make(sections: Self.full, width: 1336, height: 724)
        for i in Self.full.indices {
            var grown = Self.full
            grown[i].count += 1
            let next = IndexLayout.make(sections: grown, width: 1336, height: 724, previous: base.plan)
            #expect(placed(next) == grown.reduce(0) { $0 + $1.count })
            checkHeights(next, 724)
            let moved = firstColumn(base).filter { firstColumn(next)[$0.key] != $0.value }
            #expect(moved.count <= 1, "分类 \(i) 加一个后挪动了 \(moved.count) 个")
        }
    }

    @Test func randomEditsNeverLoseApps() {
        var generator = SystemRandomNumberGenerator()
        var sections = Self.full
        var layout = IndexLayout.make(sections: sections, width: 1336, height: 724)
        for _ in 0..<600 {
            let i = Int.random(in: sections.indices, using: &generator)
            sections[i].count = max(0, sections[i].count + Int.random(in: -6...6, using: &generator))
            layout = IndexLayout.make(sections: sections, width: 1336, height: 724, previous: layout.plan)
            #expect(placed(layout) == sections.reduce(0) { $0 + $1.count })
            for s in sections {
                let ranges = layout.columns.flatMap { $0 }.filter { $0.categoryID == s.id }.map(\.range).sorted { $0.lowerBound < $1.lowerBound }
                #expect(ranges.flatMap { Array($0) } == Array(0..<s.count))
                #expect(!ranges.isEmpty)
            }
            checkHeights(layout, 724)
        }
    }

    @Test func oneCategoryIsNotSplitJustToLeaveSlack() {
        let l = IndexLayout.make(sections: [("big", 22), ("a", 8), ("b", 8)], width: 1336, height: 724)
        #expect(l.columns.flatMap { $0 }.filter { $0.categoryID == "big" }.count == 1)
    }
}
