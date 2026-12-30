import AppKit
import Core
import OSLog
import SwiftUI

/// 面板的界面状态：搜索词、选中项、排版
@Observable
final class PanelModel {
    let library: Library
    let ai: AIController
    var query = "" { didSet { if query != oldValue { updateResults() } } }
    private(set) var results: [String: Set<Int>] = [:]
    private(set) var order: [String] = []
    var selection: String?
    var size = CGSize(width: 1400, height: 860)
    @ObservationIgnored var hide: () -> Void = {}
    @ObservationIgnored var openSettings: (SettingsTab?) -> Void = { _ in }

    static let padding = EdgeInsets(top: 26, leading: 32, bottom: 24, trailing: 32)
    static let headerHeight: CGFloat = 64
    static let headerGap: CGFloat = 22

    init(library: Library, ai: AIController) { self.library = library; self.ai = ai }

    var searching: Bool { !query.isEmpty }
    var gridSize: CGSize {
        CGSize(width: size.width - Self.padding.leading - Self.padding.trailing,
               height: size.height - Self.padding.top - Self.padding.bottom - Self.headerHeight - Self.headerGap)
    }
    var layout: IndexLayout {
        IndexLayout.make(sections: library.sections.map { ($0.id, $0.apps.count) }, width: gridSize.width, height: gridSize.height)
    }

    private func updateResults() {
        guard searching else { results = [:]; order = []; selection = nil; return }
        let hits = library.search(query)
        results = Dictionary(hits.map { ($0.app.path, $0.matched) }, uniquingKeysWith: { a, _ in a })
        order = hits.map(\.app.path)
        selection = order.first
    }

    /// 每一栏从上到下的应用
    private var grid: [[String]] {
        let byID = Dictionary(uniqueKeysWithValues: library.sections.map { ($0.id, $0.apps) })
        return layout.columns.map { $0.flatMap { b in byID[b.categoryID].map { $0[b.range].map(\.path) } ?? [] } }
    }

    func step(dx: Int, dy: Int) {
        if searching {
            guard !order.isEmpty else { return }
            let i = selection.flatMap(order.firstIndex) ?? 0
            selection = order[(i + dx + dy + order.count) % order.count]
            return
        }
        let grid = grid
        guard !grid.isEmpty else { return }
        guard let current = selection, let c = grid.firstIndex(where: { $0.contains(current) }), let r = grid[c].firstIndex(of: current) else {
            selection = grid.first?.first
            return
        }
        let column = (c + dx + grid.count) % grid.count
        selection = grid[column][dx != 0 ? min(r, grid[column].count - 1) : (r + dy + grid[column].count) % grid[column].count]
    }

    func openSelection() {
        guard let selection, let app = library.apps.first(where: { $0.path == selection }) else { return }
        open(app)
    }
    func open(_ app: AppRecord) { hide(); library.open(app) }

    func escape() { if searching { query = "" } else { hide() } }
    func organize() { if ai.configured { ai.start() } else { openSettings(.ai) } }
    func reset() { query = ""; selection = nil }
}

final class IndexPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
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
        model.hide = { [weak self] in self?.hide() }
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
        let size = CGSize(width: min(1400, area.width - 40), height: min(860, area.height - 40))
        let frame = NSRect(x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        if model.size != size { model.size = size }
        if panel.frame != frame { panel.setFrame(frame, display: false) }
    }

    func toggle() { panel.isVisible && panel.isKeyWindow ? hide() : show() }

    func show() {
        let begin = ContinuousClock.now
        let mouse = NSEvent.mouseLocation
        fit(to: NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)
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
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        model.reset()
    }

    #if DEBUG
    var isVisible: Bool { panel.isVisible }
    /// 直接把按键交给面板，不经过全局事件
    func press(_ characters: String, _ code: UInt16) {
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
