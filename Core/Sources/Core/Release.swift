import CryptoKit
import Foundation
import Security

/// GitHub 上的一个发布版本
public struct Release: Codable, Sendable, Equatable {
    public var version: String
    public var notes: String
    public var download: URL
    /// GitHub 给出的 SHA-256；走备用通道时没有
    public var sha256: String?

    public static let repository = "TgolMsk/AppIndex"
    public static let page = URL(string: "https://github.com/\(repository)/releases")!
    static func assetName(_ version: String) -> String { "AppIndex-\(version).zip" }

    /// 解析 releases/latest 接口的返回
    public static func parse(_ data: Data) -> Release? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = (json["tag_name"] as? String).flatMap(version(fromTag:)),
              let asset = (json["assets"] as? [[String: Any]])?.first(where: { $0["name"] as? String == assetName(version) }),
              let url = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)), trusted(url) else { return nil }
        let digest = (asset["digest"] as? String).flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
        return Release(version: version, notes: (json["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), download: url, sha256: digest)
    }

    /// 备用通道：网页版 releases/latest 会跳到 releases/tag/v1.2.3
    public static func parse(redirected url: URL) -> Release? {
        guard trusted(url), url.pathComponents.dropLast().last == "tag", let version = version(fromTag: url.lastPathComponent) else { return nil }
        return Release(version: version, notes: "", download: URL(string: "https://github.com/\(repository)/releases/download/v\(version)/\(assetName(version))")!, sha256: nil)
    }

    static func trusted(_ url: URL) -> Bool { url.scheme == "https" && url.host == "github.com" && url.path.hasPrefix("/\(repository)/") }

    static func version(fromTag tag: String) -> String? {
        let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = v.split(separator: ".", omittingEmptySubsequences: false)
        return (1...4).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && Int($0) != nil } ? v : nil
    }

    public static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    /// 查最新版本。没有发布过任何版本时返回 nil
    public static func latest() async throws -> Release? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = ["User-Agent": "AppIndex"]
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            // 最新版本里没有安装包（例如只发了源码），不能当成有更新
            case 200: return parse(data)
            case 404: return nil
            default: break
            }
            // 接口有次数限制，多人共用出口时容易用完，改走网页跳转
            var head = URLRequest(url: page.appending(path: "latest"))
            head.httpMethod = "HEAD"
            let (_, final) = try await session.data(for: head)
            if let url = final.url, let r = parse(redirected: url) { return r }
            throw AIError("GitHub 没有返回版本信息，稍后再试")
        } catch let e as URLError { throw AIError("连不上 GitHub：\(e.localizedDescription)") }
    }
}

/// 下载、核对并替换应用
public enum UpdateInstaller {
    /// 只接受本项目开发者签名的应用。自己改名发布时要换成自己的团队标识
    public static let teamID = "VVB976RN4W"
    static func requirement(_ bundleID: String) -> String {
        "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"\(teamID)\""
    }

    public static func verify(_ app: URL, bundleID: String) -> Bool {
        var code: SecStaticCode?, rule: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement(bundleID) as CFString, [], &rule) == errSecSuccess, let rule else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
    }

    /// 能不能原地替换；不能时返回原因
    public static func obstacle(for app: URL) -> String? {
        if app.path.contains("/AppTranslocation/") { return "请先把索引拖进「应用程序」文件夹再更新" }
        if !FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) { return "没有权限改动\(app.deletingLastPathComponent().path)，请手动下载新版" }
        return nil
    }

    /// 下载新版并换掉 app。换好之后由调用方重新启动
    public static func install(_ release: Release, replacing app: URL, bundleID: String, currentVersion: String) async throws {
        if let reason = obstacle(for: app) { throw AIError(reason) }
        let fm = FileManager.default
        let (file, response): (URL, URLResponse)
        do { (file, response) = try await URLSession.shared.download(from: release.download) } catch let e as URLError {
            if e.code == .cancelled { throw CancellationError() }
            throw AIError("下载没有完成：\(e.localizedDescription)")
        }
        defer { try? fm.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AIError("下载没有完成，稍后再试") }
        if let expected = release.sha256 {
            let actual = SHA256.hash(data: try Data(contentsOf: file, options: .alwaysMapped)).map { String(format: "%02x", $0) }.joined()
            guard actual == expected.lowercased() else { throw AIError("下载的文件不完整，请重试") }
        }
        // 和应用放在同一个磁盘上，替换才能一步完成
        let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: folder) }
        try await unzip(file, to: folder)
        guard let fresh = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }) else { throw AIError("安装包里没有找到应用") }
        try check(fresh, bundleID: bundleID, release: release, currentVersion: currentVersion)
        _ = try fm.replaceItemAt(app, withItemAt: fresh)
    }

    static func check(_ app: URL, bundleID: String, release: Release, currentVersion: String) throws {
        guard verify(app, bundleID: bundleID) else { throw AIError("新版的开发者签名不对，已停止更新") }
        // 签名对但版本不对，可能是有人拿旧版冒充
        let version = AppScanner.plist(app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String ?? ""
        guard version == release.version, Release.isNewer(version, than: currentVersion) else { throw AIError("安装包的版本号对不上，已停止更新") }
    }

    private static func unzip(_ file: URL, to folder: URL) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", file.path, folder.path]
        p.standardError = FileHandle.nullDevice
        let status = try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int32, any Error>) in
            p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume(throwing: error) }
        }
        guard status == 0 else { throw AIError("安装包解压失败，请重试") }
    }
}
