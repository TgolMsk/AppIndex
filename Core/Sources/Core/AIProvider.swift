import Foundation

public enum AIProvider: String, Codable, Sendable, CaseIterable, Identifiable {
    case deepseek, bailian, openai, claude, ollama, custom, codexCLI, claudeCLI
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .deepseek: "DeepSeek"
        case .bailian: "阿里云百炼（通义千问）"
        case .openai: "OpenAI"
        case .claude: "Claude API"
        case .ollama: "Ollama（本机模型）"
        case .custom: "其他兼容 OpenAI 的服务"
        case .codexCLI: "本机 Codex（用 ChatGPT 订阅）"
        case .claudeCLI: "本机 Claude Code（用 Claude 订阅）"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .deepseek: "https://api.deepseek.com"
        case .bailian: "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .openai: "https://api.openai.com/v1"
        case .claude: "https://api.anthropic.com"
        case .ollama: "http://localhost:11434/v1"
        case .custom, .codexCLI, .claudeCLI: ""
        }
    }

    public var defaultModel: String {
        switch self {
        case .deepseek: "deepseek-flash"
        case .bailian: "qwen3.8-flash"
        case .claude: "claude-opus-5-6"
        default: ""
        }
    }

    public var isCommandLine: Bool { self == .codexCLI || self == .claudeCLI }
    public var needsKey: Bool { !isCommandLine && self != .ollama }
    public var keyRequired: Bool { needsKey && self != .custom }
    var command: String? { self == .codexCLI ? "codex" : self == .claudeCLI ? "claude" : nil }

    /// 本机命令行工具的位置：先用手填的路径，再找常见目录和登录终端的 PATH
    public func commandURL(custom: String = "") -> URL? {
        guard let command else { return nil }
        let custom = (custom.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if !custom.isEmpty { return FileManager.default.isExecutableFile(atPath: custom) ? URL(fileURLWithPath: custom) : nil }
        return (Self.commonFolders() + ShellEnvironment.shared.path)
            .map { URL(fileURLWithPath: $0).appending(path: command) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func commonFolders(home: String = NSHomeDirectory()) -> [String] {
        let nvm = (try? FileManager.default.contentsOfDirectory(atPath: "\(home)/.nvm/versions/node")) ?? []
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin",
                "\(home)/.claude/local", "\(home)/.volta/bin", "\(home)/Library/pnpm", "\(home)/.local/share/mise/shims", "\(home)/.asdf/shims"]
            + nvm.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(home)/.nvm/versions/node/\($0)/bin" }
    }
}

public struct AIEndpoint: Sendable, Equatable {
    public var provider: AIProvider
    public var baseURL: String
    public var model: String
    public var key: String
    public var commandPath: String
    public init(provider: AIProvider, baseURL: String, model: String, key: String, commandPath: String = "") {
        self.provider = provider; self.baseURL = baseURL; self.model = model; self.key = key; self.commandPath = commandPath
    }

    /// 钥匙串里的账户名。密钥和主机绑在一起，换了接口地址不会把旧密钥发过去
    public static func keyAccount(_ provider: AIProvider, _ baseURL: String) -> String {
        let url = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let scheme = url?.scheme?.lowercased(), let host = url?.host?.lowercased() else { return "\(provider.rawValue)@" }
        return "\(provider.rawValue)@\(scheme)://\(host)" + (url?.port.map { ":\($0)" } ?? "")
    }

    /// 还差什么没填；填好了返回 nil
    public var missing: String? {
        if provider.isCommandLine { return provider.commandURL(custom: commandPath) == nil ? "本机没有找到 \(provider.command!) 命令" : nil }
        guard let url = URL(string: baseURL), let scheme = url.scheme, url.host != nil, ["http", "https"].contains(scheme) else { return "接口地址没有填对" }
        // 密钥不走明文；本机地址除外
        if scheme == "http", !key.isEmpty, !["localhost", "127.0.0.1", "::1"].contains(url.host!) { return "带密钥的接口地址必须用 https" }
        if provider.keyRequired, key.isEmpty { return "还没有填 API 密钥" }
        if model.isEmpty { return "还没有选模型" }
        return nil
    }
}

public struct AIError: LocalizedError, Sendable, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct AIClient: Sendable {
    public var endpoint: AIEndpoint
    public init(_ endpoint: AIEndpoint) { self.endpoint = endpoint }

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 240
        c.timeoutIntervalForResource = 300
        return URLSession(configuration: c, delegate: SameOriginRedirects(), delegateQueue: nil)
    }()

    private var base: String {
        var s = endpoint.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    // MARK: 请求

    /// 发一次请求，返回模型写的文字（应当是 JSON）
    public func complete(system: String, user: String, schema: [String: any Sendable]) async throws -> String {
        if endpoint.provider.isCommandLine { await ShellEnvironment.shared.load() }
        if let missing = endpoint.missing { throw AIError(missing) }
        switch endpoint.provider {
        case .codexCLI, .claudeCLI: return try await runCommand(system: system, user: user, schema: schema)
        case .claude: return try await completeClaude(system: system, user: user, schema: schema)
        default: return try await completeOpenAI(system: system, user: user)
        }
    }

    func openAIBody(system: String, user: String, jsonMode: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "model": endpoint.model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
        ]
        if jsonMode { body["response_format"] = ["type": "json_object"] }
        // 分类用不着长思考，关掉能快很多
        switch endpoint.provider {
        case .deepseek: body["thinking"] = ["type": "disabled"]; body["max_tokens"] = 16000
        case .bailian: body["enable_thinking"] = false
        default: break
        }
        return body
    }

    private func completeOpenAI(system: String, user: String) async throws -> String {
        func send(_ jsonMode: Bool) async throws -> [String: Any] {
            try await post("\(base)/chat/completions", headers: authHeaders, body: openAIBody(system: system, user: user, jsonMode: jsonMode))
        }
        let reply: [String: Any]
        do { reply = try await send(true) } catch let e as HTTPError where e.status == 400 && [.custom, .ollama, .openai].contains(endpoint.provider) {
            // 有的服务或模型不支持 JSON 模式，去掉再试一次
            reply = try await send(false)
        }
        guard let choice = (reply["choices"] as? [[String: Any]])?.first,
              let text = (choice["message"] as? [String: Any])?["content"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AIError("模型没有返回内容，请重试或换一个模型") }
        if choice["finish_reason"] as? String == "length" { throw AIError("模型的回答被截断了，请换一个输出更长的模型") }
        return text
    }

    func claudeRequest(system: String, user: String, schema: [String: any Sendable]) -> (headers: [String: String], body: [String: Any]) {
        let model = endpoint.model
        var headers = authHeaders
        var output: [String: Any] = ["format": ["type": "json_schema", "schema": schema]]
        // 旧款 Haiku / Sonnet 4.5 不认 effort 参数
        if !["claude-haiku-4", "claude-sonnet-4-5"].contains(where: model.hasPrefix) { output["effort"] = "low" }
        var body: [String: Any] = [
            "model": model, "max_tokens": 16000, "system": system,
            "messages": [["role": "user", "content": user]], "output_config": output,
        ]
        if ["claude-opus-5", "claude-sonnet-5-5", "claude-sonnet-5-6", "claude-fable-5-1", "claude-fable-5-2"].contains(where: model.hasPrefix) {
            headers["anthropic-beta"] = "server-side-fallback-2026-07-01"
            body["fallbacks"] = "default"
        }
        return (headers, body)
    }

    private func completeClaude(system: String, user: String, schema: [String: any Sendable]) async throws -> String {
        let r = claudeRequest(system: system, user: user, schema: schema)
        let reply = try await post("\(base)/v1/messages", headers: r.headers, body: r.body)
        switch reply["stop_reason"] as? String {
        case "refusal": throw AIError("模型拒绝了这次请求，请换一个模型")
        case "max_tokens": throw AIError("模型的回答被截断了，请重试")
        case "schema_enforcement_failed": throw AIError("模型返回的格式不对，请重试")
        default: break
        }
        let text = ((reply["content"] as? [[String: Any]]) ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw AIError("模型没有返回内容，请重试") }
        return text
    }

    /// 读取服务商提供的模型列表
    public func listModels() async throws -> [String] {
        var probe = endpoint
        probe.model = "-"
        if let missing = probe.missing { throw AIError(missing) }
        if endpoint.provider.isCommandLine { return [] }
        let path = endpoint.provider == .claude ? "/v1/models?limit=1000" : "/models"
        let reply = try await send(request(base + path, method: "GET", headers: authHeaders, body: nil))
        let ids = ((reply["data"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
        guard !ids.isEmpty else { throw AIError("没有读到模型列表，可以直接手填模型名") }
        return endpoint.provider == .claude ? ids : ids.sorted()
    }

    // MARK: HTTP

    struct HTTPError: LocalizedError { var status: Int; var detail: String
        var errorDescription: String? {
            let hint = switch status {
            case 401, 403: "密钥不对，或没有权限"
            case 402: "账户余额不足"
            case 404: "接口地址或模型名不对"
            case 429: "请求太频繁，或额度用完了"
            case 500...: "服务商那边出错了，稍后再试"
            default: "请求没有成功"
            }
            return detail.isEmpty ? "\(hint)（\(status)）" : "\(hint)（\(status)）：\(detail)"
        }
    }

    private var authHeaders: [String: String] {
        if endpoint.provider == .claude { return ["x-api-key": endpoint.key, "anthropic-version": "2026-10-21"] }
        return endpoint.key.isEmpty ? [:] : ["Authorization": "Bearer \(endpoint.key)"]
    }

    private func request(_ address: String, method: String, headers: [String: String], body: [String: Any]?) throws -> URLRequest {
        guard let url = URL(string: address) else { throw AIError("接口地址没有填对") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return r
    }

    private func post(_ address: String, headers: [String: String], body: [String: Any]) async throws -> [String: Any] {
        try await send(request(address, method: "POST", headers: headers, body: body))
    }

    private func send(_ request: URLRequest) async throws -> [String: Any] {
        let data: Data, response: URLResponse
        do { (data, response) = try await Self.session.data(for: request) } catch let e as URLError {
            switch e.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw AIError("等了太久没有回应，请重试或换一个更快的模型")
            case .cannotConnectToHost where endpoint.provider == .ollama: throw AIError("连不上 Ollama，请先把它打开")
            default: throw AIError("连不上服务：\(e.localizedDescription)")
            }
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (300..<400).contains(status) {
            let target = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location") ?? "别的地址"
            throw AIError("接口地址跳转到了 \(target.prefix(120))。为了不把密钥发给别处，没有跟过去；确认无误后把接口地址改成它")
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let error = json?["error"]
            let detail = (error as? [String: Any])?["message"] as? String ?? error as? String ?? json?["message"] as? String ?? ""
            throw HTTPError(status: status, detail: String(detail.prefix(200)))
        }
        guard let json else { throw AIError("服务返回的不是 JSON，请检查接口地址") }
        return json
    }

    // MARK: 本机命令行

    func commandArguments(system: String, schemaFile: String, schemaText: String, outputFile: String) -> [String] {
        let model = endpoint.model.isEmpty ? [] : ["--model", endpoint.model]
        if endpoint.provider == .codexCLI {
            return ["exec", "--ephemeral", "--ignore-user-config", "--ignore-rules", "--skip-git-repo-check",
                    "--sandbox", "read-only", "--color", "never", "--output-schema", schemaFile, "--output-last-message", outputFile] + model + ["-"]
        }
        return ["-p", "--tools", "", "--strict-mcp-config", "--no-session-persistence", "--setting-sources", "",
                "--disable-slash-commands", "--system-prompt", system, "--json-schema", schemaText, "--output-format", "json"] + model
    }

    private func runCommand(system: String, user: String, schema: [String: any Sendable]) async throws -> String {
        let command = endpoint.provider.commandURL(custom: endpoint.commandPath)!
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "AppIndex-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        ChildProcesses.shared.add(folder: dir)
        defer { try? fm.removeItem(at: dir); ChildProcesses.shared.remove(folder: dir) }
        let schemaData = try JSONSerialization.data(withJSONObject: schema)
        let schemaFile = dir.appending(path: "schema.json"), outputFile = dir.appending(path: "reply.txt")
        try schemaData.write(to: schemaFile)
        let isCodex = endpoint.provider == .codexCLI
        try Data((isCodex ? system + "\n\n" + user : user).utf8).write(to: dir.appending(path: "input.txt"))

        let process = Process()
        process.executableURL = command
        process.currentDirectoryURL = dir
        process.arguments = commandArguments(system: system, schemaFile: schemaFile.path, schemaText: String(decoding: schemaData, as: UTF8.self), outputFile: outputFile.path)
        process.environment = ShellEnvironment.shared.childEnvironment(commandFolder: command.deletingLastPathComponent().path, claude: !isCodex)
        // 输出写进文件，避免管道写满后卡住
        let stdout = dir.appending(path: "stdout.txt"), stderr = dir.appending(path: "stderr.txt")
        fm.createFile(atPath: stdout.path, contents: nil); fm.createFile(atPath: stderr.path, contents: nil)
        process.standardInput = try FileHandle(forReadingFrom: dir.appending(path: "input.txt"))
        process.standardOutput = try FileHandle(forWritingTo: stdout)
        process.standardError = try FileHandle(forWritingTo: stderr)

        let box = ProcessBox(process)
        ChildProcesses.shared.add(box)
        defer { ChildProcesses.shared.remove(box) }
        let status = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int32, any Error>) in
                process.terminationHandler = { c.resume(returning: $0.terminationStatus) }
                do { try process.run() } catch { process.terminationHandler = nil; c.resume(throwing: AIError("启动 \(command.lastPathComponent) 失败：\(error.localizedDescription)")) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 300) { box.stop() }
            }
        } onCancel: { box.stop() }
        try Task.checkCancellation()

        let out = (try? String(contentsOf: stdout, encoding: .utf8)) ?? ""
        if isCodex {
            guard status == 0, let text = try? String(contentsOf: outputFile, encoding: .utf8), !text.isEmpty else {
                let tail = ((try? String(contentsOf: stderr, encoding: .utf8)) ?? "").split(separator: "\n").last.map(String.init) ?? ""
                throw AIError("Codex 没有完成：\(tail.prefix(200))")
            }
            return text
        }
        return try Self.parseClaudeCLI(out)
    }

    static func parseClaudeCLI(_ out: String) throws -> String {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any] else { throw AIError("Claude Code 没有返回结果") }
        let result = json["result"] as? String ?? ""
        if json["is_error"] as? Bool == true {
            if result.contains("/login") { throw AIError("Claude Code 还没登录：在终端运行 claude，输入 /login") }
            throw AIError("Claude Code 出错：\(result.prefix(200))")
        }
        if let structured = json["structured_output"], !(structured is NSNull),
           let data = try? JSONSerialization.data(withJSONObject: structured) { return String(decoding: data, as: UTF8.self) }
        return result
    }
}

/// 取消时从别的线程结束子进程
final class ProcessBox: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }
    func stop() { if process.isRunning { process.terminate() } }
}

/// 正在运行的子进程和它们的临时目录；应用退出时一起清掉
public final class ChildProcesses: @unchecked Sendable {
    public static let shared = ChildProcesses()
    private let lock = NSLock()
    private var boxes: [ObjectIdentifier: ProcessBox] = [:]
    private var folders: Set<URL> = []

    func add(_ b: ProcessBox) { lock.withLock { boxes[ObjectIdentifier(b)] = b } }
    func remove(_ b: ProcessBox) { lock.withLock { boxes[ObjectIdentifier(b)] = nil } }
    func add(folder: URL) { lock.withLock { _ = folders.insert(folder) } }
    func remove(folder: URL) { lock.withLock { _ = folders.remove(folder) } }

    public func terminateAll() {
        let (running, temporary) = lock.withLock { (Array(boxes.values), folders) }
        running.forEach { $0.stop() }
        temporary.forEach { try? FileManager.default.removeItem(at: $0) }
    }
}

/// 不跟随换主机的跳转：x-api-key 和请求体不能被带到别处
private final class SameOriginRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        let a = task.originalRequest?.url, b = request.url
        let same = a?.scheme == b?.scheme && a?.host == b?.host && a?.port == b?.port
        completionHandler(same ? request : nil)
    }
}
