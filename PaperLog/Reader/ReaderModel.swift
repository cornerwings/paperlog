import Foundation
import Observation
import PaperCore
import PDFKit
import PencilKit
import SwiftUI

nonisolated struct ReadingPosition: Hashable, Sendable {
    var page: Int
    var y: CGFloat
    /// Which column, when known.
    var x: CGFloat?
}

enum MarginTab: String, CaseIterable, Identifiable {
    case ask, notes, references
    var id: Self { self }
    var title: String { rawValue.capitalized }
}

/// A tapped citation, or an entry in the reference list, and where to point its popover.
struct OpenCitation: Identifiable {
    let keys: [String]
    var mention: CitationMention?
    let rect: CGRect
    var id: String { "\(mention?.id ?? -1) \(keys)" }
}

/// State for one open paper.
@Observable final class ReaderModel {
    let paper: Paper
    let library: Library
    let companion: Companion
    private(set) var document: PDFDocument?
    private(set) var analysis: PaperAnalysis?

    var showsChrome = true
    var showsMargin = false
    var isCompact = false
    var tab = MarginTab.ask
    var citation: OpenCitation?
    var selection: TextAnchor?
    var isDrawing = false
    var isSelectingRegion = false
    /// The annotation to scroll to in the margin.
    var focusedAnnotation: UUID?
    var draft: NoteDraft?

    private(set) var page = 0
    private(set) var section: PaperSection?
    /// Where the contents list just led. On a two-column page the position alone can't say which column was meant.
    private var landed: PaperSection?
    private(set) var annotationStamp = 0
    /// Places jumped from, so any detour inside the paper can be undone.
    private(set) var returnPoints: [ReadingPosition] = []

    @ObservationIgnored weak var canvas: (any ReadingSurface)?
    @ObservationIgnored private(set) var lastPosition: ReadingPosition?
    @ObservationIgnored private var lastProgress: Double = 0
    @ObservationIgnored private let pages = PageClass()
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var initialAnchor: TextAnchor?

    init(paper: Paper, library: Library, settings: AISettings, anchor: TextAnchor? = nil) {
        self.paper = paper; self.library = library; initialAnchor = anchor
        companion = Companion(paper: paper, library: library, settings: settings)
        lastProgress = paper.progress
        page = paper.positionPage
    }

    /// Where to open, or where the other view left off.
    var savedPosition: ReadingPosition? {
        lastPosition ?? paper.positionY.map { ReadingPosition(page: paper.positionPage, y: CGFloat($0), x: paper.positionX.map { CGFloat($0) }) }
    }

    // MARK: Text or page

    var canReadAsText: Bool { !(analysis?.flow.isEmpty ?? true) }
    /// What was chosen for this paper just now, over the general setting.
    var textChoice: Bool?
    /// A figure opened by itself.
    var figure: FlowItem?

    /// Drawing and choosing a region need the printed page, and return to the text afterwards.
    func readsAsText(byDefault: Bool) -> Bool {
        canReadAsText && !isDrawing && !isSelectingRegion && (textChoice ?? (byDefault && analysis?.isScanned != true))
    }

    func showPage(at place: PageRect) {
        markReturn()
        lastPosition = ReadingPosition(page: place.page, y: min(place.rect.maxY + 30, 10_000))
        textChoice = false
    }

    func image(of anchor: TextAnchor) -> UIImage? {
        let onPage = anchor.rects.filter { $0.page == anchor.page }.map(\.rect)
        guard let first = onPage.first, let page = document?.page(at: anchor.page) as? ThemedPage else { return nil }
        return page.image(of: onPage.reduce(first) { $0.union($1) }.insetBy(dx: -10, dy: -8).intersection(page.bounds(for: .mediaBox)))
    }

    func text(in place: PageRect) -> String {
        String((document?.page(at: place.page)?.selection(for: place.rect)?.string.map(PassageText.clean) ?? "").prefix(1200))
    }

    func open() async {
        paper.openedAt = .now
        guard document == nil, library.files.hasPDF(paper.id) else { return }
        // The analysis supplies the crop, so it comes first. It is cached after the first time.
        let analysis = await library.analysis(for: paper)
        guard let document = PDFDocument(url: library.files.pdf(paper.id)) else { return }
        document.delegate = pages
        // Paper Log follows links itself, so it can show the citation or leave a way back.
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            for a in page.annotations where a.type == "Link" { page.removeAnnotation(a) }
        }
        self.analysis = analysis
        self.document = document
        companion.analysis = analysis
        paper.pageCount = document.pageCount
        if let anchor = initialAnchor {
            initialAnchor = nil
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                canvas?.go(to: anchor)
            }
        }
    }

    // MARK: Position

    func moved(to position: ReadingPosition, progress: Double, pageCount: Int, section known: PaperSection? = nil) {
        lastPosition = position
        lastProgress = progress
        if page != position.page { page = position.page }
        // Glancing at a first page isn't reading. Turning to the second is.
        if position.page >= 1, paper.status == .queue { paper.status = .reading }
        if let l = landed, l.page != position.page || abs(l.y - position.y) > 60 { landed = nil }
        let here = landed ?? known ?? analysis?.section(page: position.page, y: position.y)
        if here != section { section = here }
        if Date.now.timeIntervalSince(lastSave) > 2 { savePosition() }
    }

    func savePosition() {
        guard let lastPosition, !paper.isDeleted, document != nil else { return }
        lastSave = .now
        paper.positionPage = lastPosition.page
        paper.positionY = Double(lastPosition.y)
        paper.positionX = lastPosition.x.map { Double($0) }
        paper.progress = lastProgress
        paper.sectionTitle = section.map { [$0.number, $0.title].compactMap { $0 }.joined(separator: " ") }
        try? library.context.save()
    }

    // MARK: Moving around

    func jump(to anchor: TextAnchor) { markReturn(); canvas?.go(to: anchor) }
    func jump(to section: PaperSection) { markReturn(); landed = section; canvas?.go(to: section) }
    func jump(to position: ReadingPosition) { markReturn(); canvas?.go(to: position) }

    private func markReturn() {
        guard let lastPosition, returnPoints.last != lastPosition else { return }
        returnPoints.append(lastPosition)
        if returnPoints.count > 20 { returnPoints.removeFirst() }
    }

    func goBack() {
        guard let point = returnPoints.popLast() else { return }
        canvas?.go(to: point)
    }

    func dismissReturn() { returnPoints = [] }

    func toggleChrome() {
        withAnimation(.easeInOut(duration: 0.22)) { showsChrome.toggle() }
    }

    func show(_ tab: MarginTab) {
        self.tab = tab
        showsMargin = true
    }

    func open(_ mention: CitationMention, at rect: CGRect) { open(OpenCitation(keys: mention.keys, mention: mention, rect: rect)) }

    func open(_ opened: OpenCitation) {
        guard isCompact, showsMargin else { citation = opened; return }
        // A phone shows one sheet at a time.
        showsMargin = false
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            citation = opened
        }
    }

    func follow(_ link: PaperLink) {
        switch link.target {
        case .page(let page, let point): jump(to: ReadingPosition(page: page, y: point.y, x: point.x > 0 ? point.x : nil))
        case .url(let url): UIApplication.shared.open(url)
        }
    }

    // MARK: Annotations

    func annotations(on page: Int) -> [Annotation] {
        (paper.annotations ?? []).filter { a in a.anchor?.rects.contains { $0.page == page } ?? false }
    }

    func annotation(at p: CGPoint, page: Int, reach: CGFloat) -> Annotation? {
        annotations(on: page).filter { a in
            a.anchor?.rects.contains { $0.page == page && $0.rect.insetBy(dx: -reach, dy: -reach / 3).contains(p) } ?? false
        }.max { $0.createdAt < $1.createdAt }
    }

    @discardableResult func add(_ annotation: Annotation) -> Annotation {
        library.context.insert(annotation)
        annotation.paper = paper
        changed()
        return annotation
    }

    func addHighlight(_ anchor: TextAnchor) {
        let raw = UserDefaults.standard.string(forKey: "highlight.color") ?? ""
        add(Annotation(.highlight, anchor: anchor, color: HighlightColor(rawValue: raw) ?? .amber))
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func startNote(_ anchor: TextAnchor?, kind: AnnotationKind = .note) { draft = NoteDraft(kind: kind, anchor: anchor) }

    func remove(_ annotation: Annotation) {
        library.context.delete(annotation)
        changed()
    }

    func changed() {
        try? library.context.save()
        annotationStamp += 1
    }

    func reveal(_ annotation: Annotation) {
        focusedAnnotation = annotation.id
        show(.notes)
    }

    // MARK: Ink

    func ink(on page: Int) -> Data? { paper.ink?.first { $0.page == page }?.drawing }

    func saveInk(_ drawing: PKDrawing, page: Int) {
        let existing = paper.ink?.first { $0.page == page }
        if drawing.strokes.isEmpty {
            if let existing { library.context.delete(existing) }
        } else if let existing {
            existing.drawing = drawing.dataRepresentation()
        } else {
            let ink = InkPage(page: page, drawing: drawing.dataRepresentation())
            library.context.insert(ink)
            ink.paper = paper
        }
        try? library.context.save()
    }

    // MARK: Asking

    func ask(about anchor: TextAnchor, image: UIImage?, isRegion: Bool = false) {
        companion.attach(anchor, image: image?.jpegData(compressionQuality: 0.8), isRegion: isRegion)
        show(.ask)
    }
}

struct NoteDraft: Identifiable {
    let id = UUID()
    var kind: AnnotationKind
    var anchor: TextAnchor?
    var editing: Annotation?
}

private nonisolated final class PageClass: NSObject, PDFDocumentDelegate {
    func classForPage() -> AnyClass { ThemedPage.self }
}

nonisolated enum PassageText {
    /// Selected PDF text, as prose.
    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"(?<=\p{L})-\s*\n\s*(?=\p{Ll})"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

extension PaperAnalysis {
    /// The left and right edges of the text column under a point.
    func column(at p: CGPoint, page: Int) -> CGRect? {
        let here = blocks.filter { $0.page == page && $0.kind != .heading && $0.rect.minX - 8 <= p.x && $0.rect.maxX + 8 >= p.x }
        guard let nearest = here.min(by: { abs($0.rect.midY - p.y) < abs($1.rect.midY - p.y) }) else { return nil }
        // A short paragraph is narrower than its column, so widen to its neighbours.
        let peers = here.filter { abs($0.rect.minX - nearest.rect.minX) < 24 && $0.rect.width < nearest.rect.width * 1.6 + 60 }
        return peers.map(\.rect).reduce(nearest.rect) { $0.union($1) }
    }
}
