import AppKit
import Core
import SwiftUI

enum SettingsTab: Hashable { case general, categories, ai }

extension Notification.Name { static let commitEdits = Notification.Name("AppIndex.commitEdits") }

@Observable final class SettingsModel { var tab: SettingsTab = .general }

final class SettingsController: NSObject, NSWindowDelegate {
    let library: Library, ai: AIController, model = SettingsModel()
    var startOrganize: () -> Void = {}
    private var window: NSWindow?
    init(library: Library, ai: AIController) { self.library = library; self.ai = ai }

    /// 分类改名在回车或输入框失焦时才保存，关窗口、切走和退出都不会让它失焦，所以直接通知它
    func commitEditing() { NotificationCenter.default.post(name: .commitEdits, object: nil) }
    func windowDidResignKey(_ notification: Notification) { commitEditing() }
    func windowWillClose(_ notification: Notification) {
        commitEditing()
        // 此刻窗口还算可见，下一轮再判断
        DispatchQueue.main.async { NSApp.yieldFocusIfIdle() }
    }
    #if DEBUG
    func close() { window?.close() }
    #endif

    var view: some View { SettingsView(model: model, library: library, ai: ai) { [weak self] in self?.window?.close(); self?.startOrganize() } }

    func show(_ tab: SettingsTab?) {
        if let tab { model.tab = tab }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "索引设置"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @Bindable var model: SettingsModel
    let library: Library
    let ai: AIController
    let organize: () -> Void
    var body: some View {
        TabView(selection: $model.tab) {
            Tab("通用", systemImage: "gearshape", value: SettingsTab.general) { GeneralSettings() }
            Tab("分类", systemImage: "list.bullet", value: SettingsTab.categories) { CategorySettings(library: library) }
            Tab("AI 整理", systemImage: "wand.and.stars", value: SettingsTab.ai) { AISettings(ai: ai, organize: organize) }
        }.frame(width: 580, height: 600)
    }
}

private struct GeneralSettings: View {
    @Bindable private var prefs = Preferences.shared
    @State private var atLogin = Preferences.shared.launchesAtLogin
    @State private var problem: String?
    var body: some View {
        Form {
            Section {
                LabeledContent("打开索引的快捷键") { ShortcutRecorder(problem: $problem) }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            SummonSection()
            Section {
                Toggle("搜索时切到英文输入", isOn: $prefs.englishInput)
                Picker("图标大小", selection: $prefs.largeIcons) { Text("标准").tag(false); Text("大").tag(true) }.pickerStyle(.segmented)
                Toggle("登录时自动启动", isOn: $atLogin).onChange(of: atLogin) { _, on in
                    guard on != prefs.launchesAtLogin else { return }
                    do { try prefs.setLaunchesAtLogin(on) } catch { problem = "没有设置成功：\(error.localizedDescription)" }
                    atLogin = prefs.launchesAtLogin
                }
                Toggle("在程序坞显示图标", isOn: $prefs.showsDockIcon)
                Toggle("在菜单栏显示图标", isOn: $prefs.showsStatusItem)
            } footer: { Text("两个图标都关掉后，用快捷键呼出索引，或在「应用程序」里再打开一次，点右上角的齿轮进入设置。").foregroundStyle(.secondary) }
            UpdateSection()
        }.formStyle(.grouped)
    }
}

private struct SummonSection: View {
    @Bindable private var prefs = Preferences.shared
    var body: some View {
        Section("其他呼出方式") {
            Picker("鼠标推到屏幕角", selection: $prefs.hotCorner) { ForEach(HotCorner.allCases) { Text($0.title).tag($0) } }
            Toggle("按 F4（启动台 / 聚焦）键", isOn: $prefs.usesF4)
                .onChange(of: prefs.usesF4) { _, on in if on, !F4Key.trusted { F4Key.askPermission() } }
            if prefs.usesF4 {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if F4Key.shared.active {
                        Text("已接管。关掉这一项，F4 恢复原来的功能。").foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Text("还需要在「系统设置 → 隐私与安全性 → 辅助功能」里允许索引。").foregroundStyle(.red)
                            Spacer()
                            Button("打开系统设置") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
                        }
                    }
                }
            }
        }
    }
}

private struct UpdateSection: View {
    @Bindable private var updater = Updater.shared
    var body: some View {
        Section("更新") {
            LabeledContent("当前版本 \(updater.version)") {
                switch updater.phase {
                case .checking: ProgressView().controlSize(.small)
                case .installing(let r): HStack { ProgressView().controlSize(.small); Text("正在下载并安装 \(r.version)") }
                case .available(let r): Button("更新到 \(r.version)") { Task { await updater.install() } }.buttonStyle(.borderedProminent)
                default: HStack { if updater.phase == .latest { Text("已是最新") }; Button("检查更新") { Task { await updater.check() } } }
                }
            }
            if case .available(let r) = updater.phase, !r.notes.isEmpty {
                ScrollView { Text(r.notes).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(maxHeight: 110)
            }
            if case .failed(let message) = updater.phase {
                HStack { Text(message).foregroundStyle(.red); Spacer(); Link("手动下载", destination: Release.page) }
            }
            Toggle("每天自动检查一次", isOn: $updater.automatic)
        }
    }
}

extension Notification.Name { static let shortcutChanged = Notification.Name("AppIndex.shortcutChanged") }

private struct ShortcutRecorder: View {
    private func recorded() { NotificationCenter.default.post(name: .shortcutChanged, object: nil) }
    @Binding var problem: String?
    @State private var recording = false
    @State private var monitor: Any?
    var body: some View {
        Button(recording ? "请按下新的快捷键…" : Preferences.shared.shortcut.display) { recording ? stop() : start() }
            .frame(minWidth: 120).onDisappear { if recording { stop() } }
            // 关窗口或切走时也要停，否则全局快捷键一直是注销状态
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in if recording { stop() } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in if recording { stop() } }
    }
    private func start() {
        recording = true; problem = nil
        HotKey.shared.unregister()
        let window = NSApp.keyWindow
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === window else { return event }
            if event.keyCode == 53 { stop(); return nil }
            guard let s = Shortcut(event: event) else { problem = "快捷键要带上 ⌘、⌥ 或 ⌃"; return nil }
            if HotKey.shared.register(s) { Preferences.shared.shortcut = s; problem = nil; recorded() } else { problem = "\(s.display) 已经被别的程序占用" }
            stop()
            return nil
        }
    }
    private func stop() {
        monitor.map(NSEvent.removeMonitor); monitor = nil; recording = false
        HotKey.shared.register(Preferences.shared.shortcut)
    }
}

private struct CategorySettings: View {
    let library: Library
    @State private var newName = ""
    @State private var confirmReset = false
    @State private var doomed: AppCategory?
    var body: some View {
        Form {
            Section("分类（拖动可以换顺序）") {
                List {
                    ForEach(library.state.categories) { c in
                        CategoryRow(library: library, category: c) {
                            if library.assignedCount(c.id) == 0 { library.deleteCategory(c.id) } else { doomed = c }
                        }
                    }
                        .onMove { library.moveCategories($0, $1) }
                }.frame(height: 280)
                HStack {
                    TextField("新分类", text: $newName, prompt: Text("新分类名称")).labelsHidden().onSubmit(add)
                    Button("添加", action: add).disabled(!canAdd)
                }
            }
            Section {
                HStack {
                    Button("撤销上次 AI 整理") { library.undoOrganize() }.disabled(library.undoRecord == nil)
                    Spacer()
                    Button("恢复默认分类…", role: .destructive) { confirmReset = true }
                }
            }
            if !library.hiddenApps.isEmpty {
                Section("已隐藏的应用") {
                    ForEach(library.hiddenApps) { app in
                        HStack { AppIcon(icon: library.icons[app.path]?.small, size: 22); Text(app.name); Spacer(); Button("显示") { library.setHidden(app, false) } }
                    }
                }
            }
        }.formStyle(.grouped)
        .confirmationDialog("删除分类「\(doomed?.name ?? "")」？", isPresented: Binding { doomed != nil } set: { if !$0 { doomed = nil } }) {
            Button("删除", role: .destructive) { if let c = doomed { library.deleteCategory(c.id) }; doomed = nil }
            Button("取消", role: .cancel) { doomed = nil }
        } message: { Text("放进这个分类的 \(doomed.map { library.assignedCount($0.id) } ?? 0) 个应用会回到默认分类，不能撤销。") }
        .confirmationDialog("恢复默认分类？", isPresented: $confirmReset) {
            Button("恢复", role: .destructive) { library.resetCategories() }
            Button("取消", role: .cancel) {}
        } message: { Text("自建的分类和手动、AI 调整过的归属都会清空，不能撤销。") }
    }
    private var trimmed: String { newName.trimmingCharacters(in: .whitespaces) }
    private var canAdd: Bool { !trimmed.isEmpty && trimmed != Builtin.other.name && !library.state.categories.contains { $0.name == trimmed } }
    private func add() { guard canAdd else { return }; library.addCategory(trimmed); newName = "" }
}

private struct CategoryRow: View {
    let library: Library, category: AppCategory, delete: () -> Void
    @State private var name = ""
    @FocusState private var focused: Bool
    var body: some View {
        HStack {
            TextField("名称", text: $name).labelsHidden().textFieldStyle(.plain).focused($focused).onSubmit(commit)
            Text("\(library.sections.first { $0.id == category.id }?.apps.count ?? 0)").foregroundStyle(.secondary).monospacedDigit()
            Button(action: delete) { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel("删除\(category.name)")
        }
        .onAppear { name = category.name }
        .onReceive(NotificationCenter.default.publisher(for: .commitEdits)) { _ in commit() }
        .onChange(of: category.name) { _, n in name = n }
        .onChange(of: focused) { _, f in if !f { commit() } }
    }
    private func commit() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard n != category.name else { return }
        if n.isEmpty || n == Builtin.other.name || library.state.categories.contains(where: { $0.name == n }) { name = category.name } else { library.renameCategory(category.id, n) }
    }
}

private struct AISettings: View {
    let ai: AIController
    let organize: () -> Void
    @Bindable private var prefs = Preferences.shared
    @State private var key = ""
    @State private var models: [String] = []
    @State private var status: (text: String, ok: Bool)?
    @State private var busy = false
    @State private var shellReady = false

    var body: some View {
        Form {
            Section("服务") {
                Picker("服务商", selection: $prefs.provider) {
                    Text("请选择").tag(AIProvider?.none)
                    ForEach(AIProvider.allCases.filter { !$0.isCommandLine }) { Text($0.title).tag(AIProvider?.some($0)) }
                    Divider()
                    ForEach(AIProvider.allCases.filter(\.isCommandLine)) { Text($0.title).tag(AIProvider?.some($0)) }
                }
                if let p = prefs.provider { fields(p) }
            }
            Section("整理方式") {
                Picker("分类", selection: $prefs.organize.redesign) {
                    Text("归入现有分类").tag(false)
                    Text("由 AI 重新设计分类").tag(true)
                }
                Toggle("手动调整过的应用保持不动", isOn: $prefs.organize.keepManual)
                TextField("补充要求", text: $prefs.organize.note, prompt: Text("例如：把远程控制软件单独放一类"), axis: .vertical).lineLimit(2...4)
            }
            if let p = prefs.provider {
                Section {
                    HStack {
                        Spacer()
                        // 读 key 是为了填完密钥后按钮马上可用
                        let running = if case .running = ai.phase { true } else { false }
                        Button(running ? "正在整理…" : "开始整理", action: organize).buttonStyle(.borderedProminent)
                            .disabled(running || AIEndpoint(provider: p, baseURL: prefs.baseURL(p), model: prefs.model(p), key: key, commandPath: prefs.commandPaths[p.rawValue] ?? "").missing != nil)
                    }
                }
            }
            Section {} footer: {
                Text("整理时只发送应用名称、标识和系统分类，不发送文件路径和使用记录。API 密钥存在系统钥匙串里。").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        .onChange(of: prefs.provider) { load() }
        // 换了接口地址就换成那个地址的密钥
        .onChange(of: prefs.baseURLs) { key = prefs.provider.map { $0.needsKey ? AIController.key($0) : "" } ?? "" }
        .task { await ShellEnvironment.shared.load(); shellReady = true }
    }

    @ViewBuilder private func fields(_ p: AIProvider) -> some View {
        if p.isCommandLine {
            let found = p.commandURL(custom: prefs.commandPaths[p.rawValue] ?? "")
            LabeledContent("命令") {
                Text(found?.path ?? (shellReady ? "没有找到，请安装，或在下面填它的路径" : "正在找…")).foregroundStyle(found == nil && shellReady ? .red : .secondary).textSelection(.enabled)
            }
            TextField("命令路径", text: binding(\.commandPaths, p, ""), prompt: Text("一般留空"))
        } else {
            TextField("接口地址", text: binding(\.baseURLs, p, p.defaultBaseURL), prompt: Text("https://…/v1"))
        }
        if p.needsKey {
            SecureField("API 密钥", text: $key, prompt: Text(p.keyRequired ? "粘贴密钥" : "没有可以不填"))
                .onChange(of: key) { old, new in
                    let clean = new.trimmingCharacters(in: .whitespacesAndNewlines)
                    let account = AIEndpoint.keyAccount(p, prefs.baseURL(p))
                    if clean != Keychain.read(account), !Keychain.write(clean, account) { status = ("密钥没有存进钥匙串", false) }
                }
        }
        HStack {
            TextField("模型", text: binding(\.models, p, p.defaultModel), prompt: Text(p.isCommandLine ? "留空用默认模型" : "模型名"))
            if !models.isEmpty {
                Menu("选择") { ForEach(models, id: \.self) { m in Button(m) { prefs.models[p.rawValue] = m } } }.fixedSize()
            } else if !p.isCommandLine {
                Button("读取列表") { run { models = try await client(p).listModels(); return "读到 \(models.count) 个模型" } }.disabled(busy)
            }
        }
        HStack {
            Button("测试连接") {
                run {
                    let start = Date.now
                    _ = try await client(p).complete(system: "只输出 JSON。", user: #"原样返回这段 JSON：{"categories":[]}"#, schema: Organizer.schema)
                    return "可以用，回应用了 \(Date.now.timeIntervalSince(start).formatted(.number.precision(.fractionLength(1)))) 秒"
                }
            }.disabled(busy)
            if busy { ProgressView().controlSize(.small) }
            if let status { Text(status.text).foregroundStyle(status.ok ? Color.secondary : .red).lineLimit(3).textSelection(.enabled) }
        }
    }

    private func client(_ p: AIProvider) -> AIClient { AIClient(AIController.endpoint(p)) }
    private func load() { models = []; status = nil; key = prefs.provider.map { $0.needsKey ? AIController.key($0) : "" } ?? "" }
    private func run(_ work: @escaping () async throws -> String) {
        busy = true; status = nil
        let provider = prefs.provider
        Task {
            let result: (String, Bool)
            do { result = (try await work(), true) } catch { result = (error.localizedDescription, false) }
            busy = false
            if provider == prefs.provider { status = result }
        }
    }
    private func binding(_ path: ReferenceWritableKeyPath<Preferences, [String: String]>, _ p: AIProvider, _ fallback: String) -> Binding<String> {
        Binding { prefs[keyPath: path][p.rawValue] ?? fallback } set: { prefs[keyPath: path][p.rawValue] = $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}

