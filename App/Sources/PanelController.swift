import AppKit
import Core
import OSLog
import SwiftUI

/// 面板的界面状态：搜索词、选中项、排版
@Observable
final class PanelModel {
    let library: Library
    let ai: AIController
    var query = "" { didSet { if query != oldValue { navigating = false; updateResults() } } }
    private(set) var results: [String: Set<Int>] = [:]
    private(set) var order: [String] = []
    private(set) var hiddenMatch: AppRecord?
    var selection: String?
    /// 是否正在看整理结果
    var reviewing = false
    /// 按住 ⌘ 时在常用图标上显示数字
    var commandHeld = false
    /// 面板收起过几次，行和图标据此丢掉上一次的悬停状态
    private(set) var hideCount = 0
    /// 刚隐藏的应用，可以撤销
    private(set) var justHidden: AppRecord?
    /// 快捷键被别的程序占用了
    var shortcutTaken = false
    var size = CGSize(width: 1400, height: 860)
    /// 搜索时按过上下键之后，左右键换栏；之前左右键移动输入光标
    @ObservationIgnored private var navigating = false
    /// 只有真正的面板才记排版位置，离屏截图不记
    @ObservationIgnored var remembersLayout = false
    @ObservationIgnored var hide: () -> Void = {}
    @ObservationIgnored var dismiss: () -> Void = {}
    @ObservationIgnored var openSettings: (SettingsTab?) -> Void = { _ in }

    static let baseSize = CGSize(width: 1400, height: 860)
    static let padding = EdgeInsets(top: 18, leading: 32, bottom: 24, trailing: 32)
    static let headerHeight: CGFloat = 78
    static let headerGap: CGFloat = 16

    init(library: Library, ai: AIController) {
        self.library = library; self.ai = ai
        library.didRebuild = { [weak self] in self?.refreshResults() }
    }

    var searching: Bool { !query.isEmpty }
    static func gridSize(_ size: CGSize) -> CGSize {
        CGSize(width: size.width - padding.leading - padding.trailing, height: size.height - padding.top - padding.bottom - headerHeight - headerGap)
    }
    var gridSize: CGSize { Self.gridSize(size) }

    private var layoutKey: String { "layout.\(Int(size.width))x\(Int(size.height))\(Preferences.shared.largeIcons ? ".large" : "")" }

    func layout(for size: CGSize, previous: IndexLayout.Plan?) -> IndexLayout {
        let grid = Self.gridSize(size)
        return IndexLayout.make(sections: library.sections.map { ($0.id, $0.apps.count) }, width: grid.width, height: grid.height,
                                large: Preferences.shared.largeIcons, previous: previous)
    }
    var layout: IndexLayout {
        let saved = remembersLayout ? UserDefaults.standard.data(forKey: layoutKey).flatMap { try? JSONDecoder().decode(IndexLayout.Plan.self, from: $0) } : nil
        return layout(for: size, previous: saved)
    }
    /// 显示面板时记下现在的分栏，下次照着摆
    func rememberLayout() {
        guard remembersLayout, !library.sections.isEmpty, library.firstRunProgress == nil else { return }
        let data = try? JSONEncoder().encode(layout.plan)
        if data != UserDefaults.standard.data(forKey: layoutKey) { UserDefaults.standard.set(data, forKey: layoutKey) }
    }

    private func updateResults() {
        guard searching else { results = [:]; order = []; selection = nil; hiddenMatch = nil; return }
        let hits = library.search(query)
        results = Dictionary(hits.map { ($0.app.path, $0.matched) }, uniquingKeysWith: { a, _ in a })
        order = hits.map(\.app.path)
        selection = order.first
        hiddenMatch = hits.isEmpty ? library.searchHidden(query).first : nil
    }

    /// 清单或归属变了：结果里不能留着已经隐藏或删掉的应用
    private func refreshResults() {
        // 面板开着时归属变了也要记下，否则下一次排版又从头来
        rememberLayout()
        let previous = selection
        if searching {
            updateResults()
            if let previous, order.contains(previous) { selection = previous }
        } else if let previous, !library.visibleApps.contains(where: { $0.path == previous }) {
            selection = nil
        }
    }

    /// 每一栏从上到下的应用
    private var grid: [[String]] {
        let byID = Dictionary(uniqueKeysWithValues: library.sections.map { ($0.id, $0.apps) })
        return layout.columns.map { $0.flatMap { b in byID[b.categoryID].map { $0[b.range].map(\.path) } ?? [] } }.filter { !$0.isEmpty }
    }

    /// 方向键。返回 false 表示不处理，交给输入框移动光标
    @discardableResult func step(dx: Int, dy: Int) -> Bool {
        if searching, dx != 0, !navigating { return false }
        var grid = grid
        if searching {
            // 按屏幕上的位置走命中项，不按分数跳来跳去
            grid = grid.map { $0.filter { results[$0] != nil } }.filter { !$0.isEmpty }
            if dy != 0 { navigating = true }
        }
        guard !grid.isEmpty else { return true }
        guard let current = selection, let c = grid.firstIndex(where: { $0.contains(current) }), let r = grid[c].firstIndex(of: current) else {
            selection = grid.first?.first
            return true
        }
        if dx != 0 {
            let column = grid[(c + dx + grid.count) % grid.count]
            selection = column[min(r, column.count - 1)]
        } else if searching {
            let flat = grid.flatMap(\.self)
            let i = flat.firstIndex(of: current) ?? 0
            selection = flat[(i + dy + flat.count) % flat.count]
        } else {
            selection = grid[c][(r + dy + grid[c].count) % grid[c].count]
        }
        return true
    }

    /// Tab：搜索时按匹配程度换下一个，浏览时换栏
    func tab(_ direction: Int) {
        guard searching else { step(dx: direction, dy: 0); return }
        guard !order.isEmpty else { return }
        let i = selection.flatMap(order.firstIndex) ?? 0
        selection = order[(i + direction + order.count) % order.count]
    }

    /// 顶栏两排：常用和最近打开
    var frequentApps: [AppRecord] { Array(library.frequent.prefix(quickCount)) }
    var recentApps: [AppRecord] { Array(library.recent.prefix(quickCount)) }
    private var quickCount: Int {
        var n = size.width >= 1300 ? 8 : size.width >= 1000 ? 4 : 1
        // 提示和更新按钮要占地方，图标让位，齿轮始终留着
        let updating = if case .available = Updater.shared.phase { true } else { false }
        if hasStatus {
            n = min(n, size.width >= 1300 ? 4 : 0)
            if updating { n = min(n, 2) }
        } else if updating { n = max(0, n - 2) }
        if case .failed = ai.phase { n = 0 }
        return n
    }
    /// 顶栏有没有要占地方的提示
    var hasStatus: Bool { ai.phase != .idle || justHidden != nil || !Preferences.shared.onboarded || shortcutTaken }

    func openQuick(_ index: Int) {
        guard !searching, frequentApps.indices.contains(index) else { return }
        open(frequentApps[index])
    }

    func openSelection() {
        guard let selection, let app = library.visibleApps.first(where: { $0.path == selection }) else { return }
        open(app)
    }
    func open(_ app: AppRecord) {
        let word = query
        hide()
        if !word.isEmpty { library.remember(word, app) }
        library.open(app)
    }

    func setHidden(_ app: AppRecord) { justHidden = app; library.setHidden(app, true) }
    func unhide(_ app: AppRecord) { justHidden = nil; library.setHidden(app, false) }

    func escape() { if searching { query = "" } else { dismiss() } }
    func organize() { if ai.configured { ai.start() } else { openSettings(.ai) } }
    func reset() { query = ""; selection = nil; reviewing = false; justHidden = nil; commandHeld = false; hideCount += 1 }

    func revealInFinder(_ app: AppRecord) { hide(); NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.path)]) }

    func moveToTrash(_ app: AppRecord) {
        hide()
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.resolvingSymlinksInPath().path }
        if let reason = AppRemoval.obstacle(path: app.path, ownPath: Bundle.main.bundlePath, running: running) {
            if Self.ask("删不了「\(app.name)」", reason, confirm: "在访达中显示", cancel: "好") { revealInFinder(app) } else { NSApp.yieldFocusIfIdle() }
            return
        }
        if AppRemoval.needsFinder(path: app.path) {
            if Self.ask("「\(app.name)」要在访达里删除", "它归系统管理员所有，索引没有权限移动它。访达会让你输入密码。", confirm: "在访达中显示", cancel: "取消") { revealInFinder(app) } else { NSApp.yieldFocusIfIdle() }
            return
        }
        guard Self.ask("把「\(app.name)」移到废纸篓？", "\((app.path as NSString).abbreviatingWithTildeInPath)\n\n只移除应用本身，它的数据会保留。可以从废纸篓放回原处。", confirm: "移到废纸篓", cancel: "取消", destructive: true) else { NSApp.yieldFocusIfIdle(); return }
        Task {
            // 失败时还要再弹一个框，所以等有了结果再交还焦点
            guard let problem = await library.trash(app) else { NSApp.yieldFocusIfIdle(); return }
            if Self.ask("没有移走「\(app.name)」", "\(problem)\n\n如果是权限问题：在「系统设置 → 隐私与安全性 → App 管理」里允许索引，或者在访达里删除。",
                        confirm: "打开系统设置", cancel: "好") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")!)
            } else { NSApp.yieldFocusIfIdle() }
        }
    }

    private static func ask(_ title: String, _ detail: String, confirm: String, cancel: String, destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let button = alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: cancel)
        if destructive {
            // 删除不能靠随手一个回车
            button.hasDestructiveAction = true
            button.keyEquivalent = ""
        }
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}

extension NSApplication {
    /// 一个窗口都没开时让出前台。索引留在前台会让用户打字没反应
    func yieldFocusIfIdle() {
        guard !windows.contains(where: { $0.isVisible && ($0.styleMask.contains(.titled) || $0 is IndexPanel) }) else { return }
        hide(nil)
    }
}

final class IndexPanel: NSPanel {
    var close_: () -> Void = {}
    var quick: (Int) -> Void = { _ in }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           let key = event.charactersIgnoringModifiers?.lowercased() {
            // 面板浮在别的应用上面，顺手按 ⌘W、⌘Q 只应该收起它，不能把索引退掉
            if key == "w" || key == "q" { close_(); return true }
            if let n = Int(key), (1...8).contains(n) { quick(n - 1); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

final class PanelController: NSObject, NSWindowDelegate {
    let model: PanelModel
    var openSettings: (SettingsTab?) -> Void = { _ in }
    private let panel: IndexPanel
    private(set) var lastShow = 0.0
    private let log = Logger(subsystem: "com.sheng.AppIndex", category: "panel")

    init(library: Library, ai: AIController) {
        model = PanelModel(library: library, ai: ai)
        panel = IndexPanel(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 860),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.title = "索引"
        panel.delegate = self
        model.remembersLayout = true
        panel.close_ = { [weak self] in self?.dismiss() }
        panel.quick = { [weak self] n in self?.model.openQuick(n) }
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.model.commandHeld = event.window === self?.panel && event.modifierFlags.contains(.command) }
            return event
        }
        model.hide = { [weak self] in self?.hide() }
        model.dismiss = { [weak self] in self?.dismiss() }
        model.openSettings = { [weak self] in self?.openSettings($0) }
        let host = NSHostingView(rootView: IndexView(model: model))
        host.sizingOptions = []
        panel.contentView = host
    }

    /// 启动时先排好版、画好，之后按快捷键只是显示出来
    func prepare() {
        fit(to: NSScreen.main)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
    }

    private func fit(to screen: NSScreen?) {
        guard let area = screen?.visibleFrame else { return }
        var size = CGSize(width: min(PanelModel.baseSize.width, area.width - 40), height: min(PanelModel.baseSize.height, area.height - 40))
        // 标准尺寸放不下要滚动时，屏幕有空就把面板放大
        if !model.library.sections.isEmpty, model.layout(for: size, previous: nil).scrolls {
            for bigger in [CGSize(width: size.width, height: min(940, area.height - 40)), CGSize(width: max(size.width, min(1760, area.width - 80)), height: area.height - 40)] {
                size = bigger
                if !model.layout(for: bigger, previous: nil).scrolls { break }
            }
        }
        let frame = NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        if model.size != size { model.size = size }
        if panel.frame != frame { panel.setFrame(frame, display: false) }
    }

    func toggle() { panel.isVisible && panel.isKeyWindow ? dismiss() : show() }

    /// 用户自己收起面板。有程序坞图标时索引可能是前台应用，要把焦点还给原来的应用
    func dismiss() {
        hide()
        NSApp.yieldFocusIfIdle()
    }

    var isShown: Bool { panel.isVisible }

    func show() {
        let begin = ContinuousClock.now
        // 上次收起时整个应用被隐藏过，先恢复，不然面板出不来
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        let mouse = NSEvent.mouseLocation
        fit(to: NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)
        model.library.checkEnvironment()
        CATransaction.begin()
        CATransaction.setDisableActions(true) // 不要系统附带的淡入，否则要多等 0.3 秒
        CATransaction.setCompletionBlock { [log, weak self] in
            let ms = (ContinuousClock.now - begin) / .milliseconds(1)
            self?.lastShow = ms
            log.notice("面板显示耗时 \(ms, format: .fixed(precision: 1), privacy: .public) ms")
        }
        panel.makeKeyAndOrderFront(nil)
        panel.displayIfNeeded()
        CATransaction.commit()
        model.rememberLayout()
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        model.reset()
    }

    #if DEBUG
    var isVisible: Bool { panel.isVisible }
    /// 直接把按键交给面板，不经过全局事件
    var frameSize: CGSize { panel.frame.size }
    var focusReport: String { "键盘焦点窗口\(panel.isKeyWindow ? "是" : "否")，输入焦点 \(panel.firstResponder.map { String(describing: type(of: $0)) } ?? "无")" }
    func press(_ characters: String, _ code: UInt16, command: Bool = false) {
        if command {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                     context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            _ = panel.performKeyEquivalent(with: e)
            return
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                     context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            panel.sendEvent(e)
        }
    }
    #endif

    func startOrganize() { model.organize() }
    func windowDidResignKey(_ notification: Notification) { if NSApp.modalWindow == nil { hide() } }
}
