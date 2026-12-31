import CoreGraphics
import Foundation

/// Finds and splits the reference list.
enum Bibliography {
    struct Result {
        var entries: [ReferenceEntry] = []
        var range: Range<Int>?
        var heading: PageLine?
    }

    private enum Style { case bracket, dotted, authorYear }

    static func extract(_ lines: [PageLine]) -> Result {
        guard let start = lines.lastIndex(where: { line in
            let t = TextTools.collapse(line.text).lowercased()
            return TextTools.firstMatch(#"^(\d{1,2}\.?\s+)?(references?|bibliography|literature cited|references and notes)[.:]?$"#, in: t) != nil
        }) else { return Result() }

        let candidates = Array(lines[(start + 1)...])
        guard let style = style(of: candidates) else { return Result(heading: lines[start]) }
        let edges = Blocks.leftEdges(candidates)

        var groups: [(key: String, lines: [PageLine])] = []
        var end = lines.count, expected = 1
        for (offset, line) in candidates.enumerated() {
            let text = TextTools.collapse(line.text)
            if isEndOfList(text, line: line, entrySize: candidates[0].fontSize), groups.count > 2 { end = start + 1 + offset; break }
            var started: (String, String)?
            switch style {
            case .bracket:
                if let m = TextTools.firstMatch(#"^\[\s*([A-Za-z0-9+*’'-]{1,12})\s*\]\s*(.*)$"#, in: text) { started = (m[1]!, m[2] ?? "") }
            case .dotted:
                // Numbers must run in order; "10, 12 (Dec 1967)" inside an entry is not a label.
                if let m = TextTools.firstMatch(#"^(\d{1,3})\s*[.)]\s*(.*)$"#, in: text), let n = Int(m[1]!), n == expected || (n == expected + 1) {
                    started = (m[1]!, m[2] ?? ""); expected = n + 1
                }
            case .authorYear:
                let edge = edges[Blocks.Column(page: line.page, index: line.column)] ?? line.rect.minX
                if line.rect.minX < edge + 4, text.first?.isUppercase == true { started = ("", text) }
            }
            if let (key, rest) = started {
                var first = line; first.text = rest
                groups.append((key, [first]))
            } else if !groups.isEmpty {
                groups[groups.count - 1].lines.append(line)
            }
        }

        var seen = Set<String>()
        let entries: [ReferenceEntry] = groups.compactMap { group in
            let text = TextTools.join(group.lines.map(\.text))
            guard text.count > 8, let first = group.lines.first else { return nil }
            let rects = group.lines.filter { $0.page == first.page && $0.column == first.column }.map(\.rect)
            let location = PageRect(page: first.page, rect: rects.dropFirst().reduce(rects[0]) { $0.union($1) })
            var entry = ReferenceParser.parse(key: group.key, text: text, location: location)
            if style == .authorYear {
                let name = letters(surname(entry.authors ?? text))
                guard !name.isEmpty else { return nil }
                guard let year = entry.year else {
                    // Undated work can still be reached by the PDF's links.
                    entry.key = ([name] + "abcdefghijklmnopqrstuvwxyz".map { name + "-" + String($0) }).first { !seen.contains($0) } ?? name
                    return seen.insert(entry.key).inserted ? entry : nil
                }
                let stem = name + String(year), printed = TextTools.firstMatch("(?<![\\d.])\(year)([a-z])\\b", in: text)?[1]
                // "2020a" keeps its letter. Works that share a name and year get one so neither is lost.
                entry.key = ([stem + (printed ?? "")] + "abcdefghijklmnopqrstuvwxyz".map { stem + String($0) }).first { !seen.contains($0) } ?? stem
            }
            return seen.insert(entry.key).inserted ? entry : nil
        }
        return Result(entries: entries, range: start..<end, heading: lines[start])
    }

    /// Accents some PDFs print as separate characters, as in "Rockt¨ aschel".
    static let accents = "¨´`ˆ˜ˇ˚¸˝"

    static func letters(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter(\.isLetter)
    }

    /// The first author's surname, from "Lamport, L.", "Duchi, John", "Brown TB" or "Jacob Devlin".
    static func surname(_ authors: String) -> String {
        let text = authors.replacingOccurrences(of: "\\s?[\(accents)]\\s?(?=\\p{L})", with: "", options: .regularExpression)
        guard let m = TextTools.firstMatch(#"^(.+?)(?:(,)\s*|\s+(?:and|&|et)\s|\s*[(\d]|$)([^,]*)"#, in: text), let first = m[1] else { return "" }
        var words = first.split(separator: " ").map(String.init)
        while words.count > 1, ["Jr", "Jr.", "Sr.", "II", "III"].contains(words.last!) { words.removeLast() }
        let isInitials = { (s: String) in TextTools.firstMatch(#"^(\p{Lu}\.?[\s-]?){1,4}$"#, in: s) != nil }
        if words.count > 1, isInitials(words.last!), !isInitials(words[0]), m[2] == nil || !isInitials(m[3] ?? "") { words.removeLast() }
        return words.last ?? ""
    }

    private static func isEndOfList(_ text: String, line: PageLine, entrySize: CGFloat) -> Bool {
        if TextTools.firstMatch(#"^(received|appendix|attention visualizations|notes)\b.{0,60}$"#, in: text, options: .caseInsensitive) != nil { return true }
        return (line.isBold || line.fontSize > entrySize + 0.9) && TextTools.firstMatch(#"^([A-Z]|Appendix.*)\.?\s+[A-Z][A-Za-z]+"#, in: text) != nil && text.count < 60
    }

    private static func style(of lines: [PageLine]) -> Style? {
        let texts = lines.prefix(120).map { TextTools.collapse($0.text) }
        let bracket = texts.filter { TextTools.firstMatch(#"^\[\s*[A-Za-z0-9+*’'-]{1,12}\s*\]"#, in: $0) != nil }.count
        let dotted = texts.filter { TextTools.firstMatch(#"^\d{1,3}\s*[.)]\s*\D"#, in: $0) != nil }.count
        if bracket >= 2, bracket >= dotted { return .bracket }
        if dotted >= 2 { return .dotted }
        return texts.count > 3 ? .authorYear : nil
    }
}
