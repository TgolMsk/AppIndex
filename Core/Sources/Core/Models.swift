import Foundation

/// 一个已安装的应用
public struct AppRecord: Codable, Sendable, Identifiable, Hashable {
    public var path: String
    public var bundleID: String
    /// 界面上显示的名称（优先中文）
    public var name: String
    /// 文件名，搜索英文名时用
    public var altName: String
    /// 系统自带的分类，例如 developer-tools
    public var systemCategory: String
    /// 版本和修改时间拼成的标记，变了就要重取图标
    public var stamp: String
    /// 装了不止一份同一标识的应用（例如两个版本的 IDLE）
    public var duplicate: Bool?

    public var id: String { path }
    /// 分类、置顶等记录用的键：同一应用换了位置也能认出来；有多份时按路径分开记
    public var key: String { bundleID.isEmpty || duplicate == true ? path : bundleID }
    /// 分开记之前按标识记下的数据仍然有效
    var sharedKey: String? { duplicate == true && !bundleID.isEmpty ? bundleID : nil }

    public init(path: String, bundleID: String, name: String, altName: String, systemCategory: String, stamp: String, duplicate: Bool? = nil) {
        self.path = path; self.bundleID = bundleID; self.name = name
        self.altName = altName; self.systemCategory = systemCategory; self.stamp = stamp; self.duplicate = duplicate
    }
}

public struct AppCategory: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public init(id: String = UUID().uuidString, name: String) { self.id = id; self.name = name }
}

public struct Assignment: Codable, Sendable, Hashable {
    public enum Source: String, Codable, Sendable { case manual, ai }
    public var categoryID: String
    public var source: Source
    public init(categoryID: String, source: Source) { self.categoryID = categoryID; self.source = source }
}

/// 用户数据：分类、归属、置顶、隐藏、使用记录
public struct LibraryState: Codable, Sendable, Equatable {
    public var categories: [AppCategory]
    public var assignments: [String: Assignment]
    public var pinned: [String]
    public var hidden: Set<String>
    public var launches: [String: Int]
    /// 从索引里打开的时间，给「最近」用
    public var opened: [String: Date]?
    /// AI 重新设计分类后，内置分类对应到哪个新分类；以后新装的应用靠它归位
    public var fallbacks: [String: String]?
    /// 搜某个词时上次打开的是哪个应用
    public var choices: [String: String]?

    public init(categories: [AppCategory] = Builtin.categories, assignments: [String: Assignment] = [:],
                pinned: [String] = [], hidden: Set<String> = Builtin.hidden, launches: [String: Int] = [:]) {
        self.categories = categories; self.assignments = assignments
        self.pinned = pinned; self.hidden = hidden; self.launches = launches
    }

    public func assignment(for app: AppRecord) -> Assignment? {
        assignments[app.key] ?? app.sharedKey.flatMap { assignments[$0] }
    }
    public func isHidden(_ app: AppRecord) -> Bool { hidden.contains(app.key) || app.sharedKey.map(hidden.contains) == true }
    public func isPinned(_ app: AppRecord) -> Bool { pinned.contains(app.key) || app.sharedKey.map(pinned.contains) == true }

    /// 归属优先级：手动或 AI 指定 > 内置对照表 > 系统分类 > 未分类
    public func categoryID(for app: AppRecord) -> String {
        let known = Set(categories.map(\.id) + [Builtin.other.id])
        if let a = assignment(for: app), known.contains(a.categoryID) { return a.categoryID }
        for builtin in [Builtin.apps[app.bundleID], Builtin.systemCategories[app.systemCategory]] {
            guard let builtin else { continue }
            if known.contains(builtin) { return builtin }
            if let mapped = fallbacks?[builtin], known.contains(mapped) { return mapped }
        }
        return Builtin.other.id
    }

    public mutating func move(_ app: AppRecord, to categoryID: String) {
        assignments[app.key] = Assignment(categoryID: categoryID, source: .manual)
    }

    public mutating func remember(_ query: String, _ app: AppRecord) {
        let q = SearchName.normalize(query)
        guard !q.isEmpty, q.count <= 24 else { return }
        var all = choices ?? [:]
        all[q] = app.key
        // 记得太多就扔掉一批，反正常用的很快会记回来
        if all.count > 400 { all = Dictionary(uniqueKeysWithValues: all.sorted { $0.key.count < $1.key.count }.prefix(300).map { ($0.key, $0.value) }) }
        choices = all
    }

    public mutating func setHidden(_ app: AppRecord, _ on: Bool) {
        if on { hidden.insert(app.key) } else {
            hidden.remove(app.key)
            if let shared = app.sharedKey { hidden.remove(shared) }
        }
    }

    public mutating func setPinned(_ app: AppRecord, _ on: Bool) {
        pinned.removeAll { $0 == app.key || $0 == app.sharedKey }
        if on { pinned.append(app.key) }
    }

    /// 某个标识从多份变回一份时，把按路径记下的数据挪回标识名下（路径记录较新，覆盖旧的）
    public mutating func mergeCopies(from old: [AppRecord], to new: [AppRecord]) {
        let single = Dictionary(new.filter { $0.duplicate != true && !$0.bundleID.isEmpty }.map { ($0.path, $0.bundleID) }, uniquingKeysWith: { a, _ in a })
        for app in old where app.duplicate == true {
            guard let id = single[app.path] else { continue }
            let path = app.path
            if let a = assignments.removeValue(forKey: path) { assignments[id] = a }
            if hidden.remove(path) != nil { hidden.insert(id) }
            if let i = pinned.firstIndex(of: path) { pinned[i] = id }
            if let n = launches.removeValue(forKey: path) { launches[id, default: 0] += n }
            if let d = opened?.removeValue(forKey: path) { opened?[id] = d }
        }
    }

    /// 删掉分类，里面的应用回到默认归属
    public mutating func deleteCategory(_ id: String) {
        categories.removeAll { $0.id == id }
        assignments = assignments.filter { $0.value.categoryID != id }
    }
}
