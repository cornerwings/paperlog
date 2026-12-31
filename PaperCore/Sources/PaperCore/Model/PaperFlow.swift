import CoreGraphics
import Foundation

/// The paper as one continuous column, for screens too narrow for a printed page.
/// Prose is text. Figures, tables, code and displayed equations are regions to cut from the page.
public struct FlowItem: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case heading, paragraph, caption, note, reference, picture }

    /// Where a printed line begins in `text`, in UTF-16 units, and where it sits on the page.
    public struct Line: Codable, Hashable, Sendable {
        public var start: Int
        public var place: PageRect
    }

    /// A subscript or superscript.
    public struct Script: Codable, Hashable, Sendable {
        public var start: Int, length: Int
        public var raised: Bool
    }

    public struct Citation: Codable, Hashable, Sendable {
        public var start: Int, length: Int
        /// Index into `PaperAnalysis.mentions`.
        public var mention: Int
    }

    /// Something else to follow: "Figure 3", "Section 4.1", a web address.
    public struct Link: Codable, Hashable, Sendable {
        public enum Target: Codable, Hashable, Sendable {
            /// Another item, by id.
            case item(Int)
            case url(URL)
        }
        public var start: Int, length: Int
        public var target: Target
    }

    public var id: Int
    public var kind: Kind
    public var text = ""
    /// Depth of a heading.
    public var level = 0
    /// The size this was printed at, so a picture's type can be matched to the text around it.
    public var printedSize: CGFloat = 10
    /// A picture has one line: its region.
    public var lines: [Line]
    public var scripts: [Script] = []
    public var citations: [Citation] = []
    public var links: [Link] = []
    /// The reference this item prints.
    public var reference: String?

    public var place: PageRect { lines[0].place }

    /// The places on the page a range of the text was printed.
    public func places(_ range: Range<Int>) -> [PageRect] {
        lines.indices.compactMap { i in
            let start = lines[i].start, end = i + 1 < lines.count ? lines[i + 1].start : (text as NSString).length
            let a = max(range.lowerBound, start), b = min(range.upperBound, end)
            guard a < b, end > start else { return nil }
            // Assume even letter widths. A line is short enough for that to land within a character or two.
            var r = lines[i].place
            let unit = r.rect.width / CGFloat(end - start)
            r.rect = CGRect(x: r.rect.minX + CGFloat(a - start) * unit, y: r.rect.minY, width: CGFloat(b - a) * unit, height: r.rect.height)
            return r
        }
    }

    /// Roughly which characters were printed in a region.
    public func range(of target: PageRect) -> Range<Int>? {
        var out: Range<Int>?
        for i in lines.indices where lines[i].place.page == target.page {
            let r = lines[i].place.rect, t = target.rect
            guard min(r.maxY, t.maxY) - max(r.minY, t.minY) > 0.4 * min(r.height, t.height), min(r.maxX, t.maxX) > max(r.minX, t.minX) else { continue }
            let start = lines[i].start, end = i + 1 < lines.count ? lines[i + 1].start : (text as NSString).length
            let position = { (x: CGFloat) in start + Int((min(1, max(0, (x - r.minX) / max(1, r.width))) * CGFloat(end - start)).rounded()) }
            let found = position(t.minX)..<max(position(t.minX), position(t.maxX))
            out = out.map { min($0.lowerBound, found.lowerBound)..<max($0.upperBound, found.upperBound) } ?? found
        }
        return out
    }
}
