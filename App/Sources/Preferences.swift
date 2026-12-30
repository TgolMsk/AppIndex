import AppKit
import Carbon.HIToolbox
import Core
import ServiceManagement

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32 // Carbon 修饰键
    var label: String

    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(optionKey), label: "`")

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + label
    }

    init(keyCode: UInt32, modifiers: UInt32, label: String) { self.keyCode = keyCode; self.modifiers = modifiers; self.label = label }

    /// 从按键事件生成；没有修饰键的普通字母不接受
    init?(event: NSEvent) {
        let f = event.modifierFlags
        var m: UInt32 = 0
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        if f.contains(.command) { m |= UInt32(cmdKey) }
        let code = Int(event.keyCode)
        let named: [Int: String] = [kVK_Space: "空格", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
            kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"]
        let isFunction = named[code]?.hasPrefix("F") == true
        guard isFunction || m & ~UInt32(shiftKey) != 0 else { return nil }
        let text = named[code] ?? (event.characters(byApplyingModifiers: []) ?? "").uppercased()
        guard !text.isEmpty else { return nil }
        self.init(keyCode: UInt32(code), modifiers: m, label: text)
    }
}

@Observable
final class Preferences {
    static let shared = Preferences()
    @ObservationIgnored private let store = UserDefaults.standard
    @ObservationIgnored var onStatusItemChange: (() -> Void)?

    var shortcut: Shortcut { didSet { save(shortcut, "shortcut") } }
    var showsDockIcon: Bool { didSet { store.set(showsDockIcon, forKey: "showsDockIcon"); onDockIconChange?() } }
    @ObservationIgnored var onDockIconChange: (() -> Void)?
    var showsStatusItem: Bool { didSet { store.set(showsStatusItem, forKey: "showsStatusItem"); onStatusItemChange?() } }
    var provider: AIProvider? { didSet { store.set(provider?.rawValue, forKey: "ai.provider") } }
    var baseURLs: [String: String] { didSet { store.set(baseURLs, forKey: "ai.baseURLs") } }
    var models: [String: String] { didSet { store.set(models, forKey: "ai.models") } }
    var organize: Organizer.Options { didSet { save(organize, "ai.organize") } }
    var commandPaths: [String: String] { didSet { store.set(commandPaths, forKey: "ai.commandPaths") } }
    var englishInput: Bool { didSet { store.set(englishInput, forKey: "englishInput") } }
    /// 第一次使用时的提示看过了没有
    var onboarded: Bool { didSet { store.set(onboarded, forKey: "onboarded") } }
    var largeIcons: Bool { didSet { store.set(largeIcons, forKey: "largeIcons") } }
    var showsRecent: Bool { didSet { store.set(showsRecent, forKey: "showsRecent") } }
    var hotCorner: HotCorner { didSet { store.set(hotCorner.rawValue, forKey: "hotCorner"); onSummonChange?() } }
    var usesF4: Bool { didSet { store.set(usesF4, forKey: "usesF4"); onSummonChange?() } }
    @ObservationIgnored var onSummonChange: (() -> Void)?

    private init() {
        func read<T: Decodable>(_ key: String) -> T? { store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
        let store = UserDefaults.standard
        shortcut = read("shortcut") ?? .standard
        showsDockIcon = store.object(forKey: "showsDockIcon") as? Bool ?? true
        showsStatusItem = store.object(forKey: "showsStatusItem") as? Bool ?? true
        provider = store.string(forKey: "ai.provider").flatMap(AIProvider.init)
        baseURLs = store.dictionary(forKey: "ai.baseURLs") as? [String: String] ?? [:]
        models = store.dictionary(forKey: "ai.models") as? [String: String] ?? [:]
        organize = read("ai.organize") ?? .init()
        commandPaths = store.dictionary(forKey: "ai.commandPaths") as? [String: String] ?? [:]
        englishInput = store.object(forKey: "englishInput") as? Bool ?? true
        onboarded = store.bool(forKey: "onboarded")
        largeIcons = store.bool(forKey: "largeIcons")
        showsRecent = store.bool(forKey: "showsRecent")
        hotCorner = store.string(forKey: "hotCorner").flatMap(HotCorner.init) ?? .off
        usesF4 = store.bool(forKey: "usesF4")
    }

    private func save(_ value: some Encodable, _ key: String) { store.set(try? JSONEncoder().encode(value), forKey: key) }

    func baseURL(_ p: AIProvider) -> String { baseURLs[p.rawValue] ?? p.defaultBaseURL }
    func model(_ p: AIProvider) -> String { models[p.rawValue] ?? p.defaultModel }

    var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    func setLaunchesAtLogin(_ on: Bool) throws { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
}
