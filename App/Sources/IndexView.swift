import Core
import ServiceManagement
import SwiftUI

struct IndexView: View {
    let model: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: PanelModel.headerGap) {
            if case .preview(let proposal) = model.ai.phase, model.reviewing {
                OrganizePreview(model: model, proposal: proposal)
            } else {
                HeaderView(model: model).frame(height: PanelModel.headerHeight)
                GridView(model: model)
            }
        }
        .padding(PanelModel.padding)
        .frame(width: model.size.width, height: model.size.height, alignment: .topLeading)
        .background(Theme.paper)
        .clipShape(.rect(cornerRadius: 14))
        .foregroundStyle(Theme.ink)
    }
}

// MARK: 顶栏

private struct HeaderView: View {
    let model: PanelModel
    var body: some View {
        HStack(spacing: 18) {
            SearchField(model: model).frame(minWidth: 320, maxWidth: .infinity).frame(height: 46)
            if model.searching { hints } else { idle.layoutPriority(1) }
        }
    }

    private var hints: some View {
        HStack(spacing: 24) {
            if model.order.isEmpty {
                Text("没有找到").fontWeight(.semibold)
                if let app = model.hiddenMatch {
                    Text("「\(app.name)」被隐藏了").foregroundStyle(Theme.faint)
                    InkButton("显示") { model.unhide(app) }
                }
            } else {
                Text("\(model.order.count) 个结果").fontWeight(.semibold)
                if let path = model.selection, let app = model.library.apps.first(where: { $0.path == path }) {
                    HStack(spacing: 8) {
                        Text("回车打开")
                        AppIcon(icon: model.library.icons[path]?.small, size: 22)
                        Text(app.name).fontWeight(.semibold).lineLimit(1).frame(maxWidth: 220, alignment: .leading).fixedSize()
                    }
                }
                Text("↑↓ 选择")
            }
            Text("Esc 清空")
        }.font(.system(size: 15)).fixedSize()
    }

    private var idle: some View {
        HStack(spacing: 18) {
            status
            if let p = model.library.firstRunProgress {
                StatusText("第一次打开，正在准备图标 \(p.done) / \(p.total)")
            } else {
                quick
            }
            if case .available(let r) = Updater.shared.phase {
                InkButton("更新到 \(r.version)", filled: true) { model.openSettings(.general) }.padding(.leading, 6)
            }
            if model.ai.phase == .idle { InkButton("AI 整理") { model.organize() }.padding(.leading, 6) }
            Button { model.openSettings(nil) } label: { Image(systemName: "gearshape").font(.system(size: 18)).frame(width: 32, height: 32).contentShape(.rect) }
                .buttonStyle(.plain).help("设置").accessibilityLabel("设置")
        }
    }

    /// 两排：上面常用（可用 ⌘数字打开），下面最近打开
    @ViewBuilder private var quick: some View {
        let frequent = model.frequentApps, recent = model.recentApps
        if !frequent.isEmpty || !recent.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if !frequent.isEmpty { QuickRow(model: model, title: "常用", apps: frequent, numbered: true) }
                if !recent.isEmpty { QuickRow(model: model, title: "最近", apps: recent, numbered: false) }
            }
        }
    }

    /// 同一时间只显示最要紧的一条
    @ViewBuilder private var status: some View {
        let shortcut = Preferences.shared.shortcut.display
        switch model.ai.phase {
        case .running(let count, let since): RunningStatus(count: count, since: since) { model.ai.cancel() }
        case .failed(let message):
            StatusText("整理没有完成：\(message)", color: Theme.red).help(message)
            InkButton("重试", filled: true) { model.organize() }
            InkButton("知道了") { model.ai.dismiss() }
        case .done(let n):
            StatusText("已整理，\(n) 个应用换了分类")
            InkButton("撤销") { model.ai.undo() }
            InkButton("好", filled: true) { model.ai.dismiss() }
        case .preview(let p):
            StatusText(p.changes.isEmpty ? "AI 看过了，分类不用改" : "整理好了，\(p.changes.count) 个应用可以换分类")
            if p.changes.isEmpty {
                InkButton("好") { model.ai.dismiss() }
            } else {
                InkButton("放弃") { model.ai.dismiss() }
                InkButton("查看", filled: true) { model.reviewing = true }
            }
        case .idle:
            if let app = model.justHidden {
                StatusText("已隐藏「\(app.name)」，可以在设置的分类页里找回")
                InkButton("撤销") { model.unhide(app) }
            } else if model.shortcutTaken {
                StatusText("快捷键 \(shortcut) 被别的程序占用了", color: Theme.red)
                InkButton("换一个", filled: true) { model.openSettings(.general) }
            } else if !Preferences.shared.onboarded {
                StatusText("按 \(shortcut) 随时打开索引")
                if !Preferences.shared.launchesAtLogin {
                    InkButton("开机自动启动") {
                        // 需要用户在系统设置里批准时，打开那一页
                        try? Preferences.shared.setLaunchesAtLogin(true)
                        if !Preferences.shared.launchesAtLogin { SMAppService.openSystemSettingsLoginItems() }
                        Preferences.shared.onboarded = true
                    }
                }
                InkButton("知道了", filled: true) { Preferences.shared.onboarded = true }
            }
        }
    }
}

private struct QuickRow: View {
    let model: PanelModel, title: String, apps: [AppRecord], numbered: Bool
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.faint).padding(.trailing, 4)
            ForEach(Array(apps.enumerated()), id: \.element.id) { i, app in
                QuickIcon(model: model, app: app, number: numbered ? i + 1 : nil)
            }
        }
    }
}

private struct QuickIcon: View {
    let model: PanelModel, app: AppRecord, number: Int?
    @State private var hoveredAt: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hovering = hoveredAt == model.hideCount
        let lifted = hovering && !reduceMotion
        Button { model.open(app) } label: {
            AppIcon(icon: model.library.icons[app.path]?.large, size: 36)
                .scaleEffect(lifted ? 1.18 : 1)
                .offset(y: lifted ? -2 : 0)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Theme.red).frame(width: hovering ? 22 : 0, height: 2).offset(y: 2)
                }
                .overlay(alignment: .bottomTrailing) {
                    if let number, model.commandHeld {
                        Text("\(number)").font(.system(size: 11, weight: .bold)).monospacedDigit().frame(width: 16, height: 16)
                            .foregroundStyle(Theme.paper).background(Theme.ink)
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.55), value: hovering)
        }
        .buttonStyle(.plain).onHover { hoveredAt = $0 ? model.hideCount : nil }
        .help(number.map { "\(app.name)（⌘\($0)）" } ?? app.name).accessibilityLabel(app.name)
        .contextMenu { AppMenu(model: model, app: app) }
    }
}

struct StatusText: View {
    let text: String, color: Color
    init(_ text: String, color: Color = Theme.ink) { self.text = text; self.color = color }
    var body: some View { Text(text).font(.system(size: 15, weight: .medium)).foregroundStyle(color).lineLimit(2).multilineTextAlignment(.trailing).frame(maxWidth: 560, alignment: .trailing) }
}

private struct RunningStatus: View {
    let count: Int, since: Date, cancel: () -> Void
    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { t in
            StatusText("AI 正在整理 \(count) 个应用，已用 \(max(0, Int(t.date.timeIntervalSince(since)))) 秒").monospacedDigit()
        }
        InkButton("取消", action: cancel)
    }
}

struct InkButton: View {
    let title: String, filled: Bool, action: () -> Void
    @State private var hovering = false
    init(_ title: String, filled: Bool = false, action: @escaping () -> Void) { self.title = title; self.filled = filled; self.action = action }
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .semibold)).padding(.horizontal, 14).frame(height: 32)
                .foregroundStyle(filled ? Theme.paper : Theme.ink)
                .background(filled ? Theme.ink : hovering ? Theme.hover : .clear)
                .overlay { Rectangle().strokeBorder(Theme.ink, lineWidth: 1.5) }
                .contentShape(.rect)
        }.buttonStyle(.plain).onHover { hovering = $0 }.fixedSize()
    }
}

struct AppIcon: View {
    let icon: CGImage?, size: CGFloat
    var body: some View {
        if let icon { Image(decorative: icon, scale: 2).resizable().interpolation(.high).frame(width: size, height: size) }
        else { RoundedRectangle(cornerRadius: size * 0.22).fill(Theme.hover).padding(size * 0.08).frame(width: size, height: size) }
    }
}

// MARK: 分栏

private struct GridView: View {
    let model: PanelModel
    var body: some View {
        let layout = model.layout
        let sections = Dictionary(uniqueKeysWithValues: model.library.sections.map { ($0.id, $0) })
        ScrollViewReader { proxy in
        ScrollView(layout.scrolls ? .vertical : []) {
            HStack(alignment: .top, spacing: IndexLayout.columnGap) {
                ForEach(layout.columns.indices, id: \.self) { c in
                    VStack(alignment: .leading, spacing: IndexLayout.sectionGap) {
                        ForEach(layout.columns[c], id: \.self.identity) { block in
                            if let s = sections[block.categoryID] { BlockView(model: model, section: s, block: block, rowHeight: layout.rowHeight) }
                        }
                    }.frame(width: layout.columnWidth, alignment: .topLeading)
                }
            }.frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollDisabled(!layout.scrolls)
        .onChange(of: model.selection) { _, path in if layout.scrolls, let path { proxy.scrollTo(path) } }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private extension IndexLayout.Block { var identity: String { "\(categoryID)-\(range.lowerBound)" } }

private struct BlockView: View {
    let model: PanelModel, section: Library.Section, block: IndexLayout.Block, rowHeight: CGFloat
    @State private var targeted = false

    var body: some View {
        // 排版和清单在同一次刷新里更新，这里再挡一下越界
        let apps = section.apps.indices.contains(block.range.upperBound - 1) ? Array(section.apps[block.range]) : []
        let hits = section.apps.count { model.results[$0.path] != nil }
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                Rectangle().fill(targeted ? Theme.red : Theme.ink).frame(height: 3)
                HStack(alignment: .firstTextBaseline) {
                    if block.showsTitle {
                        Text(section.category.name).font(.system(size: 20, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                        Spacer(minLength: 4)
                        Text("\(model.searching && !model.order.isEmpty ? hits : section.apps.count)").font(.system(size: 13, weight: .medium)).monospacedDigit()
                    } else {
                        Text("\(section.category.name) 续").font(.system(size: 15, weight: .medium)).lineLimit(1).opacity(0.55)
                        Spacer(minLength: 4)
                    }
                }.foregroundStyle(targeted ? Theme.red : Theme.ink).padding(.horizontal, 6).frame(height: 41, alignment: .center)
            }
            .frame(height: IndexLayout.headerHeight, alignment: .top)
            .opacity(model.searching && hits == 0 && !model.order.isEmpty ? 0.25 : 1)
            .accessibilityAddTraits(.isHeader)
            // 选中和命中由这里传给行：只有值变了的行会重画
            ForEach(apps) { app in
                AppRow(model: model, app: app, height: rowHeight, selected: model.selection == app.path,
                       matched: model.results[app.path], dimmed: model.searching && !model.order.isEmpty && model.results[app.path] == nil, searching: model.searching)
            }
        }
        .contentShape(.rect)
        .dropDestination(for: String.self) { paths, _ in
            let dropped = model.library.apps.filter { paths.contains($0.path) }
            for app in dropped { model.library.move(app, to: section.id) }
            return !dropped.isEmpty
        } isTargeted: { targeted = $0 }
    }
}

private struct AppRow: View {
    let model: PanelModel, app: AppRecord, height: CGFloat
    let selected: Bool, matched: Set<Int>?, dimmed: Bool, searching: Bool
    /// 记下是第几次打开面板时指到的。面板收起时收不到移出事件，靠这个作废
    @State private var hoveredAt: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let large = Preferences.shared.largeIcons
        let hovering = hoveredAt == model.hideCount
        let active = selected || hovering
        let moving = active && !reduceMotion
        let spring: Animation? = reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.6)
        HStack(spacing: 8) {
            // 放大时换高清图，小图放大会发虚
            AppIcon(icon: large || active ? model.library.icons[app.path]?.large : model.library.icons[app.path]?.small, size: large ? 28 : 22)
                .animation(spring) { $0.scaleEffect(moving ? 1.28 : 1) }
            label(matched).font(.system(size: fontSize)).lineLimit(1).minimumScaleFactor(0.88).allowsTightening(true)
                .animation(spring) { $0.offset(x: moving ? 4 : 0) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).frame(height: height)
        .foregroundStyle(selected ? (searching ? Color.white : Theme.paper) : Theme.ink)
        // 选中条和文字颜色立即切换：渐变过程中名字会看不清
        .background(selected ? (searching ? Theme.red : Theme.ink) : matched != nil ? Theme.mark : hovering ? Theme.hover : .clear)
        .overlay(alignment: .leading) {
            Rectangle().fill(Theme.red).frame(width: 3)
                .animation(spring) { $0.scaleEffect(y: active ? 1 : 0).opacity(active && !(selected && searching) ? 1 : 0) }
        }
        .opacity(dimmed ? 0.2 : 1)
        .contentShape(.rect)
        .onHover { hoveredAt = $0 ? model.hideCount : nil }
        .onTapGesture { model.open(app) }
        .draggable(app.path) { HStack { AppIcon(icon: model.library.icons[app.path]?.small, size: 22); Text(app.name) }.padding(6) }
        .contextMenu { AppMenu(model: model, app: app) }
        .help(app.name)
        .accessibilityElement(children: .ignore).accessibilityLabel(app.name).accessibilityAddTraits(.isButton)
        .accessibilityAction { model.open(app) }
    }

    private var fontSize: CGFloat { Preferences.shared.largeIcons ? 14 : 13 }

    private func label(_ matched: Set<Int>?) -> Text {
        guard let matched, !matched.isEmpty else { return Text(app.name) }
        var s = AttributedString()
        for (i, ch) in app.name.enumerated() {
            var piece = AttributedString(String(ch))
            if matched.contains(i) { piece.font = .system(size: fontSize, weight: .bold) }
            s += piece
        }
        return Text(s)
    }
}

private struct AppMenu: View {
    let model: PanelModel, app: AppRecord
    var body: some View {
        let library = model.library, current = library.state.categoryID(for: app)
        let pinned = library.state.isPinned(app)
        Button("打开") { model.open(app) }
        Button("在访达中显示") { model.revealInFinder(app) }
        Divider()
        Menu("移到分类") {
            ForEach(library.state.categories + [Builtin.other]) { c in
                Button { library.move(app, to: c.id) } label: { if c.id == current { Label(c.name, systemImage: "checkmark") } else { Text(c.name) } }
            }
        }
        Button(pinned ? "取消固定" : "固定到常用") { library.setPinned(app, !pinned) }
        Button("隐藏") { model.setHidden(app) }
        if !app.path.hasPrefix("/System/") {
            Divider()
            Button("移到废纸篓…", role: .destructive) { model.moveToTrash(app) }
        }
    }
}

// MARK: 整理预览

private struct OrganizePreview: View {
    let model: PanelModel, proposal: Organizer.Proposal

    var body: some View {
        let accepted = proposal.changes.count { !model.ai.rejected.contains($0.key) }
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(proposal.changes.isEmpty ? "分类已经合适，不用改" : "\(accepted) 个应用要换分类").font(.system(size: 34, weight: .semibold))
                Text(summary).font(.system(size: 13)).foregroundStyle(Theme.faint).lineLimit(1).help(summary)
            }
            Spacer()
            if !proposal.changes.isEmpty {
                InkButton(accepted == 0 ? "全选" : "全不选") { model.ai.rejected = accepted == 0 ? [] : Set(proposal.changes.map(\.key)) }
            }
            InkButton("返回") { model.reviewing = false }.keyboardShortcut(.cancelAction)
            InkButton("放弃") { model.ai.dismiss(); model.reviewing = false }
            InkButton("应用", filled: true) { model.ai.apply(); model.reviewing = false }
                .disabled(accepted == 0).opacity(accepted == 0 ? 0.35 : 1)
        }.frame(height: PanelModel.headerHeight)

        let groups = grouped, count = max(1, min(4, Int(model.gridSize.width / 300)))
        let columns = distribute(groups, count)
        ScrollView {
            HStack(alignment: .top, spacing: IndexLayout.columnGap) {
                ForEach(columns.indices, id: \.self) { c in
                    VStack(alignment: .leading, spacing: IndexLayout.sectionGap) {
                        ForEach(columns[c], id: \.name) { g in
                            VStack(alignment: .leading, spacing: 0) {
                                Rectangle().fill(Theme.ink).frame(height: 3)
                                HStack(alignment: .firstTextBaseline) {
                                    Text(g.name).font(.system(size: 20, weight: .bold))
                                    if g.isNew { Text("新分类").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.red) }
                                    Spacer(); Text("+\(g.changes.count)").font(.system(size: 13, weight: .medium)).monospacedDigit()
                                }.padding(.horizontal, 6).frame(height: 41)
                                ForEach(g.changes) { ChangeRow(model: model, change: $0) }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }.frame(maxHeight: .infinity, alignment: .top)
    }

    private var summary: String {
        var parts = ["其余 \(proposal.assignments.count - proposal.changes.count) 个不变"]
        if !proposal.changes.isEmpty { parts.append("右侧灰字是原来的分类。点一下取消单个改动，应用后还能撤销") }
        // 名单可能很长，放最后，截断也只截到它
        if !proposal.skipped.isEmpty { parts.append("AI 漏了 \(proposal.skipped.count) 个，保持原样：" + proposal.skipped.prefix(4).joined(separator: "、")) }
        return parts.joined(separator: "。")
    }

    private struct Group { var name: String; var isNew: Bool; var changes: [Organizer.Change] }
    private var grouped: [Group] {
        let old = Set(model.library.state.categories.map(\.name) + [Builtin.other.name])
        let by = Dictionary(grouping: proposal.changes, by: \.to)
        return (proposal.categories.map(\.name) + [Builtin.other.name]).compactMap { n in by[n].map { Group(name: n, isNew: !old.contains(n), changes: $0) } }
    }
    private func distribute(_ groups: [Group], _ n: Int) -> [[Group]] {
        var columns = Array(repeating: [Group](), count: n), heights = Array(repeating: 0, count: n)
        for g in groups {
            let i = heights.indices.min { heights[$0] < heights[$1] }!
            columns[i].append(g); heights[i] += 66 + g.changes.count * 29
        }
        return columns
    }
}

private struct ChangeRow: View {
    let model: PanelModel, change: Organizer.Change
    @State private var hovering = false
    var body: some View {
        let on = !model.ai.rejected.contains(change.key)
        Button {
            if on { model.ai.rejected.insert(change.key) } else { model.ai.rejected.remove(change.key) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.square.fill" : "square").font(.system(size: 13))
                AppIcon(icon: model.library.icons[change.path]?.small, size: 22)
                Text(change.name).font(.system(size: 13)).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 4)
                Text(change.from).font(.system(size: 11)).foregroundStyle(Theme.faint).lineLimit(1)
            }
            .padding(.horizontal, 6).frame(height: 29).background(hovering ? Theme.hover : .clear).opacity(on ? 1 : 0.45).contentShape(.rect)
        }.buttonStyle(.plain).onHover { hovering = $0 }
            .accessibilityLabel("\(change.name)，从\(change.from)移到\(change.to)").accessibilityValue(on ? "已选" : "未选")
    }
}
