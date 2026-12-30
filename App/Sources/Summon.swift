import AppKit
import ApplicationServices

/// 把鼠标推到屏幕的某个角呼出索引
enum HotCorner: String, CaseIterable, Identifiable {
    case off, topLeft, topRight, bottomLeft, bottomRight
    var id: String { rawValue }
    var title: String {
        switch self { case .off: "关闭"; case .topLeft: "左上角"; case .topRight: "右上角"; case .bottomLeft: "左下角"; case .bottomRight: "右下角" }
    }
    /// 这个角在屏幕上的坐标
    func point(in f: CGRect) -> CGPoint? {
        switch self {
        case .off: nil
        case .topLeft: CGPoint(x: f.minX, y: f.maxY)
        case .topRight: CGPoint(x: f.maxX, y: f.maxY)
        case .bottomLeft: CGPoint(x: f.minX, y: f.minY)
        case .bottomRight: CGPoint(x: f.maxX, y: f.minY)
        }
    }
}

final class CornerWatcher {
    var action: () -> Void = {}
    private var corner = HotCorner.off
    private var monitors: [Any] = []
    private var pending: Task<Void, Never>?
    /// 触发后要先离开这个角才能再次触发
    private var armed = true

    func start(_ corner: HotCorner) {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []; pending?.cancel(); pending = nil; armed = true
        self.corner = corner
        guard corner != .off else { return }
        // 监听鼠标移动不需要任何权限；自己在前台时要用本地监听
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in MainActor.assumeIsolated { self?.moved() } }) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] e in MainActor.assumeIsolated { self?.moved() }; return e }) { monitors.append(local) }
    }

    private func distance() -> CGFloat {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.compactMap { corner.point(in: $0.frame) }
            .map { max(abs($0.x - mouse.x), abs($0.y - mouse.y)) }.min() ?? .infinity
    }

    private func moved() {
        let d = distance()
        if d > 24 { armed = true }
        guard d <= 3 else { pending?.cancel(); pending = nil; return }
        guard armed, pending == nil else { return }
        pending = Task { [weak self] in
            // 停一下才算，免得鼠标路过就弹出来
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, !Task.isCancelled else { return }
            pending = nil
            guard distance() <= 3, NSEvent.pressedMouseButtons == 0 else { return }
            armed = false
            action()
        }
    }
}

/// 接管键盘上的 F4（启动台 / 聚焦）键。系统把这个键直接交给启动台，只有事件截取能拦到，需要辅助功能权限
final class F4Key {
    static let shared = F4Key()
    var action: () -> Void = {}
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var guardTimer: Timer?
    static let codes: Set<Int64> = [131, 177]

    static var trusted: Bool { AXIsProcessTrusted() }
    var active: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) && Self.trusted } ?? false }

    /// 弹出系统的授权提示
    static func askPermission() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    func set(_ on: Bool) {
        guardTimer?.invalidate(); guardTimer = nil
        guard on else { remove(); return }
        check()
        // 权限可能稍后才给，也可能随时被收回。收回后截取必须立刻拆掉，否则可能拖住全机键盘
        // 用 common 模式，弹窗和菜单开着时也照查
        let timer = Timer(timeInterval: 1.5, repeats: true) { _ in MainActor.assumeIsolated { F4Key.shared.check() } }
        RunLoop.main.add(timer, forMode: .common)
        guardTimer = timer
    }

    private func check() {
        if !Self.trusted { remove() } else if tap == nil { install() } else { enable() }
    }

    private func install() {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, _ in
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let swallow = MainActor.assumeIsolated { () -> Bool in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    F4Key.shared.check()
                    return false
                }
                guard F4Key.codes.contains(code) else { return false }
                if type == .keyDown, !repeated { DispatchQueue.main.async { F4Key.shared.action() } }
                return true
            }
            return swallow ? nil : Unmanaged.passUnretained(event)
        }, userInfo: nil) else { return }
        tap = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func enable() { if let tap, !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) } }

    private func remove() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        tap = nil; source = nil
    }
}
