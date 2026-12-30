import Foundation

/// 移到废纸篓之前的检查
public enum AppRemoval {
    public static var allowedFolders: [String] { ["/Applications/", NSHomeDirectory() + "/Applications/"] }

    /// 不能由索引删除时返回原因。running 是正在运行的程序包路径
    public static func obstacle(path: String, ownPath: String, running: [String], folders: [String] = allowedFolders) -> String? {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let folder = { (p: String) in folders.contains { p.hasPrefix($0) } }
        var info = stat()
        // SF_RESTRICTED：系统完整性保护
        if real.hasPrefix("/System/") || (stat(real, &info) == 0 && info.st_flags & 0x0008_0000 != 0) { return "这是系统自带的应用，删不掉" }
        if real == URL(fileURLWithPath: ownPath).resolvingSymlinksInPath().path { return "不能在索引里删除它自己" }
        if !folder(real) { return "它实际装在别的位置（\((real as NSString).deletingLastPathComponent)），请在访达里处理" }
        if running.contains(where: { $0 == real || $0.hasPrefix(real + "/") }) { return "它正在运行，请先退出" }
        return nil
    }

    /// 移动文件夹需要对它本身有写权限；安装包装给 root 的应用没有
    public static func needsFinder(path: String) -> Bool { !FileManager.default.isWritableFile(atPath: path) }
}
