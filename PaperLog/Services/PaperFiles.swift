import Foundation
import PaperCore
import PDFKit
import UIKit

/// PDFs and everything derived from them, on disk. PDFs live in Application Support so they are kept
/// and backed up; analyses and thumbnails live in Caches because they can be rebuilt.
nonisolated struct PaperFiles: Sendable {
    let papers: URL, derived: URL

    init(root: URL? = nil) {
        papers = (root ?? .applicationSupportDirectory).appending(path: "Papers", directoryHint: .isDirectory)
        derived = (root ?? .cachesDirectory).appending(path: "Derived", directoryHint: .isDirectory)
        for d in [papers, derived] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    }

    func pdf(_ id: UUID) -> URL { papers.appending(path: "\(id).pdf") }
    func hasPDF(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: pdf(id).path) }

    func store(_ file: URL, for id: UUID) throws {
        let target = pdf(id)
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.copyItem(at: file, to: target)
        for url in [analysis(id), thumbnail(id)] { try? FileManager.default.removeItem(at: url) }
    }

    func removeAll(for id: UUID) {
        for url in [pdf(id), analysis(id), thumbnail(id), references(id)] { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Derived

    private func analysis(_ id: UUID) -> URL { derived.appending(path: "\(id).analysis.json") }
    private func thumbnail(_ id: UUID) -> URL { derived.appending(path: "\(id).heic") }
    private func references(_ id: UUID) -> URL { derived.appending(path: "\(id).references.json") }

    @concurrent func loadAnalysis(_ id: UUID) async -> PaperAnalysis? {
        if let data = try? Data(contentsOf: analysis(id)), let a = try? JSONDecoder().decode(PaperAnalysis.self, from: data),
           a.version == PaperAnalysis.currentVersion { return a }
        guard hasPDF(id), let fresh = PaperAnalyzer.analyze(url: pdf(id)) else { return nil }
        try? JSONEncoder().encode(fresh).write(to: analysis(id), options: .atomic)
        return fresh
    }

    @concurrent func loadThumbnail(_ id: UUID) async -> UIImage? {
        if let image = UIImage(contentsOfFile: thumbnail(id).path) { return image }
        guard hasPDF(id), let page = PDFDocument(url: pdf(id))?.page(at: 0) else { return nil }
        let image = page.thumbnail(of: CGSize(width: 420, height: 560), for: .cropBox)
        try? image.heicData()?.write(to: thumbnail(id), options: .atomic)
        return image
    }

    func loadReferences(_ id: UUID) -> [String: PaperMetadata] {
        (try? Data(contentsOf: references(id))).flatMap { try? JSONDecoder().decode([String: PaperMetadata].self, from: $0) } ?? [:]
    }

    func saveReferences(_ resolved: [String: PaperMetadata], for id: UUID) {
        try? JSONEncoder().encode(resolved).write(to: references(id), options: .atomic)
    }
}
