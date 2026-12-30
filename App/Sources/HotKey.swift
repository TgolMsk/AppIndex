import Carbon.HIToolbox
import AppKit

/// 全局快捷键。用系统的热键接口，不需要辅助功能权限
final class HotKey {
    static let shared = HotKey()
    var action: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    @discardableResult func register(_ s: Shortcut) -> Bool {
        unregister()
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                MainActor.assumeIsolated { HotKey.shared.action?() }
                return noErr
            }, 1, &type, nil, &handler)
        }
        return RegisterEventHotKey(s.keyCode, s.modifiers, EventHotKeyID(signature: 0x41494458, id: 1), GetApplicationEventTarget(), 0, &ref) == noErr
    }
    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}
