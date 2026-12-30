import CoreGraphics
import Foundation

/// A rectangle in PDF page space (origin bottom-left, unscaled points).
public struct PageRect: Codable, Hashable, Sendable {
    public var page: Int
    public var rect: CGRect
    public init(page: Int, rect: CGRect) { self.page = page; self.rect = rect }
}

/// A durable pointer to a passage. Geometry locates it; the quote survives if geometry ever fails.
public struct TextAnchor: Codable, Hashable, Sendable {
    public var rects: [PageRect]
    public var quote: String
    public init(rects: [PageRect], quote: String) { self.rects = rects; self.quote = quote }
    public var page: Int { rects.first?.page ?? 0 }
}

/// Everything Paper Log derives from a PDF. It can always be rebuilt, so it is cached
/// on disk next to the paper and never synced.
///
/// `blocks` hold the paper's prose in reading order. Grounding, passage search and, eventually,
/// a reflowed reading mode are all built on them.
public struct PaperAnalysis: Codable, Sendable {
    public static let currentVersion = 1

    public var version = PaperAnalysis.currentVersion
    public var pageCount: Int
    public var blocks: [TextBlock]
    public var sections: [PaperSection]
    public var references: [ReferenceEntry]
    public var mentions: [CitationMention]
    public var links: [PaperLink]
    /// The area of the page the text occupies, so the reader can trim print margins.
    public var contentBox: CGRect?
    /// What the first page says about the paper itself.
    public var extracted: PaperMetadata

    public func reference(_ key: String) -> ReferenceEntry? { references.first { $0.key == key } }
    public func mentions(of key: String) -> [CitationMention] { mentions.filter { $0.keys.contains(key) } }
    public func section(_ id: Int?) -> PaperSection? { id.flatMap { id in sections.first { $0.id == id } } }
    public var hasText: Bool { !blocks.isEmpty }

    /// The section a reader is in at a position. Sections are in reading order.
    public func section(page: Int, y: CGFloat) -> PaperSection? {
        // The first block still mostly on screen, in reading order, so the left column decides on a two-column page.
        if let block = blocks.first(where: { $0.page == page && $0.rect.minY < y - 14 && $0.sectionID != nil }) {
            return section(block.sectionID)
        }
        return sections.last { $0.page < page || ($0.page == page && $0.y >= y) }
    }
}

public struct TextBlock: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case heading, paragraph, caption }
    public var id: Int
    public var kind: Kind
    public var text: String
    public var page: Int
    /// Union of the block's lines on `page`. Doubles as the column to zoom to.
    public var rect: CGRect
    public var sectionID: Int?
}

public struct PaperSection: Codable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var number: String?
    public var title: String
    public var level: Int
    public var page: Int
    public var y: CGFloat
}

public struct ReferenceEntry: Codable, Hashable, Identifiable, Sendable {
    /// The label used in the text: "12", "Bac78", or "lamport1978".
    public var key: String
    public var text: String
    public var title: String?
    public var authors: String?
    public var year: Int?
    public var doi: String?
    public var arxivID: String?
    public var url: URL?
    public var location: PageRect
    public var id: String { key }
}

public struct CitationMention: Codable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var keys: [String]
    public var page: Int
    public var rects: [CGRect]
    /// The sentence that cites, which is the paper's own explanation of why.
    public var context: String
    public var sectionID: Int?
}

public struct PaperLink: Codable, Hashable, Sendable {
    public enum Target: Codable, Hashable, Sendable {
        case page(Int, CGPoint)
        case url(URL)
    }
    public var page: Int
    public var rect: CGRect
    public var target: Target
}
