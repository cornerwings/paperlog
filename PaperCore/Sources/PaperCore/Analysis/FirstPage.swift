import Foundation
import PDFKit

/// Reads title, abstract and identifiers off the first page. Online sources are preferred when they
/// answer; this is what makes a plain imported PDF useful offline.
enum FirstPage {
    static func metadata(_ lines: [PageLine], document: PDFDocument) -> PaperMetadata {
        let text = lines.map(\.text).joined(separator: "\n")
        var m = PaperMetadata(title: title(lines) ?? embeddedTitle(document) ?? "")
        m.abstract = abstract(lines)
        m.arxivID = TextTools.firstMatch(#"arXiv:(\d{4}\.\d{4,5})"#, in: text, options: .caseInsensitive)?[1]
        m.doi = TextTools.firstMatch(#"\b(10\.\d{4,9}/[^\s,;]+[^\s,;.])"#, in: text)?[1]
        return m
    }

    /// The largest type in the upper half of the page.
    static func title(_ lines: [PageLine]) -> String? {
        guard let top = lines.map(\.rect.maxY).max(), let bottom = lines.map(\.rect.minY).min() else { return nil }
        let upper = lines.filter { $0.rect.midY > (top + bottom) / 2 && $0.text.filter(\.isLetter).count > 3 && !$0.text.lowercased().contains("arxiv:") }
        guard let largest = upper.map(\.fontSize).max() else { return nil }
        var picked: [PageLine] = []
        for line in upper.sorted(by: { $0.rect.midY > $1.rect.midY }) where line.fontSize > largest - 0.8 {
            if let last = picked.last, last.rect.minY - line.rect.maxY > last.rect.height * 1.5 { break }
            picked.append(line)
        }
        let title = TextTools.join(picked.map(\.text))
        return title.count > 5 && title.count < 220 ? title : nil
    }

    static func embeddedTitle(_ document: PDFDocument) -> String? {
        guard let t = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String,
              t.count > 8, !t.lowercased().contains("microsoft word"), !t.contains(".dvi"), !t.lowercased().hasPrefix("untitled")
        else { return nil }
        return t
    }

    static func abstract(_ lines: [PageLine]) -> String? {
        let clean = lines.map { TextTools.collapse($0.text) }
        guard let i = clean.firstIndex(where: { TextTools.firstMatch(#"^abstract\b"#, in: $0, options: .caseInsensitive) != nil }) else { return nil }
        var out = [clean[i].replacingOccurrences(of: #"^abstract\s*[.:—–-]*\s*"#, with: "", options: [.regularExpression, .caseInsensitive])]
        for t in clean[(i + 1)...] {
            if TextTools.firstMatch(#"^(\d+\.?\s+|I\.\s+)?(introduction|categories and subject|general terms|keywords|key words|index terms|ccs concepts|permission to)\b"#, in: t, options: .caseInsensitive) != nil { break }
            out.append(t)
            if out.reduce(0, { $0 + $1.count }) > 2600 { break }
        }
        let text = TextTools.join(out)
        return text.count > 80 ? text : nil
    }
}
