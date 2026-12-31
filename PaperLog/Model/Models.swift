import Foundation
import PaperCore
import SwiftData

// Every attribute has a default and every relationship is optional, with no uniqueness constraints.
// CloudKit requires exactly that, so turning on sync later needs no migration.

enum ReadingStatus: String, CaseIterable, Identifiable {
    case reading, queue, finished
    var id: Self { self }
    var title: String {
        switch self {
        case .reading: "Reading"
        case .queue: "Queue"
        case .finished: "Finished"
        }
    }
}

@Model final class Paper {
    var id: UUID = UUID()
    var title: String = ""
    var authors: [String] = []
    var venue: String?
    var year: Int?
    var abstract: String?
    var doi: String?
    var arxivID: String?
    var pdfURL: URL?
    var landingURL: URL?
    /// Set when the paper came from the starter collection.
    var catalogID: String?

    var statusRaw: String = ReadingStatus.queue.rawValue
    var addedAt: Date = Date.now
    var openedAt: Date?
    var finishedAt: Date?

    /// Where reading stopped: a page and the page-space y at the top of the screen, which mean the
    /// same thing on every device and at every zoom.
    var positionPage: Int = 0
    var positionY: Double?
    /// Set when reading as text, where the column is known.
    var positionX: Double?
    var progress: Double = 0
    var pageCount: Int = 0
    var sectionTitle: String?

    var collections: [PaperCollection]? = []
    @Relationship(deleteRule: .cascade, inverse: \Annotation.paper) var annotations: [Annotation]? = []
    @Relationship(deleteRule: .cascade, inverse: \Conversation.paper) var conversations: [Conversation]? = []
    @Relationship(deleteRule: .cascade, inverse: \InkPage.paper) var ink: [InkPage]? = []

    init(_ metadata: PaperMetadata, status: ReadingStatus = .queue, catalogID: String? = nil) {
        self.catalogID = catalogID
        statusRaw = status.rawValue
        apply(metadata)
    }

    func apply(_ m: PaperMetadata) {
        title = m.title; authors = m.authors; venue = m.venue; year = m.year; abstract = m.abstract
        doi = m.doi; arxivID = m.arxivID; pdfURL = m.pdfURL; landingURL = m.landingURL
    }

    var metadata: PaperMetadata {
        PaperMetadata(title: title, authors: authors, venue: venue, year: year, abstract: abstract,
                      doi: doi, arxivID: arxivID, pdfURL: pdfURL, landingURL: landingURL)
    }

    var status: ReadingStatus {
        get { ReadingStatus(rawValue: statusRaw) ?? .queue }
        set {
            statusRaw = newValue.rawValue
            finishedAt = newValue == .finished ? .now : nil
        }
    }

    /// "Dynamo" from "Dynamo: Amazon’s Highly Available Key-value Store".
    var shortTitle: String {
        if let colon = title.firstIndex(of: ":"), title.distance(from: title.startIndex, to: colon) < 32 { return String(title[..<colon]) }
        return title
    }

    var byline: String { [AuthorFormatter.short(authors), venue, year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }

    func matches(_ query: String) -> Bool {
        let haystack = ([title, venue ?? "", year.map(String.init) ?? "", abstract ?? ""] + authors).joined(separator: " ")
        return query.split(separator: " ").allSatisfy { haystack.localizedStandardContains($0) }
    }
}

@Model final class PaperCollection {
    var id: UUID = UUID()
    var name: String = ""
    var order: Int = 0
    @Relationship(inverse: \Paper.collections) var papers: [Paper]? = []
    init(name: String, order: Int) { self.name = name; self.order = order }
}

enum AnnotationKind: String, CaseIterable, Identifiable {
    case highlight, note, answer, question
    var id: Self { self }
}

enum HighlightColor: String, CaseIterable, Identifiable {
    case amber, sage, sky, rose
    var id: Self { self }
}

@Model final class Annotation {
    var id: UUID = UUID()
    var kindRaw: String = AnnotationKind.highlight.rawValue
    var colorRaw: String = HighlightColor.amber.rawValue
    var createdAt: Date = Date.now
    /// The reader's words, or the saved answer as Markdown.
    var body: String = ""
    /// For a saved answer, the question it answers.
    var prompt: String?
    var isResolved: Bool = false
    var page: Int = 0
    /// Vertical position, for ordering by where it sits in the paper.
    var y: Double = 0
    var anchorData: Data?
    var paper: Paper?

    init(_ kind: AnnotationKind, anchor: TextAnchor?, body: String = "", prompt: String? = nil, color: HighlightColor = .amber) {
        kindRaw = kind.rawValue
        colorRaw = color.rawValue
        self.body = body
        self.prompt = prompt
        if let anchor {
            anchorData = try? JSONEncoder().encode(anchor)
            page = anchor.page
            y = Double(anchor.rects.first?.rect.maxY ?? 0)
        } else {
            page = .max   // General notes follow anchored ones.
        }
    }

    var kind: AnnotationKind { AnnotationKind(rawValue: kindRaw) ?? .highlight }
    var color: HighlightColor {
        get { HighlightColor(rawValue: colorRaw) ?? .amber }
        set { colorRaw = newValue.rawValue }
    }
    @Transient private var decodedAnchor: TextAnchor?
    var anchor: TextAnchor? {
        if decodedAnchor == nil { decodedAnchor = anchorData.flatMap { try? JSONDecoder().decode(TextAnchor.self, from: $0) } }
        return decodedAnchor
    }

    static func inReadingOrder(_ a: Annotation, _ b: Annotation) -> Bool {
        if a.page != b.page { return a.page < b.page }
        if a.y != b.y { return a.y > b.y }
        return a.createdAt < b.createdAt
    }
}

/// Pencil marks for one page, stored relative to the page's full size so trimming margins doesn't move them.
@Model final class InkPage {
    var page: Int = 0
    @Attribute(.externalStorage) var drawing: Data = Data()
    var paper: Paper?
    init(page: Int, drawing: Data) { self.page = page; self.drawing = drawing }
}

struct Turn: Codable, Identifiable, Hashable {
    var id = UUID()
    var role: AIMessage.Role
    var text: String
    var anchor: TextAnchor?
    var image: Data?
    var date = Date.now
}

@Model final class Conversation {
    var id: UUID = UUID()
    var createdAt: Date = Date.now
    var updatedAt: Date = Date.now
    @Attribute(.externalStorage) var turnsData: Data = Data()
    /// Papers being compared with this one, in label order: B, C, …
    var comparedIDs: [UUID] = []
    var paper: Paper?
    init() {}

    var turns: [Turn] {
        get { (try? JSONDecoder().decode([Turn].self, from: turnsData)) ?? [] }
        set { turnsData = (try? JSONEncoder().encode(newValue)) ?? Data(); updatedAt = .now }
    }
}
