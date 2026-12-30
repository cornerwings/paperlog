import CoreGraphics
import Foundation
import PDFKit

/// Finds where the text cites the bibliography, so citations are tappable even in PDFs with no links.
enum CitationFinder {
    static func find(in document: PDFDocument, analysis: PaperAnalysis) -> [CitationMention] {
        let keys = Set(analysis.references.map(\.key))
        guard !keys.isEmpty else { return [] }
        let listStart = analysis.references.map(\.location).min { ($0.page, -$0.rect.maxY) < ($1.page, -$1.rect.maxY) }!
        let authorYear = keys.allSatisfy { TextTools.firstMatch(#"^[a-z]+\d{4}$"#, in: $0) != nil }
        var out: [CitationMention] = []

        for i in 0..<document.pageCount {
            guard let page = document.page(at: i), let string = page.string else { continue }
            let ns = string as NSString
            for (range, cited) in authorYear ? authorYearMatches(string, keys) : bracketMatches(string, keys) {
                guard let selection = page.selection(for: range) else { continue }
                let rects = selection.selectionsByLine().map { $0.bounds(for: page) }.filter { $0.width > 0.5 && $0.height > 1 }
                guard let first = rects.first else { continue }
                // Labels inside the reference list itself are not citations.
                let inList = analysis.references.contains { r in
                    r.location.page == i && r.location.rect.insetBy(dx: -30, dy: -2).intersects(first)
                }
                if inList || (i > listStart.page && isListPage(i, analysis)) { continue }
                let block = analysis.blocks.first { $0.page == i && $0.rect.insetBy(dx: -2, dy: -2).contains(CGPoint(x: first.midX, y: first.midY)) }
                out.append(CitationMention(id: out.count, keys: cited, page: i, rects: rects,
                                           context: context(range, ns, block), sectionID: block?.sectionID))
            }
        }
        return out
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

    static func authorYearMatches(_ s: String, _ keys: Set<String>) -> [(NSRange, [String])] {
        let ns = s as NSString
        let pattern = #"([A-Z][\p{L}’'-]+)(?:\s+(?:et\s+al\.?|(?:and|&)\s+[A-Z][\p{L}’'-]+))?,?\s*[\[(]?((?:19|20)\d\d)[a-z]?[\])]?"#
        return TextTools.matches(pattern, in: s).compactMap { m in
            let key = Bibliography.authorYearKey(ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
            return keys.contains(key) ? (m.range, [key]) : nil
        }
    }
}
