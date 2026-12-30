import Foundation

public struct SearchHit: Sendable, Equatable {
    public var score: Int
    /// 命中的字在名称里的位置，用来加粗
    public var matched: Set<Int>
}

/// 预先算好拼音的名称。支持中文、全拼、首字母、混拼和英文单词首字母
public struct SearchName: Sendable {
    struct Unit: Sendable { var char: Character; var syllables: [String]; var wordStart: Bool; var isSpace: Bool }
    let units: [Unit]

    public init(_ text: String) {
        var units: [Unit] = []
        var previous: Character = " "
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            let lower = Character(ch.lowercased().first.map(String.init) ?? String(ch))
            let han = ch.unicodeScalars.first.map { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) } ?? false
            let boundary = !previous.isLetter && !previous.isNumber
            let camel = ch.isUppercase && (previous.isLowercase || (i + 1 < chars.count && chars[i + 1].isLowercase))
            units.append(Unit(char: lower, syllables: han ? Self.pinyin(ch) : [],
                              wordStart: han || boundary || camel, isSpace: !ch.isLetter && !ch.isNumber))
            previous = ch
        }
        self.units = units
    }

    static let polyphones: [Character: [String]] = [
        "乐": ["yue", "le"], "行": ["xing", "hang"], "重": ["chong", "zhong"], "长": ["chang", "zhang"],
        "调": ["diao", "tiao"], "会": ["hui", "kuai"], "藏": ["cang", "zang"], "传": ["chuan", "zhuan"],
        "曲": ["qu"], "便": ["bian", "pian"], "数": ["shu"], "盛": ["sheng", "cheng"],
    ]

    static func pinyin(_ ch: Character) -> [String] {
        if let p = polyphones[ch] { return p }
        let s = String(ch).applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false)?.lowercased() ?? ""
        return s.isEmpty ? [] : [s]
    }

    public func match(_ query: String) -> SearchHit? {
        // 输入法组字时会带空格或撇号，例如 w'x
        let q = Array(query.lowercased().filter { $0.isLetter || $0.isNumber })
        guard !q.isEmpty else { return nil }
        var best: SearchHit?
        for start in units.indices where !units[start].isSpace {
            guard let matched = walk(start, q[...], []) else { continue }
            var score = start == 0 ? 100 : units[start].wordStart ? 70 : 40
            if start == 0, matched.count == units.count { score += 20 }
            score -= min(units.count, 20) / 2
            if best == nil || score > best!.score { best = SearchHit(score: score, matched: Set(matched)) }
        }
        return best
    }

    private func walk(_ index: Int, _ q: ArraySlice<Character>, _ matched: [Int]) -> [Int]? {
        guard let first = q.first else { return matched }
        guard index < units.count else { return nil }
        let unit = units[index]
        if unit.isSpace { return matched.isEmpty ? nil : walk(index + 1, q, matched) }
        let now = matched + [index]
        if unit.char == first {
            if let r = walk(index + 1, q.dropFirst(), now) { return r }
            // 英文单词首字母：vsc → Visual Studio Code
            if unit.wordStart, q.count > 1, let next = units.indices.first(where: { $0 > index && units[$0].wordStart && !units[$0].isSpace }) {
                if let r = walk(next, q.dropFirst(), now) { return r }
            }
        }
        for syllable in unit.syllables {
            let s = Array(syllable)
            var common = 0
            while common < s.count, common < q.count, s[common] == q[q.startIndex + common] { common += 1 }
            guard common > 0 else { continue }
            if common == q.count { return now }
            if common == s.count, let r = walk(index + 1, q.dropFirst(common), now) { return r }
            if let r = walk(index + 1, q.dropFirst(), now) { return r }
        }
        return nil
    }
}
