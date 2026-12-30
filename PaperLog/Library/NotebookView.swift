import PaperCore
import SwiftData
import SwiftUI

/// Everything marked and written, paper by paper.
struct NotebookView: View {
    @Environment(Router.self) private var router
    @Environment(Library.self) private var library
    @Query private var papers: [Paper]
    @State private var query = ""
    @State private var openQuestionsOnly = false

    private func entries(_ p: Paper) -> [Annotation] {
        (p.annotations ?? []).filter { a in
            (!openQuestionsOnly || (a.kind == .question && !a.isResolved))
                && (query.isEmpty || [a.body, a.prompt ?? "", a.anchor?.quote ?? ""].contains { $0.localizedStandardContains(query) })
        }.sorted(by: Annotation.inReadingOrder)
    }

    var body: some View {
        let shown = papers.filter { !entries($0).isEmpty }.sorted { ($0.openedAt ?? .distantPast) > ($1.openedAt ?? .distantPast) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(shown) { paper in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(paper.title).font(.reading(.title2, weight: .semibold))
                            Text(paper.byline).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        ShareLink(item: NotebookExport.markdown(for: paper)) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share notes on \(paper.shortTitle)")
                    }.padding(.bottom, 8)
                    ForEach(entries(paper)) { a in
                        AnnotationRow(annotation: a, open: { router.open(paper, at: a.anchor) }, passage: { follow($0, in: paper) }) { try? library.context.save() }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 16)
                        Rule()
                    }
                    Color.clear.frame(height: 44)
                }
            }
            .padding(.horizontal, 20).padding(.top, 12)
            .frame(maxWidth: 760).frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.page)
        .overlay {
            if shown.isEmpty {
                if query.isEmpty { ContentUnavailableView(openQuestionsOnly ? "No Open Questions" : "Your Notebook Is Empty", systemImage: "text.quote", description: Text("Highlights, notes and saved answers from every paper collect here.")) }
                else { ContentUnavailableView.search(text: query) }
            }
        }
        .navigationTitle("Notebook")
        .searchable(text: $query, prompt: "Search your notes")
        .toolbar { Toggle("Open questions only", systemImage: "questionmark.circle", isOn: $openQuestionsOnly) }
    }

    private func follow(_ ref: PassageReference, in paper: Paper) {
        Task {
            guard let b = await library.analysis(for: paper)?.blocks.first(where: { $0.id == ref.block }) else { return }
            router.open(paper, at: TextAnchor(rects: [PageRect(page: b.page, rect: b.rect)], quote: b.text))
        }
    }
}
