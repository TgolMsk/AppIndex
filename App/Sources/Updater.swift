import AppKit
import Core

/// 从 GitHub Releases 检查和安装更新
@Observable
final class Updater {
    static let shared = Updater()
    enum Phase: Equatable { case idle, checking, latest, available(Release), installing(Release), failed(String) }
    private(set) var phase: Phase = .idle

    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    var automatic: Bool { didSet { store.set(automatic, forKey: "update.automatic") } }

    @ObservationIgnored private let store = UserDefaults.standard
    @ObservationIgnored private var timer: Timer?

    private init() {
        automatic = UserDefaults.standard.object(forKey: "update.automatic") as? Bool ?? true
        // 上次查到还没装的新版，重启后接着提示
        if let data = store.data(forKey: "update.available"), let r = try? JSONDecoder().decode(Release.self, from: data),
           Release.isNewer(r.version, than: version) { phase = .available(r) }
    }

    /// 启动后和之后每小时看一次，距上次检查满一天才真的联网
    func start() {
        checkIfDue()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in MainActor.assumeIsolated { Updater.shared.checkIfDue() } }
    }

    private func checkIfDue() {
        let last = store.object(forKey: "update.lastCheck") as? Date ?? .distantPast
        guard automatic, Date.now.timeIntervalSince(last) > 86400 else { return }
        Task { await check(quiet: true) }
    }

    func check(quiet: Bool = false) async {
        switch phase { case .checking, .installing: return; default: break }
        let previous = phase
        phase = .checking
        do {
            let release = try await Release.latest()
            store.set(Date.now, forKey: "update.lastCheck")
            if let release, Release.isNewer(release.version, than: version) {
                store.set(try? JSONEncoder().encode(release), forKey: "update.available")
                phase = .available(release)
            } else {
                store.removeObject(forKey: "update.available")
                phase = quiet ? .idle : .latest
            }
        } catch {
            // 自动检查失败不打扰，下个小时再试
            phase = quiet ? (previous == .checking ? .idle : previous) : .failed(error.localizedDescription)
        }
    }

    func install() async {
        guard case .available(let release) = phase, let bundleID = Bundle.main.bundleIdentifier else { return }
        phase = .installing(release)
        do {
            try await UpdateInstaller.install(release, replacing: Bundle.main.bundleURL, bundleID: bundleID, currentVersion: version)
            relaunch()
        } catch { phase = .failed(error.localizedDescription) }
    }

    /// 等自己退出后再打开新版
    private func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.1; done; /usr/bin/open \"$2\"", "sh", "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        do { try p.run(); NSApp.terminate(nil) } catch { phase = .failed("新版已装好，请退出索引后重新打开") }
    }
}
