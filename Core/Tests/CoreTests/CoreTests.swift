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
        s.move(vscode.key, to: "ai")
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
        var s = LibraryState(); s.move("x.bar", to: "life")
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
        var s = LibraryState(); s.move("x.bar", to: "life")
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
