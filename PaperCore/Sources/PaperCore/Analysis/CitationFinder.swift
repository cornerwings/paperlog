import CoreGraphics
import Foundation
import PDFKit

/// Finds where the text cites the bibliography, so citations are tappable even in PDFs with no links.
enum CitationFinder {
    static func find(in document: PDFDocument, analysis: PaperAnalysis) -> [CitationMention] {
        guard !analysis.references.isEmpty else { return [] }
        let matcher = Matcher(analysis.references)
        let listStart = analysis.references.map(\.location).min { ($0.page, -$0.rect.maxY) < ($1.page, -$1.rect.maxY) }!
        var out: [CitationMention] = []

        for i in 0..<document.pageCount {
            guard let page = document.page(at: i), let string = page.string else { continue }
            let ns = string as NSString
            let links = analysis.links.compactMap { l -> (key: String, rect: CGRect)? in
                guard l.page == i, case .page(let p, let point) = l.target else { return nil }
                return entry(at: point, page: p, analysis).map { ($0.key, l.rect) }
            }
            for (range, cited) in matcher.matches(string) {
                guard let selection = page.selection(for: range) else { continue }
                let rects = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { $0.width > 0.5 && $0.height > 1 }
                guard let first = rects.first else { continue }
                // Labels inside the reference list itself are not citations.
                let inList = analysis.references.contains { r in
                    r.location.page == i && r.location.rect.insetBy(dx: -30, dy: -2).intersects(first)
                }
                if inList || (i > listStart.page && isListPage(i, analysis)) { continue }
                let block = analysis.blocks.first { $0.page == i && $0.rect.insetBy(dx: -2, dy: -2).contains(CGPoint(x: first.midX, y: first.midY)) }
                // When a name and year fit several works, the PDF's own link knows which.
                let sure = Set(links.filter { l in rects.contains { $0.contains(CGPoint(x: l.rect.midX, y: l.rect.midY)) } }.map(\.key))
                let keys = matcher.isAuthorYear && !sure.isDisjoint(with: cited) ? cited.filter(sure.contains) : cited
                out.append(CitationMention(id: out.count, keys: keys, page: i, rects: rects,
                                           context: context(range, ns, block), sectionID: block?.sectionID))
            }

            // The PDF's own links catch styles the text doesn't give away, such as superscripts.
            var linked: [(key: String, rects: [CGRect])] = []
            for link in links {
                guard !out.contains(where: { m in m.page == i && m.rects.contains { $0.insetBy(dx: -2, dy: 0).contains(CGPoint(x: link.rect.midX, y: link.rect.midY)) } }) else { continue }
                // "Devlin et al." and "2019" are often linked separately.
                if let last = linked.last, last.key == link.key, let r = last.rects.last, abs(r.midY - link.rect.midY) < 16 { linked[linked.count - 1].rects.append(link.rect) }
                else { linked.append((link.key, [link.rect])) }
            }
            for l in linked {
                let marker = page.selection(for: l.rects[0].insetBy(dx: 0, dy: 1))?.string.map(TextTools.collapse) ?? ""
                let block = analysis.blocks.first { $0.page == i && $0.rect.insetBy(dx: -2, dy: -2).contains(CGPoint(x: l.rects[0].midX, y: l.rects[0].midY)) }
                let found = (block?.text as NSString?)?.range(of: marker)
                let context = found.flatMap { $0.location == NSNotFound ? nil : TextTools.sentence(around: $0, in: block!.text as NSString) }
                out.append(CitationMention(id: out.count, keys: [l.key], page: i, rects: l.rects, context: context ?? "", sectionID: block?.sectionID))
            }
        }
        return out
    }

    /// The reference a link lands on. Links aim just above the entry's first line.
    static func entry(at p: CGPoint, page: Int, _ a: PaperAnalysis) -> ReferenceEntry? {
        let here = a.references.filter { $0.location.page == page && $0.location.rect.maxX > p.x && $0.location.rect.maxY < p.y + 5 && p.y - $0.location.rect.maxY < 16 }
        return here.min { ($0.location.rect.minX > p.x + 40 ? 1 : 0, -$0.location.rect.maxY) < ($1.location.rect.minX > p.x + 40 ? 1 : 0, -$1.location.rect.maxY) }
    }

    /// Prefers the reconstructed paragraph, which has headings and other columns already removed.
    private static func context(_ range: NSRange, _ page: NSString, _ block: TextBlock?) -> String {
        if let block, block.kind != .heading {
            let marker = TextTools.collapse(page.substring(with: range)), ns = block.text as NSString
            let found = ns.range(of: marker)
            if found.location != NSNotFound { return TextTools.sentence(around: found, in: ns) }
        }
        return TextTools.sentence(around: range, in: page)
    }

    private static func isListPage(_ page: Int, _ a: PaperAnalysis) -> Bool {
        a.references.filter { $0.location.page == page }.count > 12 && !a.blocks.contains { $0.page == page && $0.text.count > 200 }
    }

    static func bracketMatches(_ s: String, _ keys: Set<String>) -> [(NSRange, [String])] {
        let ns = s as NSString
        return TextTools.matches(#"\[([^\[\]]{1,90})\]"#, in: s).compactMap { m in
            // ACM classification codes look like citations: "D [4]: 3".
            let after = NSMaxRange(m.range)
            if after < ns.length, TextTools.firstMatch(#"^:\s*\d"#, in: ns.substring(with: NSRange(location: after, length: min(4, ns.length - after)))) != nil { return nil }
            let cited = expand(ns.substring(with: m.range(at: 1)), keys)
            return cited.isEmpty ? nil : (m.range, cited)
        }
    }

    /// "3, 5-7" → 3 5 6 7. Anything unrecognised rejects the whole bracket, so "[0, 1]" or "[i]" stays maths.
    static func expand(_ inner: String, _ keys: Set<String>) -> [String] {
        var out: [String] = []
        for piece in inner.split(whereSeparator: { $0 == "," || $0 == ";" }) {
            let token = TextTools.collapse(String(piece)).replacingOccurrences(of: " ", with: "")
            if keys.contains(token) { out.append(token); continue }
            if let m = TextTools.firstMatch(#"^(\d{1,3})[-–—](\d{1,3})$"#, in: token),
               let a = Int(m[1]!), let b = Int(m[2]!), a < b, b - a < 30, keys.contains("\(a)"), keys.contains("\(b)") {
                out += (a...b).map(String.init).filter(keys.contains)
                continue
            }
            // "[12, §3]" and "[12, p. 4]" point into a work already named.
            if !out.isEmpty, TextTools.firstMatch(#"^(p|pp|§|sec|ch|sect)"#, in: token, options: .caseInsensitive) != nil { continue }
            return []
        }
        return out
    }
}

/// Recognises citations in whichever style the reference list uses.
struct Matcher {
    private let keys: Set<String>
    private let entries: [ReferenceEntry]
    let isAuthorYear: Bool

    init(_ entries: [ReferenceEntry]) {
        self.entries = entries
        keys = Set(entries.map(\.key))
        isAuthorYear = entries.contains { $0.year != nil } && entries.allSatisfy(\.isAuthorYear)
    }

    func matches(_ s: String) -> [(NSRange, [String])] { isAuthorYear ? authorYear(s) : CitationFinder.bracketMatches(s, keys) }

    private static let pattern: String = {
        // Hyphens and accents can be split from their letters: "Allen-\nZhu", "Rockt¨ aschel".
        let name = #"\p{Lu}(?:[\p{L}\p{M}’'-]+|(?=\s?[\#(Bibliography.accents)]))(?:(?<=-)\s\p{L}+)?(?:\s?[\#(Bibliography.accents)]\s?\p{L}+)*"#
        let year = #"(?:19|20)\d\d[a-z]?\b"#
        return #"(\#(name))((?:,\s+\#(name))*,?\s+(?:and|&)\s+\#(name))?(\s+et\s+al\.?)?(?:[’']s)?,?\s*([\[(]\s*)?(\#(year)(?:\s*[,;]\s*(?:\#(year)|[a-z]\b))*)"#
    }()

    private func authorYear(_ s: String) -> [(NSRange, [String])] {
        let ns = s as NSString
        return TextTools.matches(Self.pattern, in: s).compactMap { m in
            let others = m.range(at: 2).location == NSNotFound ? [] : ns.substring(with: m.range(at: 2)).components(separatedBy: CharacterSet(charactersIn: ",&"))
                .flatMap { $0.replacingOccurrences(of: #"\sand\s"#, with: ",", options: .regularExpression).split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }.filter { !$0.isEmpty }
            let years = Self.years(ns.substring(with: m.range(at: 5)))
            var start = m.range.location
            // "However, Smith and Jones (2019)": if the first name leads nowhere, it wasn't one.
            for (i, name) in ([ns.substring(with: m.range(at: 1))] + others).enumerated() {
                let cited = years.flatMap { find(name, $0, with: others.dropFirst(i).first) }
                guard !cited.isEmpty else { continue }
                if i > 0 { start = ns.range(of: name, range: m.range).location }
                var end = NSMaxRange(m.range)
                if m.range(at: 4).location != NSNotFound, end < ns.length, ")]".contains(ns.substring(with: NSRange(location: end, length: 1))) { end += 1 }
                return (NSRange(location: start, length: end - start), cited.reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
            }
            return nil
        }
    }

    /// "2019a,b, 2020" → 2019a 2019b 2020
    private static func years(_ s: String) -> [String] {
        var out: [String] = []
        for piece in s.split(whereSeparator: { ",;".contains($0) }).map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) {
            if piece.count >= 4 { out.append(piece) } else if let last = out.last { out.append(last.prefix(4) + piece) }
        }
        return out
    }

    private func find(_ name: String, _ year: String, with second: String?) -> [String] {
        let surname = Bibliography.letters(name.replacingOccurrences(of: #"[’']s$"#, with: "", options: .regularExpression))
        let exact = surname + year
        if year.count > 4, keys.contains(exact) { return [exact] }
        let stem = surname + year.prefix(4)
        let sameAuthor = entries.filter { $0.key.hasPrefix(surname) && $0.key.dropFirst(surname.count).first?.isNumber == true }
        var found = sameAuthor.filter { $0.key.hasPrefix(stem) }
        // A preprint's year and the conference's can both be printed.
        if found.isEmpty { found = sameAuthor.filter { $0.text.contains(year.prefix(4)) } }
        // Two people named Chen published in 2021. The second author tells them apart.
        if found.count > 1, let second {
            let named = found.filter { Bibliography.letters($0.text).contains(Bibliography.letters(second)) }
            if !named.isEmpty { found = named }
        }
        return found.map(\.key)
    }
}
