import Foundation

/// 把各个分类排进若干栏，尽量一屏放下
public struct IndexLayout: Sendable, Equatable {
    public struct Block: Sendable, Equatable {
        public var categoryID: String
        public var range: Range<Int>
        public var showsTitle: Bool
    }
    public var columns: [[Block]]
    public var rowHeight: CGFloat
    public var columnWidth: CGFloat
    public var scrolls: Bool

    public static let headerHeight: CGFloat = 44
    public static let sectionGap: CGFloat = 22
    public static let columnGap: CGFloat = 20
    static let minColumnWidth: CGFloat = 170

    public static func make(sections: [(id: String, count: Int)], width: CGFloat, height: CGFloat) -> IndexLayout {
        let maxColumns = max(1, Int((width + columnGap) / (minColumnWidth + columnGap)))
        func finish(_ columns: [[Block]], _ row: CGFloat, _ scrolls: Bool) -> IndexLayout {
            let n = CGFloat(max(columns.count, min(maxColumns, 5)))
            return IndexLayout(columns: columns, rowHeight: row, columnWidth: ((width - (n - 1) * columnGap) / n).rounded(.down), scrolls: scrolls)
        }
        for row in [29, 27, 25] as [CGFloat] {
            if let c = firstFit(sections, maxColumns, height, row) { return finish(c, row, false) }
        }
        if let c = flow(sections, maxColumns, height, 25) { return finish(c, 25, false) }
        // 实在放不下就滚动：每个分类放进当前最短的一栏
        let row: CGFloat = 27
        var columns = Array(repeating: [Block](), count: maxColumns)
        var heights = Array(repeating: CGFloat(0), count: maxColumns)
        for s in sections {
            let i = heights.indices.min { heights[$0] < heights[$1] }!
            columns[i].append(Block(categoryID: s.id, range: 0..<s.count, showsTitle: true))
            heights[i] += headerHeight + CGFloat(s.count) * row + sectionGap
        }
        return finish(columns, row, true)
    }

    private static func firstFit(_ sections: [(id: String, count: Int)], _ maxColumns: Int, _ height: CGFloat, _ row: CGFloat) -> [[Block]]? {
        let capacity = Int((height - headerHeight) / row)
        guard capacity > 0 else { return nil }
        var columns: [[Block]] = [], used: [CGFloat] = []
        for s in sections {
            let parts = max(1, Int((Double(s.count) / Double(capacity)).rounded(.up)))
            if parts > 1 {
                // 太长的分类平均拆到相邻几栏
                let chunk = Int((Double(s.count) / Double(parts)).rounded(.up))
                for p in 0..<parts {
                    let r = (p * chunk)..<min(s.count, (p + 1) * chunk)
                    columns.append([Block(categoryID: s.id, range: r, showsTitle: p == 0)])
                    // 拆开的栏不再混放别的分类
                    used.append(height)
                }
                continue
            }
            let need = headerHeight + CGFloat(s.count) * row
            if let i = used.indices.first(where: { used[$0] + sectionGap + need <= height }) {
                columns[i].append(Block(categoryID: s.id, range: 0..<s.count, showsTitle: true))
                used[i] += sectionGap + need
            } else {
                columns.append([Block(categoryID: s.id, range: 0..<s.count, showsTitle: true)])
                used.append(need)
            }
        }
        return columns.count <= maxColumns ? columns : nil
    }

    /// 像报纸一样顺着排，分类可以跨栏
    private static func flow(_ sections: [(id: String, count: Int)], _ maxColumns: Int, _ height: CGFloat, _ row: CGFloat) -> [[Block]]? {
        var columns: [[Block]] = [[]]
        var used: CGFloat = 0
        for s in sections {
            var start = 0
            while start < s.count {
                let lead = used == 0 ? headerHeight : sectionGap + headerHeight
                let room = Int((height - used - lead) / row)
                if room < min(3, s.count - start) {
                    guard used > 0 else { return nil }
                    columns.append([]); used = 0
                    continue
                }
                let end = min(s.count, start + room)
                columns[columns.count - 1].append(Block(categoryID: s.id, range: start..<end, showsTitle: start == 0))
                used += lead + CGFloat(end - start) * row
                start = end
            }
        }
        return columns.count <= maxColumns ? columns : nil
    }
}
