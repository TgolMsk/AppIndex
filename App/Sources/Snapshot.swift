#if DEBUG
import AppKit
import Core
import SwiftUI

/// 开发用：不弹窗口，把界面画成图片，或测一遍打开耗时
enum Snapshot {
    /// 从零读缓存、排版、画出整个界面要多久
    private static func measure(_ ai: AIController) {
        func ms(_ d: Duration) -> String { String(format: "%.1f ms", d / .milliseconds(1)) }
        let clock = ContinuousClock()
        for round in 1...3 {
            let library = Library()
            let load = clock.measure { library.load() }
            let model = PanelModel(library: library, ai: ai)
            let draw = clock.measure {
                let view = NSHostingView(rootView: IndexView(model: model))
                view.frame.size = model.size
                let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                view.cacheDisplay(in: view.bounds, to: view.bitmapImageRepForCachingDisplay(in: view.bounds)!)
            }
            let search = clock.measure { model.query = "wx" }
            print("第 \(round) 次：读缓存 \(ms(load))（\(library.icons.count) 个图标），排版和绘制 \(ms(draw))，搜索 \(ms(search))")
        }
        exit(0)
    }

    static func runIfRequested(library: Library, ai: AIController, settings: SettingsController) -> Bool {
        let d = UserDefaults.standard
        guard let out = d.string(forKey: "snapshot") else { return false }
        let scene = d.string(forKey: "scene") ?? "main"
        if scene == "measure" { measure(ai); return true }
        Task {
            while library.apps.isEmpty || library.firstRunProgress != nil || library.icons.count < library.apps.count { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .seconds(1))
            let model = PanelModel(library: library, ai: ai)
            model.size = CGSize(width: d.object(forKey: "w") as? Double ?? Double(d.string(forKey: "w") ?? "") ?? 1400, height: Double(d.string(forKey: "h") ?? "") ?? 860)
            let organizer = Organizer(apps: library.apps, state: library.state, options: .init(redesign: d.bool(forKey: "redesign")))
            var view: NSView
            switch scene {
            case "prompt":
                try? (organizer.systemPrompt + "\n\n=====\n\n" + organizer.userPrompt).write(toFile: out, atomically: true, encoding: .utf8)
                exit(0)
            case "settings-general", "settings-categories", "settings-ai":
                settings.model.tab = scene.hasSuffix("ai") ? .ai : scene.hasSuffix("general") ? .general : .categories
                view = NSHostingView(rootView: settings.view)
                view.frame.size = CGSize(width: 580, height: 640)
            default:
                if let q = d.string(forKey: "query") { model.query = q }
                if scene == "preview", let reply = d.string(forKey: "reply").flatMap({ try? String(contentsOfFile: $0, encoding: .utf8) }) {
                    do { ai.setPhase(.preview(try organizer.proposal(from: reply))) } catch { print(error.localizedDescription) }
                }
                if scene == "live" || scene == "live-apply" || scene == "notice" {
                    // 走完整流程：真的发请求，等结果
                    ai.start()
                    while case .running = ai.phase { try? await Task.sleep(for: .milliseconds(50)) }
                    if scene == "live-apply" { ai.apply() }
                }
                if scene == "preview" || scene == "live" { model.reviewing = true }
                if scene == "running" { ai.setPhase(.running(count: 139, since: .now)) }
                if scene == "failed" { ai.setPhase(.failed("密钥不对，或没有权限（401）")) }
                if scene == "select" { model.step(dx: 0, dy: 1); model.step(dx: 0, dy: 1) }
                view = NSHostingView(rootView: IndexView(model: model))
                view.frame.size = model.size
            }
            let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: d.bool(forKey: "dark") ? .darkAqua : .aqua)
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(600))
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2), bitsPerSample: 8,
                                       samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            exit(0)
        }
        return true
    }
}
#endif
