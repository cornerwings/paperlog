import Foundation

public enum SourceError: LocalizedError {
    case notFound
    case http(Int)
    case notPDF
    case unrecognized

    public var errorDescription: String? {
        switch self {
        case .notFound: "No paper matches that identifier."
        case .http(429): "The paper index is busy. Try again in a moment."
        case .http(let code): "The source didn’t respond as expected (HTTP \(code))."
        case .notPDF: "That link leads to a web page, not a PDF. Try the direct PDF link, or save the file and import it."
        case .unrecognized: "That doesn’t look like an arXiv ID, a DOI, or a link."
        }
    }
}

/// Public, key-free bibliographic indexes: arXiv, OpenAlex and Crossref.
/// Requests carry only the identifier or title being looked up.
public struct ScholarlySources: Sendable {
    public typealias Fetch = @Sendable (URL) async throws -> Data
    let fetch: Fetch

    public init(fetch: @escaping Fetch = ScholarlySources.network) { self.fetch = fetch }

    public static let network: Fetch = { url in
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("PaperLog/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let code = (response as? HTTPURLResponse)?.statusCode, code != 200 {
            throw code == 404 ? SourceError.notFound : SourceError.http(code)
        }
        return data
    }

    // MARK: Lookup

    public func metadata(for identifier: PaperIdentifier) async throws -> PaperMetadata {
        switch identifier {
        case .arxiv(let id): return try await arxiv(id)
        case .doi(let doi): return try await self.doi(doi)
        case .pdf(let url): return PaperMetadata(title: "", pdfURL: url)
        }
    }

    public func arxiv(_ id: String) async throws -> PaperMetadata {
        let url = URL(string: "https://export.arxiv.org/api/query")!.appending(queryItems: [.init(name: "id_list", value: id)])
        guard let paper = ArxivFeed.parse(try await fetch(url)).first, !paper.title.isEmpty, paper.title != "Error" else { throw SourceError.notFound }
        return paper
    }

    public func doi(_ doi: String) async throws -> PaperMetadata {
        async let open = try? openAlex(path: "works/doi:\(doi)")
        async let cross = try? crossref(doi: doi)
        switch (await open, await cross) {
        case let (o?, c?):
            // OpenAlex has the fuller title and an abstract; Crossref is the better venue record.
            var merged = o.filling(from: c)
            merged.venue = c.venue ?? o.venue
            return merged
        case let (o?, nil): return o
        case let (nil, c?): return c
        default: throw SourceError.notFound
        }
    }

    /// Finds the work a printed bibliography entry refers to. Returns nil rather than a near miss.
    public func search(title: String, year: Int?) async -> PaperMetadata? {
        let words = TextTools.normalizedWords(title)
        guard words.count > 1 else { return nil }
        let query = words.prefix(24).joined(separator: " ")
        let url = URL(string: "https://api.openalex.org/works")!.appending(queryItems: [
            .init(name: "filter", value: "title.search:\(query)"), .init(name: "per-page", value: "8"),
            .init(name: "select", value: Self.openAlexFields),
        ])
        var candidates: [PaperMetadata] = []
        if let data = try? await fetch(url), let page = try? JSONDecoder().decode(OpenAlexPage.self, from: data) {
            candidates = page.results.map(\.metadata)
        }
        if let best = Self.best(candidates, title: title, year: year) { return best }
        let fallback = URL(string: "https://api.crossref.org/works")!.appending(queryItems: [
            .init(name: "query.bibliographic", value: query), .init(name: "rows", value: "5"),
        ])
        if let data = try? await fetch(fallback), let page = try? JSONDecoder().decode(CrossrefPage.self, from: data) {
            return Self.best(page.message.items.map(\.metadata), title: title, year: year)
        }
        return nil
    }

    static func best(_ candidates: [PaperMetadata], title: String, year: Int?) -> PaperMetadata? {
        func score(_ m: PaperMetadata) -> Double {
            var s = TextTools.similarity(m.title, title)
            guard s > 0.78 else { return 0 }
            if let year, let y = m.year { s -= min(0.12, Double(abs(year - y)) * 0.02) }
            if m.abstract != nil { s += 0.03 }
            if m.pdfURL != nil { s += 0.03 }
            return s
        }
        return candidates.map { ($0, score($0)) }.filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
    }

    // MARK: Crossref and OpenAlex

    static let openAlexFields = "title,publication_year,authorships,abstract_inverted_index,best_oa_location,primary_location,doi,ids"

    func openAlex(path: String) async throws -> PaperMetadata {
        let url = URL(string: "https://api.openalex.org")!.appending(path: path).appending(queryItems: [.init(name: "select", value: Self.openAlexFields)])
        return try JSONDecoder().decode(OpenAlexWork.self, from: try await fetch(url)).metadata
    }

    func crossref(doi: String) async throws -> PaperMetadata {
        struct One: Decodable { var message: CrossrefWork }
        return try JSONDecoder().decode(One.self, from: try await fetch(URL(string: "https://api.crossref.org/works")!.appending(path: doi))).message.metadata
    }

    // MARK: PDFs

    /// Downloads a PDF to a temporary file, refusing anything that isn't one.
    public static func downloadPDF(_ url: URL) async throws -> URL {
        var request = URLRequest(url: url.secured, timeoutInterval: 60)
        request.setValue("application/pdf,*/*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue("PaperLog/1.0", forHTTPHeaderField: "User-Agent")
        let (file, response) = try await URLSession.shared.download(for: request)
        if let code = (response as? HTTPURLResponse)?.statusCode, code != 200 {
            try? FileManager.default.removeItem(at: file)
            throw code == 404 ? SourceError.notFound : SourceError.http(code)
        }
        guard isPDF(file) else {
            try? FileManager.default.removeItem(at: file)
            throw SourceError.notPDF
        }
        return file
    }

    public static func isPDF(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        return ((try? handle.read(upToCount: 1024)) ?? Data()).range(of: Data("%PDF-".utf8)) != nil
    }
}

// MARK: - Wire formats

struct OpenAlexPage: Decodable { var results: [OpenAlexWork] }

struct OpenAlexWork: Decodable {
    struct Authorship: Decodable {
        struct Author: Decodable { var display_name: String? }
        var author: Author?
        var raw_author_name: String?
    }
    struct Location: Decodable {
        struct Source: Decodable { var display_name: String? }
        var pdf_url: String?
        var landing_page_url: String?
        var source: Source?
    }
    var title: String?
    var publication_year: Int?
    var authorships: [Authorship]?
    var abstract_inverted_index: [String: [Int]]?
    var best_oa_location: Location?
    var primary_location: Location?
    var doi: String?

    var metadata: PaperMetadata {
        let doiID = doi?.replacingOccurrences(of: "https://doi.org/", with: "")
        let landing = best_oa_location?.landing_page_url ?? primary_location?.landing_page_url
        let arxiv = TextTools.firstMatch(#"arxiv\.org/(?:abs|pdf)/(\d{4}\.\d{4,5})"#, in: [best_oa_location?.pdf_url, landing].compactMap { $0 }.joined(separator: " "), options: .caseInsensitive)?[1]
        return PaperMetadata(
            title: TextTools.collapse(title ?? ""),
            authors: (authorships ?? []).compactMap { $0.raw_author_name ?? $0.author?.display_name },
            venue: primary_location?.source?.display_name, year: publication_year, abstract: abstract,
            doi: doiID, arxivID: arxiv,
            pdfURL: best_oa_location?.pdf_url.flatMap(URL.init(string:))?.secured
                ?? arxiv.flatMap { URL(string: "https://arxiv.org/pdf/\($0)") },
            landingURL: (doi ?? landing).flatMap(URL.init(string:))
        )
    }

    /// OpenAlex stores abstracts as word → positions. Some records hold scraped page furniture instead
    /// of an abstract, which is worse than showing nothing.
    var abstract: String? {
        guard let index = abstract_inverted_index, index.count > 12 else { return nil }
        let text = index.flatMap { word, at in at.map { ($0, word) } }.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " ")
        let junk = ["Authors Info & Claims", "View Profile", "Get Citation Alerts", "Total Downloads", "Save to Binder"]
        guard !junk.contains(where: text.contains) else { return nil }
        return TextTools.collapse(text.replacingOccurrences(of: #"^Abstract:?\s+"#, with: "", options: .regularExpression))
    }
}

struct CrossrefPage: Decodable {
    struct Message: Decodable { var items: [CrossrefWork] }
    var message: Message
}

struct CrossrefWork: Decodable {
    struct Person: Decodable { var given: String?; var family: String? }
    struct DateParts: Decodable {
        var parts: [[Int?]]?
        enum CodingKeys: String, CodingKey { case parts = "date-parts" }
    }
    var title: [String]?
    var subtitle: [String]?
    var author: [Person]?
    var venue: [String]?
    var issued: DateParts?
    var doi: String?
    var abstract: String?
    enum CodingKeys: String, CodingKey {
        case title, subtitle, author, issued, abstract
        case venue = "container-title", doi = "DOI"
    }

    var metadata: PaperMetadata {
        let full = [title?.first, subtitle?.first].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ": ")
        return PaperMetadata(
            title: TextTools.collapse(full),
            authors: (author ?? []).map { [$0.given, $0.family].compactMap { $0 }.joined(separator: " ") }.filter { !$0.isEmpty },
            venue: venue?.first, year: issued?.parts?.first?.first ?? nil,
            abstract: abstract.map { TextTools.collapse($0.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)) },
            doi: doi, landingURL: doi.flatMap { URL(string: "https://doi.org/\($0)") }
        )
    }
}

/// Minimal Atom reader for the arXiv API.
final class ArxivFeed: NSObject, XMLParserDelegate {
    private var papers: [PaperMetadata] = [], current: PaperMetadata?, text = ""

    static func parse(_ data: Data) -> [PaperMetadata] {
        let feed = ArxivFeed(), parser = XMLParser(data: data)
        parser.delegate = feed
        parser.parse()
        return feed.papers
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        text = ""
        if name == "entry" { current = PaperMetadata(title: "") }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard current != nil else { return }
        let value = TextTools.collapse(text)
        switch name {
        case "id":
            let id = TextTools.firstMatch(#"abs/(.+?)(?:v\d+)?$"#, in: value)?[1]
            current?.arxivID = id
            current?.pdfURL = id.flatMap { URL(string: "https://arxiv.org/pdf/\($0)") }
            current?.landingURL = id.flatMap { URL(string: "https://arxiv.org/abs/\($0)") }
        case "title": current?.title = value
        case "summary": current?.abstract = value
        case "published": current?.year = Int(value.prefix(4))
        case "name": current?.authors.append(value)
        case "arxiv:doi": current?.doi = value
        case "arxiv:journal_ref": current?.venue = value
        case "entry":
            if current?.venue == nil { current?.venue = "arXiv" }
            papers.append(current!); current = nil
        default: break
        }
    }
}
