import AppKit
import Core
import CoreServices

/// 应用清单、图标和分类。打开时先用上次的缓存，再在后台核对
@Observable
final class Library {
    private(set) var apps: [AppRecord] = []
    private(set) var icons: [String: IconPair] = [:]
    private(set) var state = LibraryState()
    /// 上一次 AI 整理之前的状态，用来撤销
    private(set) var beforeOrganize: LibraryState?
    private(set) var sections: [Section] = []
    private(set) var frequent: [AppRecord] = []
    private(set) var firstRunProgress: (done: Int, total: Int)?

    struct Section: Identifiable, Equatable {
        var category: AppCategory
        var apps: [AppRecord]
        var id: String { category.id }
    }

    @ObservationIgnored private(set) var searchNames: [String: (name: SearchName, alt: SearchName?)] = [:]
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

    private nonisolated struct Catalog: Codable, Sendable { var apps: [AppRecord]; var useCounts: [String: Int] }

    func start() {
        load()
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
        beforeOrganize = read(undoURL)
        atlas = IconAtlas.load(atlasURL)
        if let c: Catalog = read(catalogURL) {
            apps = c.apps; useCounts = c.useCounts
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
                if scanned != apps { apps = scanned; rebuild() }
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
                let counts = await Task.detached(priority: .utility) { Self.readUseCounts(scanned) }.value
                if counts != useCounts { useCounts = counts; rebuild() }
                let catalog = Catalog(apps: scanned, useCounts: counts)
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

    /// 系统记录的打开次数，用来给「常用」排序
    private nonisolated static func readUseCounts(_ apps: [AppRecord]) -> [String: Int] {
        var out: [String: Int] = [:]
        for app in apps {
            guard let item = MDItemCreate(nil, app.path as CFString), let n = MDItemCopyAttribute(item, "kMDItemUseCount" as CFString) as? Int else { continue }
            out[app.path] = n
        }
        return out
    }

    private func watch() {
        guard stream == nil else { return }
        let paths = AppScanner.defaultRoots.filter { FileManager.default.fileExists(atPath: $0) } as CFArray
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            let library = Unmanaged<Library>.fromOpaque(info!).takeUnretainedValue()
            MainActor.assumeIsolated { library.refresh() }
        }, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 3, 0)
        if let stream { FSEventStreamSetDispatchQueue(stream, .main); FSEventStreamStart(stream) }
    }

    // MARK: 分组

    var visibleApps: [AppRecord] { apps.filter { !state.hidden.contains($0.key) } }
    var hiddenApps: [AppRecord] { apps.filter { state.hidden.contains($0.key) } }

    private func rebuild() {
        var groups: [String: [AppRecord]] = [:]
        for app in visibleApps { groups[state.categoryID(for: app), default: []].append(app) }
        sections = (state.categories + [Builtin.other]).compactMap { c in groups[c.id].map { Section(category: c, apps: $0) } }
        for app in apps where searchNames[app.path] == nil {
            searchNames[app.path] = (SearchName(app.name), app.altName == app.name ? nil : SearchName(app.altName))
        }
        let pinned = state.pinned.compactMap { key in visibleApps.first { $0.key == key } }
        let rest = visibleApps.filter { !state.pinned.contains($0.key) && usage($0) > 0 }.sorted { usage($0) > usage($1) }
        frequent = Array((pinned + rest).prefix(9))
    }

    func usage(_ app: AppRecord) -> Int { (state.launches[app.key] ?? 0) * 5 + (useCounts[app.path] ?? 0) }

    func search(_ query: String) -> [(app: AppRecord, matched: Set<Int>)] {
        let top = max(1, visibleApps.map(usage).max() ?? 1)
        return visibleApps.compactMap { app -> (AppRecord, Set<Int>, Int)? in
            guard let names = searchNames[app.path] else { return nil }
            let bonus = usage(app) * 9 / top
            if let hit = names.name.match(query) { return (app, hit.matched, hit.score + bonus) }
            if let hit = names.alt?.match(query) { return (app, [], hit.score - 15 + bonus) }
            return nil
        }.sorted { $0.2 > $1.2 }.map { ($0.0, $0.1) }
    }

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

    func move(_ app: AppRecord, to category: String) { change { $0.move(app.key, to: category) } }
    func setHidden(_ app: AppRecord, _ on: Bool) { change { if on { $0.hidden.insert(app.key) } else { $0.hidden.remove(app.key) } } }
    func setPinned(_ app: AppRecord, _ on: Bool) { change { s in s.pinned.removeAll { $0 == app.key }; if on { s.pinned.append(app.key) } } }
    func addCategory(_ name: String) { change { $0.categories.append(AppCategory(name: name)) } }
    func renameCategory(_ id: String, _ name: String) { change { s in if let i = s.categories.firstIndex(where: { $0.id == id }) { s.categories[i].name = name } } }
    func deleteCategory(_ id: String) { change { s in s.categories.removeAll { $0.id == id }; s.assignments = s.assignments.filter { $0.value.categoryID != id } } }
    func moveCategories(_ from: IndexSet, _ to: Int) { change { $0.categories.move(fromOffsets: from, toOffset: to) } }
    func resetCategories() { change { $0.categories = Builtin.categories; $0.assignments = [:] } }

    func apply(_ proposal: Organizer.Proposal, rejecting rejected: Set<String>) {
        beforeOrganize = state
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: undoURL, options: .atomic)
        change { $0 = Organizer.apply(proposal, rejecting: rejected, to: $0, apps: apps) }
    }
    func undoOrganize() {
        guard let old = beforeOrganize else { return }
        // 只还原分类，不动这之后的置顶、隐藏和使用次数
        change { $0.categories = old.categories; $0.assignments = old.assignments }
        beforeOrganize = nil
        try? FileManager.default.removeItem(at: undoURL)
    }

    func open(_ app: AppRecord) {
        change { $0.launches[app.key, default: 0] += 1 }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app.path), configuration: .init()) { _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in
                let alert = NSAlert()
                alert.messageText = "打不开「\(app.name)」"
                alert.informativeText = message
                NSApp.activate()
                alert.runModal()
            }
        }
    }
}
