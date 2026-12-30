import CFNetwork
import Foundation

/// 图形应用拿不到终端里的 PATH 和代理设置，向登录终端问一次
public final class ShellEnvironment: @unchecked Sendable {
    public static let shared = ShellEnvironment()
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var loading: Task<Void, Never>?

    /// 只把这些带给子进程；例如 ANTHROPIC_API_KEY 带过去会让订阅用户被按 API 计费
    static let forwarded = ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy",
                            "SSL_CERT_FILE", "NODE_EXTRA_CA_CERTS", "CODEX_HOME", "CLAUDE_CONFIG_DIR"]
    static let marker = "__APPINDEX_ENV__"

    var path: [String] { lock.withLock { values["PATH"] }?.split(separator: ":").map(String.init) ?? [] }

    public func load() async {
        let task = lock.withLock { () -> Task<Void, Never> in
            if let loading { return loading }
            let t = Task.detached { [self] in
                let read = Self.query()
                lock.withLock { values = read }
            }
            loading = t
            return t
        }
        await task.value
    }

    private static func query() -> [String: String] {
        let fm = FileManager.default
        let file = fm.temporaryDirectory.appending(path: "AppIndex-env-\(UUID().uuidString)")
        fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        defer { try? fm.removeItem(at: file) }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: fm.isExecutableFile(atPath: shell) ? shell : "/bin/zsh")
        p.arguments = ["-ilc", "printf '%s\\0' \(marker); /usr/bin/env -0"]
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard let out = try? FileHandle(forWritingTo: file) else { return [:] }
        p.standardOutput = out
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return [:] }
        // 终端配置里可能有要等输入的东西，最多等 5 秒
        if done.wait(timeout: .now() + 5) == .timedOut { kill(p.processIdentifier, SIGKILL) }
        return parse((try? Data(contentsOf: file)) ?? Data())
    }

    static func parse(_ data: Data) -> [String: String] {
        let parts = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        // 终端启动时打印的杂项都在标记前面
        guard let i = parts.firstIndex(where: { $0.hasSuffix(marker) }) else { return [:] }
        var out: [String: String] = [:]
        for part in parts[(i + 1)...] {
            guard let eq = part.firstIndex(of: "=") else { continue }
            out[String(part[..<eq])] = String(part[part.index(after: eq)...])
        }
        return out
    }

    /// Claude Code 用 --setting-sources "" 启动，不会读自己的 settings.json，连接相关的几项由这里带上
    static let claudeKeys = ["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy",
                             "NODE_EXTRA_CA_CERTS", "ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN"]

    static func claudeSettings(_ data: Data) -> [String: String] {
        let env = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["env"] as? [String: Any] ?? [:]
        let text = env.compactMapValues { $0 as? String }
        var out = text.filter { claudeKeys.contains($0.key) }
        // API 密钥只跟着中转地址走；单独带过去会让订阅用户被按 API 计费
        if text["ANTHROPIC_BASE_URL"] != nil { out["ANTHROPIC_API_KEY"] = text["ANTHROPIC_API_KEY"] }
        return out
    }

    /// 合并终端和 settings.json 里的连接设置。中转地址没有配套凭据就不带，否则订阅登录会发给那台主机
    static func claudeConnection(shell: [String: String], settings: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        if let url = shell["ANTHROPIC_BASE_URL"], let token = shell["ANTHROPIC_AUTH_TOKEN"] { out = ["ANTHROPIC_BASE_URL": url, "ANTHROPIC_AUTH_TOKEN": token] }
        out.merge(settings) { $1 }
        if out["ANTHROPIC_AUTH_TOKEN"] == nil, out["ANTHROPIC_API_KEY"] == nil { out["ANTHROPIC_BASE_URL"] = nil }
        return out
    }

    func childEnvironment(commandFolder: String, claude: Bool = false) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let shell = lock.withLock { values }
        for key in Self.forwarded { if let v = shell[key] { env[key] = v } }
        if claude {
            let folder = shell["CLAUDE_CONFIG_DIR"] ?? env["CLAUDE_CONFIG_DIR"] ?? NSHomeDirectory() + "/.claude"
            let settings = FileManager.default.contents(atPath: folder + "/settings.json").map(Self.claudeSettings) ?? [:]
            env.merge(Self.claudeConnection(shell: shell, settings: settings)) { $1 }
        }
        env["PATH"] = ([commandFolder] + path + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
        if !["HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy"].contains(where: { env[$0] != nil }) {
            let system = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] ?? [:]
            for (on, host, port, name) in [("HTTPSEnable", "HTTPSProxy", "HTTPSPort", "HTTPS_PROXY"), ("HTTPEnable", "HTTPProxy", "HTTPPort", "HTTP_PROXY")]
            where system[on] as? Int == 1 {
                if let h = system[host] as? String, let n = system[port] as? Int { env[name] = "http://\(h):\(n)" }
            }
        }
        return env
    }
}
