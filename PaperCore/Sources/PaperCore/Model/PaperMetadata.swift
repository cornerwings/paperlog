import Foundation

/// Bibliographic facts about a paper, independent of where they came from.
public struct PaperMetadata: Codable, Hashable, Sendable {
    public var title: String
    public var authors: [String]
    public var venue: String?
    public var year: Int?
    public var abstract: String?
    public var doi: String?
    public var arxivID: String?
    /// A legitimate, openly accessible PDF, when one is known.
    public var pdfURL: URL?
    public var landingURL: URL?

    public init(
        title: String, authors: [String] = [], venue: String? = nil, year: Int? = nil,
        abstract: String? = nil, doi: String? = nil, arxivID: String? = nil,
        pdfURL: URL? = nil, landingURL: URL? = nil
    ) {
        self.title = title
        self.authors = authors
        self.venue = venue
        self.year = year
        self.abstract = abstract
        self.doi = doi
        self.arxivID = arxivID
        self.pdfURL = pdfURL
        self.landingURL = landingURL
    }

    /// Fills gaps from another source without overwriting what is already known.
    public func filling(from other: PaperMetadata) -> PaperMetadata {
        var copy = self
        if copy.title.isEmpty { copy.title = other.title }
        if copy.authors.isEmpty { copy.authors = other.authors }
        copy.venue = copy.venue ?? other.venue
        copy.year = copy.year ?? other.year
        copy.abstract = copy.abstract ?? other.abstract
        copy.doi = copy.doi ?? other.doi
        copy.arxivID = copy.arxivID ?? other.arxivID
        copy.pdfURL = copy.pdfURL ?? other.pdfURL
        copy.landingURL = copy.landingURL ?? other.landingURL
        return copy
    }
}

public enum AuthorFormatter {
    /// "Lamport", "Dean and Ghemawat", "DeCandia et al."
    public static func short(_ authors: [String]) -> String {
        let names = authors.map(surname)
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return "\(names[0]) et al."
        }
    }

    /// Up to `limit` full names, then "and N others".
    public static func long(_ authors: [String], limit: Int = 4) -> String {
        guard authors.count > limit else { return ListFormatter.localizedString(byJoining: authors) }
        return authors.prefix(limit - 1).joined(separator: ", ") + ", and \(authors.count - limit + 1) others"
    }

    public static func surname(_ name: String) -> String {
        if let comma = name.firstIndex(of: ",") { return String(name[..<comma]) }
        return name.split(separator: " ").last.map(String.init) ?? name
    }
}
