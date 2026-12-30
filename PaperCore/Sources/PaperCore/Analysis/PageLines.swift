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
    var rect: CGRect
    var page: Int
    var column: Int   // 0 = left or full width, 1 = right
    var fontSize: CGFloat
    var isBold: Bool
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
            var size = rect.height, bold = false
            if selection.numberOfTextRanges(on: page) > 0, let attributed {
                let r = selection.range(at: 0, on: page)
                let probe = min(r.location + min(4, max(0, r.length - 1)), attributed.length - 1)
                if probe >= 0, let font = attributed.attribute(.font, at: probe, effectiveRange: nil) as? PlatformFont {
                    size = font.pointSize
                    let name = font.fontName.lowercased()
                    bold = name.contains("bold") || name.contains("black") || name.contains("cmbx") || name.contains("medi") || name.hasSuffix("-b")
                }
            }
            lines.append(PageLine(text: raw, rect: rect, page: index, column: 0, fontSize: size, isBold: bold))
        }
        return order(mergeFragments(lines))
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
                out[i].rect = out[i].rect.union(line.rect)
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
