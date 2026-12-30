import AppKit
import Core
import CoreServices

/// 应用清单、图标和分类。打开时先用上次的缓存，再在后台核对
@Observable
final class Library {
    private(set) var apps: [AppRecord] = []
    private(set) var icons: [String: IconPair] = [:]
    private(set) var state = LibraryState()
    /// 上一次 AI 整理前后的状态，用来撤销
    private(set) var undoRecord: UndoRecord?
    private(set) var sections: [Section] = []
    private(set) var frequent: [AppRecord] = []
    private(set) var recent: [AppRecord] = []
    private(set) var firstRunProgress: (done: Int, total: Int)?

    struct Section: Identifiable, Equatable {
        var category: AppCategory
        var apps: [AppRecord]
        var id: String { category.id }
    }

    struct UndoRecord: Codable, Equatable { var before: LibraryState; var after: LibraryState }

    /// 分组变化后通知界面重算搜索结果
    @ObservationIgnored var didRebuild: () -> Void = {}
    @ObservationIgnored private var searchNames: [String: (source: String, name: SearchName, alt: SearchName?)] = [:]
    @ObservationIgnored private var lastUsed: [String: Date] = [:]
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var atlas: IconAtlas?
    @ObservationIgnored private var useCounts: [String: Int] = [:]
    @ObservationIgnored private var stream: FSEventStreamRef?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(folder: URL? = nil) {
        self.folder = folder ?? URL.applicationSupportDirectory.appending(path: "AppIndex")
    }
    private var stateURL: URL { folder.appending(path: "library.json") }
    private var undoURL: URL { folder.appending(path: "before-organize.json") }
    private var catalogURL: URL { folder.appending(path: "catalog.json") }
    private var atlasURL: URL { folder.appending(path: "icons.atlas") }

    private nonisolated struct Catalog: Codable, Sendable { var apps: [AppRecord]; var useCounts: [String: Int]; var lastUsed: [String: Date]? }

    func start() {
        load()
        // 从别处打开的应用也要进「最近」
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let path = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleURL?.resolvingSymlinksInPath().path
            MainActor.assumeIsolated {
                guard let self, let path, self.apps.contains(where: { $0.path == path }) else { return }
                self.lastUsed[path] = .now
                self.rebuild()
            }
        }
        watch()
        refresh()
    }

    /// 只读缓存，这一步决定打开速度
    func load() {
        func read<T: Decodable>(_ url: URL) -> T? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
        if let data = try? Data(contentsOf: stateURL) {
            if let s = try? JSONDecoder().decode(LibraryState.self, from: data) { state = s } else {
                // 文件坏了就留个底，不直接覆盖
                try? FileManager.default.moveItem(at: stateURL, to: folder.appending(path: "library-damaged-\(Int(Date.now.timeIntervalSince1970)).json"))
            }
        }
        undoRecord = read(undoURL)
        // 0.1.0 只存了整理前的状态；补上整理后的，存回去固定下来
        if undoRecord == nil, let before: LibraryState = read(undoURL) {
            undoRecord = UndoRecord(before: before, after: state)
            try? JSONEncoder().encode(undoRecord).write(to: undoURL, options: .atomic)
        }
        atlas = IconAtlas.load(atlasURL)
        if let c: Catalog = read(catalogURL) {
            apps = c.apps; useCounts = c.useCounts; lastUsed = c.lastUsed ?? [:]
            for app in apps { icons[app.path] = atlas?.icon(for: app.path) }
        }
        rebuild()
    }

    private nonisolated static var roots: [String] {
        #if DEBUG
        // 生成示例截图时只扫描指定目录
        if let path = UserDefaults.standard.string(forKey: "root") { return [path] }
        #endif
        return AppScanner.defaultRoots
    }

    func refresh() {
        guard !refreshing else { refreshAgain = true; return }
        refreshing = true
        let oldAtlas = atlas
        let atlasURL = atlasURL, catalogURL = catalogURL, folder = folder
        Task {
            let environment = IconAtlas.currentEnvironment()
            let scanned = await Task.detached(priority: .userInitiated) { AppScanner.scan(roots: Self.roots, excluding: Bundle.main.bundleIdentifier) }.value
            // 扫描结果为空多半是磁盘还没就绪，不拿它覆盖已有清单
            if !scanned.isEmpty {
                if scanned != apps {
                    var merged = state
                    merged.mergeCopies(from: apps, to: scanned)
                    apps = scanned
                    if merged != state { change { $0 = merged } } else { rebuild() }
                }
                let renewAll = oldAtlas?.environment != environment
                let stale = scanned.filter { renewAll || oldAtlas?.stamp(for: $0.path) != $0.stamp }
                if !stale.isEmpty {
                    if oldAtlas == nil { firstRunProgress = (0, stale.count) }
                    var fresh: [String: IconAtlas.Bitmap] = [:]
                    for await bitmap in Self.render(stale) {
                        fresh[bitmap.path] = bitmap
                        icons[bitmap.path] = IconAtlas.icon(from: bitmap)
                        if firstRunProgress != nil { firstRunProgress = (fresh.count, stale.count) }
                    }
                    firstRunProgress = nil
                    didRebuild()
                    let done = fresh
                    await Task.detached(priority: .utility) {
                        let all = scanned.compactMap { done[$0.path] ?? oldAtlas?.bitmap(for: $0.path) }
                        try? IconAtlas.write(all, environment: environment, to: atlasURL)
                    }.value
                    // 换成映射文件里的图，释放刚才画图占的内存
                    if let a = IconAtlas.load(atlasURL) {
                        atlas = a
                        icons = Dictionary(uniqueKeysWithValues: scanned.compactMap { app in a.icon(for: app.path).map { (app.path, $0) } })
                    }
                }
                let usage = await Task.detached(priority: .utility) { Self.readUsage(scanned) }.value
                // 系统记录的时间可能比刚才记下的旧，逐个取新的
                let times = usage.lastUsed.merging(lastUsed.filter { p in scanned.contains { $0.path == p.key } }) { max($0, $1) }
                if usage.counts != useCounts || times != lastUsed { useCounts = usage.counts; lastUsed = times; rebuild() }
                let catalog = Catalog(apps: scanned, useCounts: usage.counts, lastUsed: times)
                await Task.detached(priority: .utility) {
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try? JSONEncoder().encode(catalog).write(to: catalogURL, options: .atomic)
                }.value
            }
            refreshing = false
            if refreshAgain { refreshAgain = false; refresh() }
        }
    }

    private nonisolated static func render(_ apps: [AppRecord]) -> AsyncStream<IconAtlas.Bitmap> {
        AsyncStream { c in
            Task.detached(priority: .userInitiated) {
                await withTaskGroup(of: IconAtlas.Bitmap.self) { group in
                    var next = apps.makeIterator()
                    for _ in 0..<4 { if let a = next.next() { group.addTask { autoreleasepool { IconAtlas.render(a) } } } }
                    while let b = await group.next() {
                        c.yield(b)
                        if let a = next.next() { group.addTask { autoreleasepool { IconAtlas.render(a) } } }
                    }
                }
                c.finish()
            }
        }
    }

    /// 系统记录的打开次数和时间，用来排「常用」和「最近」
    private nonisolated static func readUsage(_ apps: [AppRecord]) -> (counts: [String: Int], lastUsed: [String: Date]) {
        var counts: [String: Int] = [:], dates: [String: Date] = [:]
        for app in apps {
            guard let item = MDItemCreate(nil, app.path as CFString) else { continue }
            if let n = MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? Int { counts[app.path] = n }
            if let d = MDItemCopyAttribute(item, "kMDItemLastUsedDate" as CFString) as? Date { dates[app.path] = d }
        }
        return (counts, dates)
    }

    /// 图标外观或系统版本变了，目录并不会有动静，打开面板时顺便看一眼
    func checkEnvironment() {
        if let atlas, atlas.environment != IconAtlas.currentEnvironment() { refresh() }
    }

    private func watch() {
        guard stream == nil else { return }
        let paths = AppScanner.defaultRoots as CFArray
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            let library = Unmanaged<Library>.fromOpaque(info!).takeUnretainedValue()
            MainActor.assumeIsolated { library.refresh() }
        }, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 3, 0)
        if let stream { FSEventStreamSetDispatchQueue(stream, .main); FSEventStreamStart(stream) }
    }

    // MARK: 分组

    var visibleApps: [AppRecord] { apps.filter { !state.isHidden($0) } }
    var hiddenApps: [AppRecord] { apps.filter { state.isHidden($0) } }

    private func rebuild() {
        let visible = visibleApps
        var groups: [String: [AppRecord]] = [:]
        for app in visible { groups[state.categoryID(for: app), default: []].append(app) }
        let builtin = Set(Builtin.categories.map(\.id))
        // 自己建的分类空着也显示，好把应用拖进去
        sections = (state.categories + [Builtin.other]).compactMap { c in
            if let apps = groups[c.id] { return Section(category: c, apps: apps) }
            return builtin.contains(c.id) || c.id == Builtin.other.id ? nil : Section(category: c, apps: [])
        }
        for app in apps {
            let source = app.name + "\n" + app.altName
            if searchNames[app.path]?.source != source {
                searchNames[app.path] = (source, SearchName(app.name), app.altName == app.name ? nil : SearchName(app.altName))
            }
        }
        let pinned = state.pinned.compactMap { key in visible.first { $0.key == key } ?? visible.first { $0.bundleID == key } }
        let rest = visible.filter { !state.isPinned($0) && usage($0) > 0 }.sorted { usage($0) > usage($1) }
        frequent = Array((pinned + rest).prefix(9))
        recent = Array(visible.compactMap { app in lastOpened(app).map { (app, $0) } }.sorted { $0.1 > $1.1 }.map(\.0).prefix(9))
        didRebuild()
    }

    func usage(_ app: AppRecord) -> Int { (state.launches[app.key] ?? 0) * 5 + (useCounts[app.path] ?? 0) }
    private func lastOpened(_ app: AppRecord) -> Date? { [state.opened?[app.key], lastUsed[app.path]].compactMap(\.self).max() }

    func search(_ query: String) -> [(app: AppRecord, matched: Set<Int>)] {
        let visible = visibleApps
        let top = max(1, visible.map { useCounts[$0.path] ?? 0 }.max() ?? 1)
        let remembered = state.choices?[SearchName.normalize(query)]
        return visible.compactMap { app -> (AppRecord, Set<Int>, Int)? in
            guard let names = searchNames[app.path] else { return nil }
            var matched: Set<Int> = [], match = 0
            if let hit = names.name.match(query) { matched = hit.matched; match = hit.score }
            else if let hit = names.alt?.match(query) { match = hit.score - 15 }
            else { return nil }
            let score = SearchRanking.score(match: match, usage: useCounts[app.path] ?? 0, topUsage: top,
                                            opened: state.launches[app.key] ?? 0, remembered: remembered == app.key)
            return (app, matched, score)
        }.sorted { $0.2 > $1.2 }.map { ($0.0, $0.1) }
    }

    /// 被隐藏但名字对得上的应用，免得用户以为没装
    func searchHidden(_ query: String) -> [AppRecord] {
        hiddenApps.filter { app in
            !Builtin.hidden.contains(app.key) && (searchNames[app.path].map { $0.name.match(query) != nil || $0.alt?.match(query) != nil } ?? false)
        }
    }

    func remember(_ query: String, _ app: AppRecord) { change { $0.remember(query, app) } }

    // MARK: 修改

    private func change(_ edit: (inout LibraryState) -> Void) {
        edit(&state)
        rebuild()
        saveTask?.cancel()
        saveTask = Task { try? await Task.sleep(for: .milliseconds(300)); if !Task.isCancelled { saveNow() } }
    }
    func saveNow() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    }

    func move(_ app: AppRecord, to category: String) { change { $0.move(app, to: category) } }
    func setHidden(_ app: AppRecord, _ on: Bool) { change { $0.setHidden(app, on) } }
    func setPinned(_ app: AppRecord, _ on: Bool) { change { $0.setPinned(app, on) } }
    func addCategory(_ name: String) { change { $0.categories.append(AppCategory(name: name)) } }
    func renameCategory(_ id: String, _ name: String) { change { s in if let i = s.categories.firstIndex(where: { $0.id == id }) { s.categories[i].name = name } } }
    func deleteCategory(_ id: String) { change { $0.deleteCategory(id) } }
    /// 这个分类里有多少是手动或 AI 放进去的
    func assignedCount(_ category: String) -> Int { state.assignments.values.count { $0.categoryID == category } }
    func moveCategories(_ from: IndexSet, _ to: Int) { change { $0.categories.move(fromOffsets: from, toOffset: to) } }
    func resetCategories() { change { $0.categories = Builtin.categories; $0.assignments = [:]; $0.fallbacks = nil } }

    func apply(_ proposal: Organizer.Proposal, rejecting rejected: Set<String>) {
        let before = state
        change { $0 = Organizer.apply(proposal, rejecting: rejected, to: $0, apps: apps) }
        let record = UndoRecord(before: before, after: state)
        undoRecord = record
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(record).write(to: undoURL, options: .atomic)
    }
    func undoOrganize() {
        guard let record = undoRecord else { return }
        change { $0 = Organizer.revert($0, before: record.before, after: record.after) }
        undoRecord = nil
        try? FileManager.default.removeItem(at: undoURL)
    }

    // MARK: 删除

    /// 移到废纸篓。失败时返回系统给的原因
    func trash(_ app: AppRecord) async -> String? {
        let url = URL(fileURLWithPath: app.path)
        let problem = await Task.detached(priority: .userInitiated) { () -> String? in
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch { return error.localizedDescription }
            return FileManager.default.fileExists(atPath: url.path) ? "应用还在原处" : nil
        }.value
        refresh()
        return problem
    }

    func open(_ app: AppRecord) {
        change { $0.launches[app.key, default: 0] += 1; $0.opened = ($0.opened ?? [:]).merging([app.key: .now]) { $1 } }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "showtest") { print("打开 \(app.name)"); return }
        #endif
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: .init()) { _, error in
            guard let message = error?.localizedDescription else {
                // 打开成功后退出前台候选，免得退掉那个应用时焦点落回索引、面板又弹出来
                Task { @MainActor in NSApp.yieldFocusIfIdle() }
                return
            }
            Task { @MainActor in
                let alert = NSAlert()
                alert.messageText = "打不开「\(app.name)」"
                alert.informativeText = message
                NSApp.activate()
                alert.runModal()
                NSApp.yieldFocusIfIdle()
            }
        }
    }
}
