import AppKit

let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
// 要不要程序坞图标在这里就定下，免得启动时图标闪一下。开发用的离屏模式不显示
var showsDock = Preferences.shared.showsDockIcon
#if DEBUG
if UserDefaults.standard.string(forKey: "snapshot") != nil { showsDock = false }
#endif
NSApplication.shared.setActivationPolicy(showsDock ? .regular : .accessory)
NSApplication.shared.run()
