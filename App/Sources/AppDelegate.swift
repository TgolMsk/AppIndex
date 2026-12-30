import AppKit
import Carbon.HIToolbox
import Core

final class AppDelegate: NSObject, NSApplicationDelegate {
    let library: Library = {
        #if DEBUG
        // 测试时用单独的数据目录
        if let path = UserDefaults.standard.string(forKey: "data") { return Library(folder: URL(fileURLWithPath: path)) }
        #endif
        return Library()
    }()
    lazy var ai = AIController(library: library)
    lazy var panel = PanelController(library: library, ai: ai)
    lazy var settings = SettingsController(library: library, ai: ai)
    private let corner = CornerWatcher()
    private var statusItem: NSStatusItem?
    private var launched = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        library.start()
        panel.openSettings = { [weak self] tab in self?.showSettings(tab) }
        #if DEBUG
        if Snapshot.runIfRequested(library: library, ai: ai, settings: settings) { return }
        #endif
        panel.prepare()
        HotKey.shared.action = { [weak self] in self?.panel.toggle() }
        panel.model.shortcutTaken = !HotKey.shared.register(Preferences.shared.shortcut)
        settings.startOrganize = { [weak self] in self?.panel.show(); self?.panel.startOrganize() }
        if Preferences.shared.provider?.isCommandLine == true { Task { await ShellEnvironment.shared.load() } }
        updateStatusItem()
        Preferences.shared.onStatusItemChange = { [weak self] in self?.updateStatusItem() }
        // 换了快捷键：提示消掉，菜单上的文字跟着换
        NotificationCenter.default.addObserver(forName: .shortcutChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panel.model.shortcutTaken = false
                self.statusItem?.menu?.items.first?.title = "打开索引（\(Preferences.shared.shortcut.display)）"
            }
        }
        launched = true
        #if DEBUG
        if let target = UserDefaults.standard.string(forKey: "updatetest") { runUpdateTest(expecting: target); return }
        #endif
        Updater.shared.start()
        corner.action = { [weak self] in self?.panel.toggle() }
        F4Key.shared.action = { [weak self] in self?.panel.toggle() }
        Preferences.shared.onSummonChange = { [weak self] in self?.updateSummon() }
        updateSummon()
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "showtest") {
            Task {
                for _ in 1...5 {
                    panel.show(); try? await Task.sleep(for: .milliseconds(700))
                    print("打开耗时 \(Int(panel.lastShow)) ms")
                    panel.hide(); try? await Task.sleep(for: .milliseconds(400))
                }
                @MainActor func state() -> String {
                    let name = panel.model.library.apps.first { $0.path == panel.model.selection }?.name ?? "无"
                    return "搜索词「\(panel.model.query)」结果 \(panel.model.order.count)，选中 \(name)，可见 \(panel.isVisible)"
                }
                @MainActor func input() -> String {
                    let source = TISCopyCurrentKeyboardInputSource().takeRetainedValue()
                    guard let p = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return "?" }
                    return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
                }
                print("呼出前输入法 \(input())")
                panel.show(); try? await Task.sleep(for: .milliseconds(700))
                print("面板 \(Int(panel.frameSize.width))x\(Int(panel.frameSize.height))，面板里输入法 \(input())")
                for (name, chars, code) in [("↓", "\u{F701}", 125), ("→", "\u{F703}", 124), ("c", "c", 8), ("↓", "\u{F701}", 125), ("↓", "\u{F701}", 125), ("→", "\u{F703}", 124), ("Tab", "\t", 48), ("Esc", "\u{1B}", 53), ("w", "w", 13), ("x", "x", 7), ("←", "\u{F702}", 123), ("z", "z", 6)] as [(String, String, UInt16)] {
                    panel.press(chars, code); try? await Task.sleep(for: .milliseconds(150))
                    print("按 \(name)：\(state())")
                }
                panel.press("w", 13, command: true); try? await Task.sleep(for: .milliseconds(300))
                print("按 ⌘W：可见 \(panel.isVisible)；收起后输入法 \(input())")
                panel.show(); try? await Task.sleep(for: .milliseconds(400))
                panel.press("q", 12, command: true); try? await Task.sleep(for: .milliseconds(300))
                print("按 ⌘Q：可见 \(panel.isVisible)，进程还在")
                panel.show(); try? await Task.sleep(for: .milliseconds(400))
                panel.press("1", 18, command: true); try? await Task.sleep(for: .milliseconds(300))
                print("按 ⌘1 之后可见 \(panel.isVisible)")
                exit(0)
            }
            return
        }
        #endif
        // 开机自动启动时不弹出来，用户自己打开时才显示
        if !Self.startedAtLogin { panel.show() }
    }

    #if DEBUG
    /// 真的从 GitHub 更新自己，走和界面按钮一样的代码
    private func runUpdateTest(expecting target: String) {
        Task {
            await Updater.shared.check()
            print("当前 \(Updater.shared.version)，检查结果：\(Updater.shared.phase)")
            guard case .available(let r) = Updater.shared.phase, r.version == target else { exit(1) }
            await Updater.shared.install()
            print("安装结果：\(Updater.shared.phase)")
        }
    }
    #endif

    static var startedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if launched { panel.show() }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        settings.commitEditing()
        ChildProcesses.shared.terminateAll()
        library.saveNow()
    }

    private func updateSummon() {
        corner.start(Preferences.shared.hotCorner)
        F4Key.shared.set(Preferences.shared.usesF4)
    }

    private func updateStatusItem() {
        guard Preferences.shared.showsStatusItem else {
            statusItem.map(NSStatusBar.system.removeStatusItem)
            statusItem = nil
            return
        }
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "text.columns", accessibilityDescription: "索引") ?? NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "索引")
        let menu = NSMenu()
        menu.addItem(withTitle: "打开索引（\(Preferences.shared.shortcut.display)）", action: #selector(showPanel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "AI 整理分类…", action: #selector(organize), keyEquivalent: "").target = self
        menu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "检查更新…", action: #selector(checkUpdate), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出索引", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        item.menu = menu
        statusItem = item
    }

    /// 没有菜单栏，但复制粘贴等快捷键要靠主菜单才能用
    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(), appMenu = NSMenu()
        appMenu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "退出索引", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem(), edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        let windowItem = NSMenuItem(), window = NSMenu(title: "窗口")
        window.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.items = [appItem, editItem, windowItem]
        NSApp.mainMenu = main
    }

    @objc private func showPanel() { panel.show() }
    @objc private func openSettings() { showSettings(nil) }
    @objc private func checkUpdate() { showSettings(.general); Task { await Updater.shared.check() } }
    @objc private func organize() { panel.show(); panel.startOrganize() }
    private func showSettings(_ tab: SettingsTab?) { panel.hide(); settings.show(tab) }
}
