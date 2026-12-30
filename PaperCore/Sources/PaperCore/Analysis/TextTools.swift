import Foundation

enum TextTools {
    private static let ligatures = [("\u{00AD}", ""), ("ﬀ", "ff"), ("ﬁ", "fi"), ("ﬂ", "fl"), ("ﬃ", "ffi"), ("ﬄ", "ffl")]

    static func collapse(_ s: String) -> String {
        ligatures.reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Joins printed lines into prose, undoing end-of-line hyphenation.
    static func join(_ lines: [String]) -> String {
        var out = ""
        for raw in lines {
            let line = collapse(raw)
            guard !line.isEmpty else { continue }
            if out.isEmpty { out = line; continue }
            if out.hasSuffix("-"), let next = line.first, next.isLowercase,
               out.dropLast().last?.isLetter == true {
                out.removeLast()
                out += line
            } else if out.hasSuffix("/") {
                out += line
            } else {
                out += " " + line
            }
        }
        return out
    }

    static func normalizedWords(_ s: String) -> [String] {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Token overlap (Dice) in 0...1.
    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Set(normalizedWords(a)), y = Set(normalizedWords(b))
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        return 2 * Double(x.intersection(y).count) / Double(x.count + y.count)
    }

    static func matches(_ pattern: String, in s: String, options: NSRegularExpression.Options = []) -> [NSTextCheckingResult] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        return re.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length))
    }

    static func firstMatch(_ pattern: String, in s: String, options: NSRegularExpression.Options = []) -> [String?]? {
        guard let m = matches(pattern, in: s, options: options).first else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : (s as NSString).substring(with: r)
        }
    }

    /// "RELATED WORK" → "Related Work". Leaves mixed-case titles and short acronyms alone.
    static func headingCase(_ s: String) -> String {
        guard s.filter(\.isLetter).count > 4, s.filter(\.isLetter).allSatisfy(\.isUppercase) else { return s }
        let small: Set = ["and", "or", "of", "the", "in", "on", "a", "an", "to", "for", "with", "by", "at", "from"]
        return s.lowercased().split(separator: " ").enumerated().map { i, w in
            i > 0 && small.contains(String(w)) ? String(w) : w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    /// The sentence(s) around a range, for showing why something was cited.
    static func sentence(around range: NSRange, in ns: NSString, reach: Int = 420) -> String {
        let start = max(0, range.location - reach), end = min(ns.length, NSMaxRange(range) + reach)
        let window = ns.substring(with: NSRange(location: start, length: end - start))
        let text = window as NSString
        let target = range.location - start
        var lower = start == 0 ? 0 : min(target, 120), upper = text.length
        // A sentence boundary: terminal punctuation, whitespace, then a capital or bracketless start.
        for m in matches(#"(?<![A-Z]|al|cf|e\.g|i\.e|etc|vs|Fig|Sec|Eq)[.?!][”"’')]?\s+(?=[A-Z“"‘(])"#, in: window) {
            let e = NSMaxRange(m.range)
            if e <= target { lower = e } else if m.range.location >= target + range.length { upper = m.range.location + 1; break }
        }
        let raw = text.substring(with: NSRange(location: lower, length: max(0, upper - lower)))
        return join(raw.components(separatedBy: .newlines))
    }
}
