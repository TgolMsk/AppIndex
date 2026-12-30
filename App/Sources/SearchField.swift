import AppKit
import SwiftUI

/// 搜索框。用 AppKit 写，才能在输入法组字时就开始搜，并接管方向键
struct SearchField: NSViewRepresentable {
    let model: PanelModel

    func makeNSView(context: Context) -> Field {
        let f = Field()
        f.delegate = context.coordinator
        f.isBordered = false; f.drawsBackground = false; f.focusRingType = .none
        f.usesSingleLineMode = true; f.cell?.isScrollable = true; f.cell?.wraps = false
        f.font = .systemFont(ofSize: 36, weight: .semibold)
        f.textColor = NSColor(Theme.ink)
        f.placeholderAttributedString = NSAttributedString(string: "名称、拼音或首字母", attributes: [
            .font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor(Theme.faint), .baselineOffset: 1])
        f.setAccessibilityLabel("搜索应用")
        return f
    }
    func updateNSView(_ f: Field, context: Context) {
        let query = model.query
        // 正在输入时由编辑器说了算，只有清空需要同步过去
        if query.isEmpty || f.currentEditor() == nil, f.stringValue != query { f.stringValue = query }
    }
    func makeCoordinator() -> Coordinator { Coordinator(model) }

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(focus), name: NSWindow.didBecomeKeyNotification, object: window)
            if window.isKeyWindow { focus() }
        }
        @objc private func focus() {
            window?.makeFirstResponder(self)
            guard let editor = currentEditor() as? NSTextView else { return }
            editor.insertionPointColor = NSColor(Theme.red)
            // 拼音输入法下第一个回车只是上屏字母。名称本来就支持拼音搜索，这里临时切到英文，关掉面板自动还原
            editor.inputContext?.allowedInputSourceLocales = Preferences.shared.englishInput ? [NSAllRomanInputSourcesLocaleIdentifier] : nil
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let model: PanelModel
        init(_ model: PanelModel) { self.model = model }

        func controlTextDidChange(_ note: Notification) {
            guard let f = note.object as? NSTextField else { return }
            // 组字中的拼音也在编辑器里，直接拿来搜
            model.query = (f.currentEditor()?.string ?? f.stringValue).trimmingCharacters(in: .whitespaces)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
            switch s {
            case #selector(NSResponder.moveUp(_:)): model.step(dx: 0, dy: -1)
            case #selector(NSResponder.moveDown(_:)): model.step(dx: 0, dy: 1)
            case #selector(NSResponder.moveLeft(_:)): return model.step(dx: -1, dy: 0)
            case #selector(NSResponder.moveRight(_:)): return model.step(dx: 1, dy: 0)
            case #selector(NSResponder.insertTab(_:)): model.tab(1)
            case #selector(NSResponder.insertBacktab(_:)): model.tab(-1)
            case #selector(NSResponder.insertNewline(_:)): model.openSelection()
            case #selector(NSResponder.cancelOperation(_:)): model.escape()
            default: return false
            }
            return true
        }
    }
}
