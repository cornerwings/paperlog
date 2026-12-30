import Foundation

/// Turns one bibliography entry into structured fields. Deliberately conservative: when unsure,
/// a field stays nil and the full printed entry is shown instead.
public enum ReferenceParser {
    public static func parse(key: String, text: String, location: PageRect) -> ReferenceEntry {
        var entry = ReferenceEntry(key: key, text: text, location: location)
        entry.arxivID = TextTools.firstMatch(#"(?:arXiv:?\s*|abs/)(\d{4}\.\d{4,5})"#, in: text, options: .caseInsensitive)?[1]
        entry.doi = TextTools.firstMatch(#"\b(10\.\d{4,9}/[^\s,;]+)"#, in: text)?[1]?
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,;)"))
        if let u = TextTools.firstMatch(#"https?://[^\s,;>]+"#, in: text)?[0] {
            entry.url = URL(string: u.trimmingCharacters(in: CharacterSet(charactersIn: ".)")))
        }
        let years = TextTools.matches(#"(?<![\d.:/-])(19[3-9]\d|20[0-4]\d)[a-z]?(?![\d/])"#, in: text)
        if let y = years.last { entry.year = Int((text as NSString).substring(with: y.range(at: 1))) }
        (entry.authors, entry.title) = authorsAndTitle(text)
        return entry
    }

    static func authorsAndTitle(_ text: String) -> (String?, String?) {
        // Quoted titles are unambiguous.
        if let q = TextTools.firstMatch(#"^(.*?)[“"]([^”"]{8,})[”"]|^(.*?)(?:‘‘|``)(.{8,}?)(?:’’|'')"#, in: text) {
            let title = (q[2] ?? q[4])?.trimmingCharacters(in: CharacterSet(charactersIn: ",. "))
            return (clean(q[1] ?? q[3]), title)
        }
        let parts = segments(text)
        guard parts.count > 1 else { return (nil, parts.first.flatMap(plausibleTitle)) }
        // "Adya, A., et al. 2002. Farsite: ..."
        if let y = parts.prefix(4).firstIndex(where: { TextTools.firstMatch(#"^\(?(19|20)\d\d[a-z]?\)?$"#, in: $0) != nil }),
           y > 0, y + 1 < parts.count {
            return (clean(parts[..<y].joined(separator: ". ")), plausibleTitle(parts[y + 1]))
        }
        if let m = TextTools.firstMatch(#"^(.*[^\d])((?:19|20)\d\d[a-z]?)$"#, in: parts[0]), m[1] != nil {
            return (clean(m[1]), plausibleTitle(parts[1]))
        }
        return (clean(parts[0]), plausibleTitle(parts[1]))
    }

    /// Splits on sentence-ending periods, leaving initials and abbreviations intact.
    static func segments(_ text: String) -> [String] {
        var out: [String] = [], start = text.startIndex
        for i in text.indices where text[i] == "." || text[i] == "?" {
            let next = text.index(after: i)
            guard next == text.endIndex || text[next].isWhitespace else { continue }
            let word = text[start..<i].split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "-" || $0 == "," }).last ?? ""
            let isInitial = word.count == 1 && word.first!.isUppercase
            let abbreviations = ["al", "Jr", "Proc", "vol", "Vol", "no", "No", "pp", "Conf", "Symp", "Int", "J", "Trans", "Th", "Ph", "Yu", "Inc", "eds", "Eds", "ed"]
            if isInitial || (abbreviations.contains(String(word)) && word != "al") {
                // "Schwartz, J.T. Relativity in ..." — an initial ends the authors when a title-like
                // run of words follows rather than another name.
                guard isInitial, out.isEmpty, next < text.endIndex, startsTitle(text[next...]) else { continue }
            }
            let segment = text[start..<i].trimmingCharacters(in: .whitespaces)
            if !segment.isEmpty { out.append(segment) }
            start = next
        }
        let tail = text[start...].trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { out.append(tail) }
        return out
    }

    private static func startsTitle(_ rest: Substring) -> Bool {
        let words = rest.split(separator: " ").prefix(4).map(String.init)
        // "Lamport, L. Time, clocks, and": a comma followed by lowercase is prose, not a name.
        if words.count >= 2, words[0].count > 2, words[0].first?.isUppercase == true, words[1].first?.isLowercase == true,
           !["and", "et", "von", "van", "de"].contains(words[1]) { return true }
        guard words.count >= 3, !words[0].hasSuffix(","), !words[0].hasSuffix(".") else { return false }
        if ["and", "AND", "And", "&", "et", "ET", "von", "van", "de", "der", "Jr.", "eds.", "(eds.)"].contains(words[0]) { return false }
        if words[0] == words[0].uppercased(), words[0].count > 3, words[0].contains(where: \.isLetter),
           words[1].hasSuffix(",") || words[1].hasSuffix(".") { return false }
        // "J. T. Schwartz, and" is still names: a comma right after the first or second word.
        if words[1].hasSuffix(","), words[1].first?.isUppercase == true, words[0].count <= 3 { return false }
        if ["and", "et", "AND"].contains(words[1]), words[0].first?.isUppercase == true,
           words[2].first?.isUppercase == true { return false }
        return words[0].first?.isUppercase == true || words[0].first?.isNumber == true
    }

    private static func plausibleTitle(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;“”\""))
        return t.count >= 6 && t.contains(where: \.isLetter) ? t : nil
    }

    private static func clean(_ s: String?) -> String? {
        let t = (s ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:("))
        return t.count > 2 ? t : nil
    }
}
