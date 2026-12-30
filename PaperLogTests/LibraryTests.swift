import CoreGraphics
import Foundation
import PaperCore
import PencilKit
import SwiftData
import Testing
@testable import PaperLog

@MainActor func makeLibrary(_ fetch: @escaping ScholarlySources.Fetch = { _ in throw SourceError.notFound }) throws -> Library {
    let schema = Schema([Paper.self, PaperCollection.self, Annotation.self, InkPage.self, Conversation.self])
    let container = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    return Library(context: ModelContext(container), files: PaperFiles(root: root), sources: ScholarlySources(fetch: fetch))
}

/// A one-page PDF with real text.
func makePDF(_ lines: [String]) -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).pdf")
    try! UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792)).writePDF(to: url) { c in
        c.beginPage()
        for (i, l) in lines.enumerated() {
            (l as NSString).draw(at: CGPoint(x: 72, y: 72 + CGFloat(i) * 24), withAttributes: [.font: UIFont(name: "TimesNewRomanPSMT", size: i == 0 ? 20 : 11)!])
        }
    }
    return url
}

@Suite struct LibraryTests {
    @Test func seedsOnceWithCollections() throws {
        let library = try makeLibrary(), defaults = UserDefaults(suiteName: UUID().uuidString)!
        library.seedIfNeeded(defaults: defaults)
        #expect(library.papers().count == 10)
        guard let dynamo = library.papers().first(where: { $0.catalogID == "dynamo" }) else { Issue.record("Dynamo is missing"); return }
        #expect(Set(dynamo.collections?.map(\.name) ?? []) == ["Distributed Systems", "Databases"])
        library.delete(dynamo)
        library.seedIfNeeded(defaults: defaults)
        #expect(library.papers().count == 9, "a removed paper stays removed")
    }

    @Test func doesNotDuplicate() throws {
        let library = try makeLibrary()
        let a = library.add(Catalog.entry("attention")!)
        let b = library.add(PaperMetadata(title: "Attention is all you need", arxivID: "1706.03762"))
        #expect(a.id == b.id && library.papers().count == 1)
    }

    @Test func importsAndDeletesFiles() async throws {
        let library = try makeLibrary()
        let paper = try await library.importFile(makePDF(["Notes on Quorum Systems", "Some body text that follows the title of this paper."]))
        #expect(paper.title == "Notes on Quorum Systems")
        #expect(library.files.hasPDF(paper.id))
        let id = paper.id
        library.delete(paper)
        #expect(!library.files.hasPDF(id) && library.papers().isEmpty)
    }

    @Test func rejectsNonPDFs() async throws {
        let library = try makeLibrary()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).pdf")
        try Data("<html>".utf8).write(to: file)
        await #expect(throws: SourceError.self) { _ = try await library.importFile(file) }
        #expect(library.papers().isEmpty)
    }

    @Test func searchesMetadata() {
        let p = Paper(Catalog.entry("spanner")!.metadata)
        #expect(p.matches("corbett 2012") && p.matches("truetime") == false && p.matches("globally distributed") && !p.matches("raft"))
        #expect(p.shortTitle == "Spanner")
    }

    @Test func deletingAPaperRemovesItsNotes() throws {
        let library = try makeLibrary()
        let paper = library.add(Catalog.entry("raft")!)
        let note = Annotation(.note, anchor: nil, body: "x")
        library.context.insert(note); note.paper = paper
        try library.context.save()
        library.delete(paper)
        #expect(try library.context.fetchCount(FetchDescriptor<Annotation>()) == 0)
    }
}

@Suite struct AnnotationTests {
    @Test func ordersByPlaceInPaper() {
        func at(_ page: Int, _ y: CGFloat) -> Annotation { Annotation(.highlight, anchor: TextAnchor(rects: [PageRect(page: page, rect: CGRect(x: 0, y: y, width: 9, height: 9))], quote: "\(page)/\(y)")) }
        let sorted = [at(2, 50), at(0, 100), at(0, 700), Annotation(.note, anchor: nil)].sorted(by: Annotation.inReadingOrder)
        #expect(sorted.map(\.page) == [0, 0, 2, .max])
        #expect(sorted[0].y > sorted[1].y)
        #expect(sorted[0].anchor?.quote == "0/700.0")
    }

    @Test func exportsMarkdown() throws {
        let library = try makeLibrary(), paper = library.add(Catalog.entry("raft")!)
        for a in [Annotation(.highlight, anchor: TextAnchor(rects: [PageRect(page: 2, rect: .zero)], quote: "Strong leader")),
                  Annotation(.answer, anchor: nil, body: "Because [p. 3](paperlog://passage/A9).", prompt: "Why?")] { library.context.insert(a); a.paper = paper }
        let text = NotebookExport.markdown(for: paper)
        #expect(text.contains("> Strong leader (p. 3)") && text.contains("Because (p. 3).") && !text.contains("paperlog://"))
    }
}

@Suite struct TrailTests {
    @Test func followsAndReturns() {
        let router = Router(), papers = ["dynamo", "chord", "clocks"].map { Paper(Catalog.entry($0)!.metadata) }
        router.open(papers[0]); router.follow(papers[1]); router.follow(papers[2])
        #expect(router.trail.map(\.paperID) == papers.map(\.id))
        router.follow(papers[1])
        #expect(router.trail.count == 2, "going back to a paper on the trail returns to it")
        router.returnTo(router.trail[0])
        #expect(router.trail.map(\.paperID) == [papers[0].id])
    }
}

@Suite struct CompanionTests {
    @Test func labelsComparedPapersAndDropsUnknownPassages() async throws {
        let library = try makeLibrary()
        let a = library.add(PaperMetadata(title: "First")), b = library.add(PaperMetadata(title: "Second: a sequel"))
        for p in [a, b] { try library.attach(makePDF(["A Title of This Paper", "A sentence long enough to be kept as a passage in the analysis."]), to: p) }
        let companion = Companion(paper: a, library: library, settings: AISettings(defaults: UserDefaults(suiteName: UUID().uuidString)!))
        companion.analysis = await library.analysis(for: a)
        await companion.compare(with: b)
        let block = try #require(companion.analysis?.blocks.last?.id)
        #expect(companion.markdown("X [[A\(block)]] [[B\(block)]] [[C1]]") == "X [p. 1](paperlog://passage/A\(block)) [Second, p. 1](paperlog://passage/B\(block))")
        let provider = OpenAIProvider(model: "m", apiKey: nil)
        let request = companion.request(for: provider, analysis: companion.analysis!)
        #expect(request.grounding.contains("Paper A: First") && request.grounding.contains("Paper B: Second"))
    }

    @Test func conversationsPersist() throws {
        let library = try makeLibrary(), paper = library.add(Catalog.entry("raft")!)
        let c = Conversation()
        library.context.insert(c); c.paper = paper
        c.turns = [Turn(role: .user, text: "Why?"), Turn(role: .assistant, text: "Because.")]
        let companion = Companion(paper: paper, library: library, settings: AISettings(defaults: UserDefaults(suiteName: UUID().uuidString)!))
        #expect(companion.turns.map(\.text) == ["Why?", "Because."])
    }
}

@Suite struct RenderingTests {
    /// A blank page must come out in exactly the canvas colour in every theme.
    @Test(arguments: [ReadingTheme.light, .paper, .dark]) func drawsThemes(_ theme: ReadingTheme) throws {
        let page = ThemedPage()
        page.setBounds(CGRect(x: 0, y: 0, width: 20, height: 20), for: .mediaBox)
        ThemedPage.theme = theme
        defer { ThemedPage.theme = .light }
        var pixel = [UInt8](repeating: 0, count: 4)
        let c = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        page.draw(with: .mediaBox, to: c)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        theme.background.getRed(&r, green: &g, blue: &b, alpha: nil)
        #expect(abs(Int(pixel[0]) - Int(r * 255)) <= 2 && abs(Int(pixel[1]) - Int(g * 255)) <= 2 && abs(Int(pixel[2]) - Int(b * 255)) <= 2, "blank paper matches the canvas, so pages have no edges")
    }
}
