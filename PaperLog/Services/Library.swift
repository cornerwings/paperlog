import Foundation
import Observation
import PaperCore
import SwiftData
import UIKit

/// Adds, fetches and finds papers.
@Observable final class Library {
    enum Fetch: Equatable { case working, failed(String) }

    @ObservationIgnored let context: ModelContext
    @ObservationIgnored let files: PaperFiles
    @ObservationIgnored let sources: ScholarlySources
    private(set) var fetches: [UUID: Fetch] = [:]
    /// Bumped when a file arrives, so rows showing thumbnails refresh.
    private(set) var filesVersion = 0
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var analyses: [UUID: PaperAnalysis] = [:]
    @ObservationIgnored private var resolved: [UUID: [String: PaperMetadata]] = [:]

    init(context: ModelContext, files: PaperFiles = PaperFiles(), sources: ScholarlySources = ScholarlySources()) {
        self.context = context; self.files = files; self.sources = sources
    }

    // MARK: Starting shelf

    static let defaultCollections = ["Distributed Systems", "Databases", "Systems", "Languages", "Machine Learning"]

    func seedIfNeeded(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: "seeded") else { return }
        if (try? context.fetchCount(FetchDescriptor<Paper>())) == 0 {
            for (i, name) in Self.defaultCollections.enumerated() { context.insert(PaperCollection(name: name, order: i)) }
            // Newest first in the list, so insert with descending dates to keep the curated order.
            for (i, entry) in Catalog.entries.filter(\.starter).enumerated() {
                add(entry).addedAt = .now.addingTimeInterval(-Double(i))
            }
            try? context.save()
        }
        defaults.set(true, forKey: "seeded")
    }

    /// Fetches queued papers that have no file yet, a few at a time, so the shelf works offline.
    func fetchMissing() async {
        let missing = papers().filter { !files.hasPDF($0.id) && $0.pdfURL != nil }
        for paper in missing {
            fetch(paper)
            await tasks[paper.id]?.value
        }
    }

    // MARK: Adding

    func papers() -> [Paper] { (try? context.fetch(FetchDescriptor<Paper>())) ?? [] }
    func paper(_ id: UUID) -> Paper? { try? context.fetch(FetchDescriptor<Paper>(predicate: #Predicate { $0.id == id })).first }

    func existing(_ m: PaperMetadata) -> Paper? {
        papers().first { p in
            if let a = m.arxivID, a == p.arxivID { return true }
            if let d = m.doi?.lowercased(), d == p.doi?.lowercased() { return true }
            return !m.title.isEmpty && p.title.compare(m.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    @discardableResult func add(_ entry: CatalogEntry, status: ReadingStatus = .queue) -> Paper {
        if let paper = papers().first(where: { $0.catalogID == entry.id }) ?? existing(entry.metadata) { return paper }
        let paper = Paper(entry.metadata, status: status, catalogID: entry.id)
        context.insert(paper)
        let all = (try? context.fetch(FetchDescriptor<PaperCollection>())) ?? []
        paper.collections = all.filter { entry.topics.contains($0.name) }
        return paper
    }

    @discardableResult func add(_ metadata: PaperMetadata) -> Paper {
        if let paper = existing(metadata) { return paper }
        if let entry = Catalog.entries.first(where: { $0.metadata.title.caseInsensitiveCompare(metadata.title) == .orderedSame }) { return add(entry) }
        let paper = Paper(metadata)
        context.insert(paper)
        return paper
    }

    /// Resolves what was pasted. For a bare PDF link this downloads the file, since that is the only
    /// place its title can come from.
    func lookUp(_ input: String) async throws -> (PaperMetadata, URL?) {
        guard let identifier = PaperIdentifier(input) else { throw SourceError.unrecognized }
        if case .pdf(let url) = identifier {
            let file = try await ScholarlySources.downloadPDF(url)
            var metadata = await describe(file)
            metadata.pdfURL = url
            return (metadata, file)
        }
        return (try await sources.metadata(for: identifier), nil)
    }

    /// Works out what a PDF is: its own first page first, then the public indexes.
    func describe(_ file: URL, name: String? = nil) async -> PaperMetadata {
        var found = await Self.extract(file) ?? PaperMetadata(title: "")
        var online: PaperMetadata?
        if let id = found.arxivID { online = try? await sources.arxiv(id) }
        if online == nil, !found.title.isEmpty { online = await sources.search(title: found.title, year: nil) }
        if let online { found = online.filling(from: found) }
        if found.title.isEmpty { found.title = name ?? file.deletingPathExtension().lastPathComponent }
        return found
    }

    @concurrent nonisolated private static func extract(_ file: URL) async -> PaperMetadata? {
        PaperAnalyzer.analyze(url: file)?.extracted
    }

    func importFile(_ url: URL) async throws -> Paper {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard ScholarlySources.isPDF(url) else { throw SourceError.notPDF }
        let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).pdf")
        try FileManager.default.copyItem(at: url, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let paper = add(await describe(copy, name: url.deletingPathExtension().lastPathComponent))
        if !files.hasPDF(paper.id) { try attach(copy, to: paper) }
        return paper
    }

    func attach(_ file: URL, to paper: Paper) throws {
        try files.store(file, for: paper.id)
        analyses[paper.id] = nil
        fetches[paper.id] = nil
        filesVersion += 1
        try? context.save()
        Task { _ = await analysis(for: paper) }
    }

    func delete(_ paper: Paper) {
        tasks[paper.id]?.cancel()
        files.removeAll(for: paper.id)
        analyses[paper.id] = nil
        context.delete(paper)
        try? context.save()
    }

    // MARK: Files

    func fetch(_ paper: Paper) {
        guard !files.hasPDF(paper.id), fetches[paper.id] != .working else { return }
        let id = paper.id
        fetches[id] = .working
        tasks[id] = Task { [weak self] in
            guard let self else { return }
            do {
                guard let url = paper.pdfURL else { throw SourceError.notFound }
                let file = try await ScholarlySources.downloadPDF(url)
                defer { try? FileManager.default.removeItem(at: file) }
                guard !Task.isCancelled, !paper.isDeleted else { return }
                try attach(file, to: paper)
            } catch {
                fetches[id] = .failed(error.localizedDescription)
            }
            tasks[id] = nil
        }
    }

    func analysis(for paper: Paper) async -> PaperAnalysis? {
        if let cached = analyses[paper.id] { return cached }
        guard let fresh = await files.loadAnalysis(paper.id) else { return nil }
        analyses[paper.id] = fresh
        if !paper.isDeleted {
            paper.pageCount = fresh.pageCount
            if paper.abstract == nil { paper.abstract = fresh.extracted.abstract }
        }
        return fresh
    }

    // MARK: References

    /// Finds the paper a bibliography entry names: on the shelf, in the starter collection, then online.
    func resolve(_ entry: ReferenceEntry, citedBy paper: Paper) async -> PaperMetadata? {
        if let known = shelfMatch(entry) { return known.metadata }
        if let id = ReferenceMatcher.match(entry, in: Catalog.entries.map { .init(id: $0.id, title: $0.metadata.title, firstAuthor: $0.metadata.authors.first) }) {
            return Catalog.entry(id)?.metadata
        }
        var cache = resolved[paper.id] ?? files.loadReferences(paper.id)
        if let hit = cache[entry.key] { return hit }
        var found: PaperMetadata?
        if let id = entry.arxivID { found = try? await sources.arxiv(id) }
        if found == nil, let doi = entry.doi { found = try? await sources.doi(doi) }
        if found == nil, let title = entry.title { found = await sources.search(title: title, year: entry.year) }
        guard let found else { return nil }
        cache = resolved[paper.id] ?? cache
        cache[entry.key] = found
        resolved[paper.id] = cache
        files.saveReferences(cache, for: paper.id)
        return found
    }

    func shelfMatch(_ entry: ReferenceEntry) -> Paper? {
        let all = papers()
        guard let id = ReferenceMatcher.match(entry, in: all.map { .init(id: $0.id.uuidString, title: $0.title, firstAuthor: $0.authors.first) }) else { return nil }
        return all.first { $0.id.uuidString == id }
    }

    /// The part of the cited paper that best matches what the citing sentence says about it.
    func relevantPassage(in paper: Paper, for context: String) async -> TextBlock? {
        guard files.hasPDF(paper.id), let analysis = await analysis(for: paper) else { return nil }
        return PassageSearch(analysis.blocks).top(context, limit: 1).first
    }
}
