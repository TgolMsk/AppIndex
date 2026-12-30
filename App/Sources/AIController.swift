import AppKit
import Core

/// 一键整理的流程：发送 → 预览 → 应用
@Observable
final class AIController {
    enum Phase: Equatable {
        case idle
        case running(count: Int, since: Date)
        case failed(String)
        case preview(Organizer.Proposal)
        case done(Int)
    }
    private(set) var phase: Phase = .idle
    /// 预览里取消勾选的应用
    var rejected: Set<String> = []
    @ObservationIgnored private let library: Library
    @ObservationIgnored private var task: Task<Void, Never>?

    init(library: Library) { self.library = library }

    static func endpoint(_ p: AIProvider) -> AIEndpoint {
        let prefs = Preferences.shared
        return AIEndpoint(provider: p, baseURL: prefs.baseURL(p), model: prefs.model(p), key: p.needsKey ? key(p) : "", commandPath: prefs.commandPaths[p.rawValue] ?? "")
    }

    static func key(_ p: AIProvider) -> String {
        let account = AIEndpoint.keyAccount(p, Preferences.shared.baseURL(p))
        let value = Keychain.read(account)
        // 0.1.0 只按服务商存；挪到当前地址名下
        guard value.isEmpty else { return value }
        let old = Keychain.read(p.rawValue)
        if !old.isEmpty, Keychain.write(old, account) { Keychain.write("", p.rawValue) }
        return old
    }

    var configured: Bool { Preferences.shared.provider.map { Self.endpoint($0).missing == nil } ?? false }

    func start() {
        guard let provider = Preferences.shared.provider else { return }
        if case .running = phase { return }
        let organizer = Organizer(apps: library.apps, state: library.state, options: Preferences.shared.organize)
        guard !organizer.apps.isEmpty else { phase = .failed("没有需要整理的应用：全部都手动调整过了"); return }
        phase = .running(count: organizer.apps.count, since: .now)
        rejected = []
        let client = AIClient(Self.endpoint(provider))
        task = Task {
            do {
                let reply = try await client.complete(system: organizer.systemPrompt, user: organizer.userPrompt, schema: Organizer.schema)
                try Task.checkCancellation()
                phase = .preview(try organizer.proposal(from: reply))
            } catch is CancellationError { phase = .idle } catch {
                phase = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }
    func cancel() { task?.cancel(); phase = .idle }
    func dismiss() { phase = .idle; rejected = [] }

    func apply() {
        guard case .preview(let p) = phase else { return }
        library.apply(p, rejecting: rejected)
        phase = .done(p.changes.count { !rejected.contains($0.key) })
        rejected = []
    }
    func undo() { library.undoOrganize(); phase = .idle }
    #if DEBUG
    func setPhase(_ p: Phase) { phase = p }
    #endif
}
