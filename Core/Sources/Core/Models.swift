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

    public var id: String { path }
    /// 分类、置顶等记录用的键：同一应用换了位置也能认出来
    public var key: String { bundleID.isEmpty ? path : bundleID }

    public init(path: String, bundleID: String, name: String, altName: String, systemCategory: String, stamp: String) {
        self.path = path; self.bundleID = bundleID; self.name = name
        self.altName = altName; self.systemCategory = systemCategory; self.stamp = stamp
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

/// 用户数据：分类、归属、置顶、隐藏、使用次数
public struct LibraryState: Codable, Sendable, Equatable {
    public var categories: [AppCategory]
    public var assignments: [String: Assignment]
    public var pinned: [String]
    public var hidden: Set<String>
    public var launches: [String: Int]

    public init(categories: [AppCategory] = Builtin.categories, assignments: [String: Assignment] = [:],
                pinned: [String] = [], hidden: Set<String> = Builtin.hidden, launches: [String: Int] = [:]) {
        self.categories = categories; self.assignments = assignments
        self.pinned = pinned; self.hidden = hidden; self.launches = launches
    }

    /// 归属优先级：手动或 AI 指定 > 内置对照表 > 系统分类 > 未分类
    public func categoryID(for app: AppRecord) -> String {
        let known = Set(categories.map(\.id))
        if let a = assignments[app.key], known.contains(a.categoryID) { return a.categoryID }
        if let c = Builtin.apps[app.bundleID], known.contains(c) { return c }
        if let c = Builtin.systemCategories[app.systemCategory], known.contains(c) { return c }
        return Builtin.other.id
    }

    public mutating func move(_ key: String, to categoryID: String) {
        if categoryID == Builtin.other.id { assignments[key] = nil } else {
            assignments[key] = Assignment(categoryID: categoryID, source: .manual)
        }
    }
}
