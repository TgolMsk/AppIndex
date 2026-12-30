import AppKit
import Core
import SwiftUI

enum SettingsTab: Hashable { case general, categories, ai }

@Observable final class SettingsModel { var tab: SettingsTab = .general }

final class SettingsController {
    let library: Library, ai: AIController, model = SettingsModel()
    private var window: NSWindow?
    init(library: Library, ai: AIController) { self.library = library; self.ai = ai }

    var view: some View { SettingsView(model: model, library: library) }

    func show(_ tab: SettingsTab?) {
        if let tab { model.tab = tab }
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "索引设置"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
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
    var body: some View {
        TabView(selection: $model.tab) {
            Tab("通用", systemImage: "gearshape", value: SettingsTab.general) { GeneralSettings() }
            Tab("分类", systemImage: "list.bullet", value: SettingsTab.categories) { CategorySettings(library: library) }
            Tab("AI 整理", systemImage: "wand.and.stars", value: SettingsTab.ai) { AISettings() }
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
            Section {
                Toggle("登录时自动启动", isOn: $atLogin).onChange(of: atLogin) { _, on in
                    guard on != prefs.launchesAtLogin else { return }
                    do { try prefs.setLaunchesAtLogin(on) } catch { problem = "没有设置成功：\(error.localizedDescription)" }
                    atLogin = prefs.launchesAtLogin
                }
                Toggle("在菜单栏显示图标", isOn: $prefs.showsStatusItem)
            } footer: { Text("关掉菜单栏图标后，用快捷键或从程序坞打开索引，再点右上角的齿轮进入设置。").foregroundStyle(.secondary) }
            UpdateSection()
        }.formStyle(.grouped)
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

private struct ShortcutRecorder: View {
    @Binding var problem: String?
    @State private var recording = false
    @State private var monitor: Any?
    var body: some View {
        Button(recording ? "请按下新的快捷键…" : Preferences.shared.shortcut.display) { recording ? stop() : start() }
            .frame(minWidth: 120).onDisappear { if recording { stop() } }
    }
    private func start() {
        recording = true; problem = nil
        HotKey.shared.unregister()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            guard let s = Shortcut(event: event) else { problem = "快捷键要带上 ⌘、⌥ 或 ⌃"; return nil }
            if HotKey.shared.register(s) { Preferences.shared.shortcut = s; problem = nil } else { problem = "\(s.display) 已经被别的程序占用" }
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
    var body: some View {
        Form {
            Section("分类（拖动可以换顺序）") {
                List {
                    ForEach(library.state.categories) { c in CategoryRow(library: library, category: c) }
                        .onMove { library.moveCategories($0, $1) }
                }.frame(height: 280)
                HStack {
                    TextField("新分类", text: $newName, prompt: Text("新分类名称")).labelsHidden().onSubmit(add)
                    Button("添加", action: add).disabled(!canAdd)
                }
            }
            Section {
                HStack {
                    Button("撤销上次 AI 整理") { library.undoOrganize() }.disabled(library.beforeOrganize == nil)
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
    let library: Library, category: AppCategory
    @State private var name = ""
    @FocusState private var focused: Bool
    var body: some View {
        HStack {
            TextField("名称", text: $name).labelsHidden().textFieldStyle(.plain).focused($focused).onSubmit(commit)
            Text("\(library.sections.first { $0.id == category.id }?.apps.count ?? 0)").foregroundStyle(.secondary).monospacedDigit()
            Button { library.deleteCategory(category.id) } label: { Image(systemName: "trash") }.buttonStyle(.borderless).accessibilityLabel("删除\(category.name)")
        }
        .onAppear { name = category.name }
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
    @Bindable private var prefs = Preferences.shared
    @State private var key = ""
    @State private var models: [String] = []
    @State private var status: (text: String, ok: Bool)?
    @State private var busy = false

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
            Section {} footer: {
                Text("整理时只发送应用名称、标识和系统分类，不发送文件路径和使用记录。API 密钥存在系统钥匙串里。").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        .onChange(of: prefs.provider) { load() }
    }

    @ViewBuilder private func fields(_ p: AIProvider) -> some View {
        if p.isCommandLine {
            LabeledContent("命令") { Text(p.commandURL?.path ?? "没有找到，请先安装").foregroundStyle(p.commandURL == nil ? .red : .secondary) }
        } else {
            TextField("接口地址", text: binding(\.baseURLs, p, p.defaultBaseURL), prompt: Text("https://…/v1"))
        }
        if p.needsKey {
            SecureField("API 密钥", text: $key, prompt: Text(p.keyRequired ? "粘贴密钥" : "没有可以不填"))
                .onChange(of: key) { old, new in
                    let clean = new.trimmingCharacters(in: .whitespacesAndNewlines)
                    if clean != Keychain.read(p.rawValue), !Keychain.write(clean, p.rawValue) { status = ("密钥没有存进钥匙串", false) }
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
    private func load() { models = []; status = nil; key = prefs.provider.map { $0.needsKey ? Keychain.read($0.rawValue) : "" } ?? "" }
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

