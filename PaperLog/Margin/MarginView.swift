import PaperCore
import SwiftUI

/// The margin beside the paper: questions, notes and references. A side panel on iPad, a sheet on iPhone.
struct MarginView: View {
    @Bindable var model: ReaderModel
    @State private var detent = PresentationDetent.medium

    var body: some View {
        VStack(spacing: 0) {
            Picker("Margin", selection: $model.tab) {
                ForEach(MarginTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10)
            switch model.tab {
            case .ask: AskView(model: model, companion: model.companion)
            case .notes: NotesView(model: model)
            case .references: ReferencesView(model: model)
            }
        }
        .background(Color.page)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationDragIndicator(.visible)
        // Follow a link into the page and the sheet makes room for it.
        .onChange(of: model.returnPoints) { detent = .medium }
    }
}

struct ReferencesView: View {
    let model: ReaderModel
    @Environment(Library.self) private var library
    @State private var open: ReferenceEntry?
    @State private var query = ""

    private var entries: [ReferenceEntry] {
        let all = model.analysis?.references ?? []
        return query.isEmpty ? all : all.filter { $0.text.localizedStandardContains(query) }
    }

    var body: some View {
        if let open {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Button("All References", systemImage: "chevron.backward") { self.open = nil }.font(.subheadline)
                    ReferenceDetail(model: model, entry: open).id(open.key)
                }.padding(18)
            }
        } else if model.analysis?.references.isEmpty ?? true {
            ContentUnavailableView("No References Found", systemImage: "list.number", description: Text("Paper Log couldn’t find a reference list in this PDF."))
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        Button { open = entry } label: { row(entry) }.buttonStyle(.plain)
                        Rule()
                    }
                }.padding(.horizontal, 18)
            }
            .safeAreaInset(edge: .top) {
                TextField("Filter references", text: $query).textFieldStyle(.plain).font(.subheadline)
                    .padding(.horizontal, 18).padding(.vertical, 8).background(Color.page)
            }
        }
    }

    private func row(_ e: ReferenceEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(e.key.first?.isLowercase == true ? "" : e.key).font(.footnote).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 24, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.title ?? e.text).font(.reading(.callout)).lineLimit(3)
                Text([e.authors, e.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                if library.shelfMatch(e) != nil { Label("In your library", systemImage: "checkmark").font(.footnote).foregroundStyle(Color.ink) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11).contentShape(.rect)
    }
}
