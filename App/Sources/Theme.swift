import SwiftUI

enum Theme {
    static let paper = dynamic(0xF7F8F8, 0x1B1C1D)
    static let ink = dynamic(0x111111, 0xF1F1EF)
    static let faint = dynamic(0x6A6F75, 0x9A9FA5)
    static let hover = dynamic(0xE6E8E9, 0x2C2E30)
    static let red = dynamic(0xD7301C, 0xD7301C)
    static let mark = dynamic(0xFFE066, 0x6B5600)

    private static func dynamic(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
}
