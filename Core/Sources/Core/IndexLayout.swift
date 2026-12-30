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

    /// 记住每个分类放在哪一栏。装删应用时尽量不换位置，这套界面靠位置记忆找东西
    public struct Plan: Codable, Sendable, Equatable {
        public struct Slot: Codable, Sendable, Equatable { public var id: String; public var size: Int }
        public var columns: [[Slot]]
        public var rowHeight: CGFloat
    }
    public var plan: Plan {
        Plan(columns: columns.map { $0.map { .init(id: $0.categoryID, size: $0.range.count) } }, rowHeight: rowHeight)
    }

    public static let headerHeight: CGFloat = 44
    public static let sectionGap: CGFloat = 22
    public static let columnGap: CGFloat = 20
    static let minColumnWidth: CGFloat = 170

    public static func make(sections: [(id: String, count: Int)], width: CGFloat, height: CGFloat, large: Bool = false, previous: Plan? = nil) -> IndexLayout {
        let minWidth = large ? minColumnWidth + 20 : minColumnWidth
        let maxColumns = max(1, Int((width + columnGap) / (minWidth + columnGap)))
        let rows: [CGFloat] = large ? [36, 33, 31] : [29, 27, 25]
        let scrollRow: CGFloat = large ? 33 : 27
        func finish(_ columns: [[Block]], _ row: CGFloat, _ scrolls: Bool) -> IndexLayout {
            let n = CGFloat(max(columns.count, min(maxColumns, 5)))
            return IndexLayout(columns: columns, rowHeight: row, columnWidth: ((width - (n - 1) * columnGap) / n).rounded(.down), scrolls: scrolls)
        }
        if let previous, previous.columns.count <= maxColumns {
            // 先找一档行高让所有分类原地不动；换行高不会挪位置
            for row in rows {
                if let c = reuse(previous, sections, height, row, maxColumns, mayMove: false) { return finish(c, row, false) }
            }
            // 有一栏放不下了：只挪超出的那部分，别的栏不动
            for row in rows {
                if let c = reuse(previous, sections, height, row, maxColumns, mayMove: true) { return finish(c, row, false) }
            }
            if !fits(sections, maxColumns, height, rows), let c = reuse(previous, sections, nil, scrollRow, maxColumns, mayMove: false) {
                return finish(c, scrollRow, true)
            }
        }
        // 重新排时每栏先留两行空位，装一个新应用不至于马上挪位置
        for row in rows {
            if let c = firstFit(sections, maxColumns, height, row, stacking: height - 2 * row) { return finish(c, row, false) }
        }
        for row in rows {
            if let c = firstFit(sections, maxColumns, height, row) { return finish(c, row, false) }
        }
        if let c = flow(sections, maxColumns, height, rows[2]) { return finish(c, rows[2], false) }
        // 实在放不下就滚动：每个分类放进当前最短的一栏
        var columns = Array(repeating: [Block](), count: maxColumns)
        var heights = Array(repeating: CGFloat(0), count: maxColumns)
        for s in sections {
            let i = heights.indices.min { heights[$0] < heights[$1] }!
            columns[i].append(Block(categoryID: s.id, range: 0..<s.count, showsTitle: true))
            heights[i] += headerHeight + CGFloat(s.count) * scrollRow + sectionGap
        }
        return finish(columns, scrollRow, true)
    }

    private static func fits(_ sections: [(id: String, count: Int)], _ maxColumns: Int, _ height: CGFloat, _ rows: [CGFloat]) -> Bool {
        rows.contains { firstFit(sections, maxColumns, height, $0) != nil } || flow(sections, maxColumns, height, rows[2]) != nil
    }

    private static func columnHeight(_ blocks: [Block], _ row: CGFloat) -> CGFloat {
        blocks.reduce(0) { $0 + headerHeight + CGFloat($1.range.count) * row } + CGFloat(max(0, blocks.count - 1)) * sectionGap
    }

    /// 按记住的分栏摆放。分类有增减时返回 nil。mayMove 时把超高那一栏的尾部挪到有空位的栏或新栏
    private static func reuse(_ plan: Plan, _ sections: [(id: String, count: Int)], _ height: CGFloat?, _ row: CGFloat,
                              _ maxColumns: Int, mayMove: Bool) -> [[Block]]? {
        let slots = plan.columns.flatMap(\.self)
        let counts = Dictionary(sections.map { ($0.id, $0.count) }, uniquingKeysWith: { a, _ in a })
        guard Set(slots.map(\.id)) == Set(counts.keys) else { return nil }
        var remainingParts = Dictionary(slots.map { ($0.id, 1) }, uniquingKeysWith: +)
        var taken: [String: Int] = [:], placed: Set<String> = []
        var columns: [[Block]] = []
        for column in plan.columns {
            var blocks: [Block] = []
            for slot in column {
                let start = taken[slot.id, default: 0], total = counts[slot.id]!
                remainingParts[slot.id]! -= 1
                // 拆成几段的分类：前面几段保持原长度，最后一段收下余数；变少后用不上的段直接去掉
                let n = remainingParts[slot.id] == 0 ? total - start : min(slot.size, total - start)
                if n <= 0, placed.contains(slot.id) { continue }
                blocks.append(Block(categoryID: slot.id, range: start..<(start + max(0, n)), showsTitle: start == 0))
                taken[slot.id] = start + max(0, n)
                placed.insert(slot.id)
            }
            if !blocks.isEmpty { columns.append(blocks) }
        }
        guard let height else { return columns }
        var i = 0
        while i < columns.count {
            while columnHeight(columns[i], row) > height {
                guard mayMove, let last = columns[i].last else { return nil }
                // 整个分类能放进别的栏就整个挪，不然把尾巴拆出去
                var moved = last
                let others = Array(columns[i].dropLast())
                let room = Int((height - columnHeight(others, row) - headerHeight - (others.isEmpty ? 0 : sectionGap)) / row)
                if others.isEmpty || room >= 3 {
                    let keep = min(room, last.range.count - 3)
                    guard keep > 0 else { return nil }
                    let cut = last.range.lowerBound + keep
                    columns[i][columns[i].count - 1] = Block(categoryID: last.categoryID, range: last.range.lowerBound..<cut, showsTitle: last.showsTitle)
                    moved = Block(categoryID: last.categoryID, range: cut..<last.range.upperBound, showsTitle: false)
                } else {
                    columns[i].removeLast()
                }
                // 优先放右边紧挨着的栏
                let order = Array((i + 1)..<columns.count) + Array(0..<i)
                if let t = order.first(where: { columnHeight(columns[$0] + [moved], row) <= height }) {
                    columns[t].append(moved)
                } else if columns.count < maxColumns, columnHeight([moved], row) <= height {
                    columns.append([moved])
                } else {
                    return nil
                }
            }
            i += 1
        }
        return columns
    }

    private static func firstFit(_ sections: [(id: String, count: Int)], _ maxColumns: Int, _ height: CGFloat, _ row: CGFloat,
                                 stacking: CGFloat? = nil) -> [[Block]]? {
        // stacking 只限制几个分类能不能叠在一栏；要不要拆开一个分类仍按整个高度算
        let stacking = stacking ?? height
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
            if let i = used.indices.first(where: { used[$0] + sectionGap + need <= stacking }) {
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
            // 空分类只有标题，也要占个位置，不然没法往里拖
            if s.count == 0 {
                var lead = used == 0 ? headerHeight : sectionGap + headerHeight
                if used + lead > height, used > 0 { columns.append([]); used = 0; lead = headerHeight }
                columns[columns.count - 1].append(Block(categoryID: s.id, range: 0..<0, showsTitle: true))
                used += lead
                continue
            }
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
