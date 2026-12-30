import Foundation

public enum AppScanner {
    public static var defaultRoots: [String] {
        ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices/Applications"]
    }

    public static func scan(roots: [String] = defaultRoots, excluding ownBundleID: String? = nil) -> [AppRecord] {
        let fm = FileManager.default
        var found: [AppRecord] = []
        var seen = Set<String>()
        for root in roots {
            guard let walker = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil,
                                             options: [.skipsPackageDescendants, .skipsHiddenFiles]) else { continue }
            for case let url as URL in walker where url.pathExtension == "app" {
                // 有的应用是符号链接，解析后再取图标，否则图标会带快捷方式箭头
                let real = url.resolvingSymlinksInPath()
                guard seen.insert(real.path).inserted, let app = record(at: real, shownAs: url) else { continue }
                if let ownBundleID, app.bundleID == ownBundleID { continue }
                found.append(app)
            }
        }
        return disambiguate(found).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func record(at url: URL, shownAs link: URL) -> AppRecord? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        var plistURL = url.appending(path: "Contents/Info.plist")
        if !fm.fileExists(atPath: plistURL.path) {
            // iPhone 应用装在 Wrapper 里
            let wrapped = url.appending(path: "WrappedBundle").resolvingSymlinksInPath().appending(path: "Info.plist")
            if fm.fileExists(atPath: wrapped.path) { plistURL = wrapped }
        }
        let info = plist(plistURL) ?? [:]
        let fileName = link.deletingPathExtension().lastPathComponent
        let mtime = [url, plistURL].map { u in
            ((try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        }
        let version = (info["CFBundleVersion"] as? String) ?? ""
        let category = ((info["LSApplicationCategoryType"] as? String) ?? "").replacingOccurrences(of: "public.app-category.", with: "")
        return AppRecord(path: url.path, bundleID: (info["CFBundleIdentifier"] as? String) ?? "",
                         name: localizedName(of: url) ?? finderName(of: link),
                         altName: fileName, systemCategory: category,
                         stamp: "\(version)|\(Int(mtime[0]))|\(Int(mtime[1]))")
    }

    static func plist(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// 读应用自带的简体中文名称
    static func localizedName(of app: URL) -> String? {
        let resources = app.appending(path: "Contents/Resources")
        func pick(_ table: [String: Any]?) -> String? {
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let s = table?[key] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty { return s }
            }
            return nil
        }
        let codes = ["zh_CN", "zh-Hans", "zh_Hans", "zh-CN", "zh-Hans-CN", "zh"]
        if let table = plist(resources.appending(path: "InfoPlist.loctable")) {
            for code in codes { if let name = pick(table[code] as? [String: Any]) { return name } }
        }
        for code in codes {
            if let name = pick(plist(resources.appending(path: "\(code).lproj/InfoPlist.strings"))) { return name }
        }
        return nil
    }

    static func finderName(of app: URL) -> String {
        let name = FileManager.default.displayName(atPath: app.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// 同名应用（例如两个版本的 IDLE）补上所在文件夹
    static func disambiguate(_ input: [AppRecord]) -> [AppRecord] {
        let copies = Dictionary(grouping: input.filter { !$0.bundleID.isEmpty }, by: \.bundleID).filter { $0.value.count > 1 }
        let apps = input.map { app in
            var copy = app
            copy.duplicate = copies[app.bundleID] == nil ? nil : true
            return copy
        }
        let repeated = Dictionary(grouping: apps, by: \.name).filter { $0.value.count > 1 }
        guard !repeated.isEmpty else { return apps }
        return apps.map { app in
            guard repeated[app.name] != nil else { return app }
            let folder = URL(fileURLWithPath: app.path).deletingLastPathComponent().lastPathComponent
            guard !["Applications", "Utilities"].contains(folder) else { return app }
            var copy = app
            // 文件夹名带版本号就只补版本号：IDLE 3.11
            let last = folder.split(separator: " ").last.map(String.init) ?? folder
            copy.name += last.first?.isNumber == true ? " \(last)" : " · \(folder)"
            return copy
        }
    }
}
