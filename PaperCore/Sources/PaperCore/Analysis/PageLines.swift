import CoreGraphics
import Foundation
import PDFKit

#if canImport(UIKit)
import UIKit
typealias PlatformFont = UIFont
#else
import AppKit
typealias PlatformFont = NSFont
#endif

/// One printed line, placed in a column.
struct PageLine {
    var text: String
    /// `text` with subscripts and superscripts marked, for reflowing. See `Scripts`.
    var rich = ""
    var rect: CGRect
    var page: Int
    var column: Int   // 0 = left or full width, 1 = right
    var fontSize: CGFloat
    var isBold: Bool
    var isMonospaced = false
    var gaps: [CGRect] = []
}

/// Marks small raised or lowered characters inside a string, using private-use characters no paper contains.
enum Scripts {
    static let sub: Character = "\u{E000}", sup: Character = "\u{E001}", end: Character = "\u{E002}"
}

/// Rebuilds reading order from geometry. PDF text order is whatever the producer wrote:
/// some papers interleave columns, others emit every list label before the text it belongs to.
enum PageLines {
    static func extract(_ page: PDFPage, index: Int) -> [PageLine] {
        guard let string = page.string, !string.isEmpty,
              let all = page.selection(for: NSRange(location: 0, length: (string as NSString).length)) else { return [] }
        let attributed = page.attributedString
        var lines: [PageLine] = []
        for selection in all.selectionsByLine() {
            guard let raw = selection.string, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let rect = selection.bounds(for: page)
            guard rect.width > 1, rect.height > 1, rect.height < 80 else { continue }
            var size = rect.height, bold = false, mono = false, rich = raw, holes: [CGRect] = []
            if selection.numberOfTextRanges(on: page) > 0, let attributed {
                let r = selection.range(at: 0, on: page)
                let probe = min(r.location + min(4, max(0, r.length - 1)), attributed.length - 1)
                if probe >= 0, let font = attributed.attribute(.font, at: probe, effectiveRange: nil) as? PlatformFont {
                    size = font.pointSize
                    let name = font.fontName.lowercased()
                    bold = name.contains("bold") || name.contains("black") || name.contains("cmbx") || name.contains("medi") || name.hasSuffix("-b")
                    mono = ["cour", "mono", "nimbusmon", "cmtt", "typewriter", "consol", "menlo", "sltt"].contains(where: name.contains)
                }
                if let m = marked(r, attributed, page) { rich = m.text; size = m.size }
                holes = gaps(r, page.string! as NSString, size: size, page)
            }
            lines.append(PageLine(text: raw, rich: rich, rect: rect, page: index, column: 0, fontSize: size, isBold: bold, isMonospaced: mono, gaps: holes))
        }
        return order(mergeFragments(lines))
    }

    /// Wraps characters set noticeably smaller than their line, and off its centre, in script marks.
    private static func marked(_ range: NSRange, _ text: NSAttributedString, _ page: PDFPage) -> (text: String, size: CGFloat)? {
        guard range.length > 1, NSMaxRange(range) <= text.length else { return nil }
        var runs: [(range: NSRange, size: CGFloat)] = []
        text.enumerateAttribute(.font, in: range) { font, r, _ in runs.append((r, (font as? PlatformFont)?.pointSize ?? 0)) }
        // The size the line is set in: the largest that isn't just a stray symbol. Scripts can outnumber it.
        var weight: [CGFloat: Int] = [:]
        for r in runs { weight[r.size, default: 0] += r.range.length }
        let string = text.string as NSString
        guard let main = weight.filter({ $0.value * 6 >= range.length }).keys.max() else { return nil }
        let isSmall = { (r: (range: NSRange, size: CGFloat)) in r.size < main * 0.82 && r.range.length < 24 }
        let baseline = runs.contains(where: isSmall) ? baseline(runs.filter { $0.size == main }.map(\.range), string, page) : nil
        var out = ""
        for run in runs {
            let r = run.range, piece = string.substring(with: r)
            let first = (r.location..<NSMaxRange(r)).first { string.character(at: $0) > 32 }
            if let baseline, isSmall(run), let first, let glyph = glyph(first, string, page), let raised = shift(glyph, from: baseline, size: main) {
                out.append(raised ? Scripts.sup : Scripts.sub)
                out += piece.trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(Scripts.end)
                if piece.last?.isWhitespace == true { out += " " }
            } else {
                out += piece
                if NSMaxRange(r) < NSMaxRange(range), lostSpace(after: r, string, size: main, page) { out += " " }
            }
        }
        return (out, main)
    }

    /// True if raised, false if lowered, nil if it sits on the line.
    private static func shift(_ glyph: CGRect, from baseline: CGFloat, size: CGFloat) -> Bool? {
        if glyph.minY > baseline + size * 0.2 { return true }
        return glyph.minY < baseline - size * 0.06 ? false : nil
    }

    private static func baseline(_ ranges: [NSRange], _ string: NSString, _ page: PDFPage) -> CGFloat? {
        let standing = Set("abcdehiklmnorstuvwxzABCDEFGHIKLMNOPRSTUVWXYZ0123456789".utf16)
        let feet = ranges.lazy.flatMap { $0.location..<NSMaxRange($0) }.filter { standing.contains(string.character(at: $0)) }.prefix(5)
            .compactMap { glyph($0, string, page)?.minY }.sorted()
        return feet.isEmpty ? nil : feet[feet.count / 2]
    }

    /// The box of the glyph itself. Selections report the height of the whole line, and `characterBounds` counts
    /// characters without line breaks, so its index is found by checking against the selection.
    private static func glyph(_ i: Int, _ string: NSString, _ page: PDFPage) -> CGRect? {
        guard let place = page.selection(for: NSRange(location: i, length: 1))?.bounds(for: page), place.width > 0 else { return nil }
        let direct = page.characterIndex(at: CGPoint(x: place.midX, y: place.midY))
        let breaks = lineBreaks(before: i, string)
        for j in [direct] + (-3...3).map({ i - breaks + $0 }) where j >= 0 && j < string.length {
            let box = page.characterBounds(at: j)
            if box.width > 0, abs(box.midX - place.midX) < max(1.5, place.width * 0.4), box.midY > place.minY - 3, box.midY < place.maxY + 3 { return box }
        }
        return nil
    }

    private static func lineBreaks(before i: Int, _ string: NSString) -> Int {
        var n = 0
        for k in 0..<i where string.character(at: k) == 10 { n += 1 }
        return n
    }

    /// PDFKit drops the space where the font changes ("n is" reads "nis" after an italic n). It shows up instead
    /// as an oddly wide last letter.
    private static func lostSpace(after r: NSRange, _ string: NSString, size: CGFloat, _ page: PDFPage) -> Bool {
        let end = NSMaxRange(r)
        guard end < string.length, let a = UnicodeScalar(string.character(at: end - 1)), let b = UnicodeScalar(string.character(at: end)),
              CharacterSet.letters.contains(a), CharacterSet.letters.contains(b), let box = page.selection(for: NSRange(location: end - 1, length: 1))?.bounds(for: page) else { return false }
        let natural = (String(Character(a)) as NSString).size(withAttributes: [.font: PlatformFont(name: "Helvetica", size: size) ?? .systemFont(ofSize: size)]).width
        return box.width > natural + size * 0.1
    }

    private static let words = try! NSRegularExpression(pattern: #"\S+"#)

    /// Wide gaps between words on a line. In some PDFs the symbols in them have no text behind them.
    private static func gaps(_ range: NSRange, _ string: NSString, size: CGFloat, _ page: PDFPage) -> [CGRect] {
        var out: [CGRect] = [], last: CGRect?
        for word in words.matches(in: string as String, range: range).map(\.range) {
            guard let box = page.selection(for: word)?.bounds(for: page), box.width > 0 else { continue }
            if let last, box.minX - last.maxX > size * 0.85, abs(box.midY - last.midY) < size { out.append(CGRect(x: last.maxX, y: box.minY, width: box.minX - last.maxX, height: box.height)) }
            last = box
        }
        return out
    }

    /// Joins pieces that sit on the same baseline with only a small gap, such as "[1]" and its entry.
    static func mergeFragments(_ lines: [PageLine]) -> [PageLine] {
        var out: [PageLine] = []
        for line in lines.sorted(by: { ($0.rect.minX, $0.rect.minY) < ($1.rect.minX, $1.rect.minY) }) {
            if let i = out.indices.last(where: { i in
                let a = out[i].rect, b = line.rect
                let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
                let gap = b.minX - a.maxX
                let label = out[i].text.trimmingCharacters(in: .whitespacesAndNewlines).count <= 8
                return overlap > 0.55 * min(a.height, b.height) && gap > -4 && gap < (label ? 26 : 7)
            }) {
                out[i].text = out[i].text.trimmingCharacters(in: .newlines) + " " + line.text
                out[i].rich = out[i].rich.trimmingCharacters(in: .newlines) + " " + line.rich
                out[i].rect = out[i].rect.union(line.rect)
                out[i].gaps += line.gaps
                out[i].isBold = out[i].isBold || line.isBold
                if line.text.count > 8 { out[i].fontSize = max(out[i].fontSize, line.fontSize) }
            } else {
                out.append(line)
            }
        }
        return out
    }

    /// The vertical line in the middle of the page crossed by the fewest text lines. Using the page centre
    /// instead would let one stray mark in a margin interleave the columns.
    static func gutter(_ rects: [CGRect], in box: CGRect) -> CGFloat {
        let candidates = stride(from: box.minX + box.width * 0.35, through: box.minX + box.width * 0.65, by: 2)
        let crossings = candidates.map { x in (x, rects.count { $0.minX < x - 1 && $0.maxX > x + 1 }) }
        guard let fewest = crossings.map(\.1).min() else { return box.midX }
        let best = crossings.filter { $0.1 == fewest }.map(\.0)
        return best[best.count / 2]
    }

    static func order(_ lines: [PageLine]) -> [PageLine] {
        guard let box = lines.map(\.rect).reduce(nil, { (u: CGRect?, r) in u?.union(r) ?? r }) else { return [] }
        let mid = gutter(lines.map(\.rect), in: box)
        let isLeft = { (r: CGRect) in r.maxX <= mid + 6 }
        let isRight = { (r: CGRect) in r.minX >= mid - 6 }
        let chars = { (ls: [PageLine]) in ls.reduce(0) { $0 + $1.text.count } }
        let left = lines.filter { isLeft($0.rect) }, right = lines.filter { isRight($0.rect) }
        let top = { (a: PageLine, b: PageLine) in a.rect.midY > b.rect.midY }
        let twoColumn = left.count > 6 && right.count > 6
            && Double(chars(left) + chars(right)) > 0.6 * Double(chars(lines))
        guard twoColumn else { return lines.sorted(by: top) }

        var out: [PageLine] = [], l: [PageLine] = [], r: [PageLine] = []
        func flush() { out += l + r; l = []; r = [] }
        for var line in lines.sorted(by: top) {
            if isRight(line.rect) { line.column = 1; r.append(line) }
            else if isLeft(line.rect) { l.append(line) }
            else { flush(); out.append(line) }
        }
        flush()
        return out
    }
}
