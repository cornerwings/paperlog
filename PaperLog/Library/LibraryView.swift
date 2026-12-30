import PaperCore
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    var collection: PaperCollection?
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Query private var papers: [Paper]
    @Query(sort: \PaperCollection.order) private var collections: [PaperCollection]
    @State private var query = ""
    @State private var filter: PaperCollection?
    @State private var sort = Sort.recent
    @State private var showsImport = false
    @State private var showsSettings = false
    @State private var details: Paper?
    @State private var problem: String?

    enum Sort: String, CaseIterable, Identifiable {
        case recent, title, author, year
        var id: Self { self }
        var title: String {
            switch self {
            case .recent: "Recent"
            case .title: "Title"
            case .author: "Author"
            case .year: "Year"
            }
        }
    }

    private var visible: [Paper] {
        let scope = collection ?? filter
        return papers.filter { p in
            (scope == nil || p.collections?.contains { $0.id == scope?.id } == true) && (query.isEmpty || p.matches(query))
        }
    }

    private func shelf(_ status: ReadingStatus) -> [Paper] {
        visible.filter { $0.status == status }.sorted { a, b in
            switch sort {
            case .recent: (status == .queue ? a.addedAt : a.openedAt ?? a.addedAt) > (status == .queue ? b.addedAt : b.openedAt ?? b.addedAt)
            case .title: a.title.localizedStandardCompare(b.title) == .orderedAscending
            case .author: AuthorFormatter.surname(a.authors.first ?? "") < AuthorFormatter.surname(b.authors.first ?? "")
            case .year: (a.year ?? 0) > (b.year ?? 0)
            }
        }
    }

    var body: some View {
        List {
            ForEach(ReadingStatus.allCases) { status in
                let shelf = shelf(status)
                if !shelf.isEmpty {
                    Section {
                        ForEach(shelf) { paper in
                            Button { router.open(paper) } label: {
                                if status == .reading { ReadingRow(paper: paper) } else { PaperRow(paper: paper) }
                            }
                            .buttonStyle(.plain)
                            .paperActions(paper, details: $details)
                            .listRowBackground(Color.clear)
                            .listRowSeparatorTint(.rule)
                            .listRowInsets(EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20))
                        }
                    } header: {
                        Text(status.title).font(.footnote.weight(.medium)).foregroundStyle(Color(uiColor: .secondaryLabel))
                    }
                    .listSectionSeparator(.hidden, edges: .top)
                }
            }
        }
        .listStyle(.plain)
        .frame(maxWidth: 960)
        .frame(maxWidth: .infinity, alignment: .leading)
        .scrollContentBackground(.hidden)
        .background(Color.page)
        .overlay { empty }
        .navigationTitle(collection?.name ?? "Library")
        .searchable(text: $query, prompt: "Title, author, venue or year")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu("Filter and sort", systemImage: "line.3.horizontal.decrease") {
                    if collection == nil {
                        Picker("Collection", selection: $filter) {
                            Text("All Papers").tag(PaperCollection?.none)
                            ForEach(collections) { Text($0.name).tag(PaperCollection?.some($0)) }
                        }
                    }
                    Picker("Sort by", selection: $sort) { ForEach(Sort.allCases) { Text($0.title).tag($0) } }.pickerStyle(.menu)
                    Divider()
                    Button("Settings", systemImage: "gearshape") { showsSettings = true }
                }
                Button("Add Paper", systemImage: "plus") { showsImport = true }
            }
        }
        .sheet(isPresented: $showsImport) { ImportView { router.open($0) } }
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .sheet(item: $details) { PaperDetails(paper: $0) }
        .dropDestination(for: URL.self) { urls, _ in
            Task { for url in urls { do { _ = try await library.importFile(url) } catch { problem = error.localizedDescription } } }
            return true
        }
        .alert("Couldn’t add that file", isPresented: .init(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(problem ?? "") }
    }

    @ViewBuilder private var empty: some View {
        if visible.isEmpty {
            if query.isEmpty {
                ContentUnavailableView("No Papers Here", systemImage: "doc.text", description: Text("Add one by arXiv ID, DOI, link or PDF, or pick something from Discover."))
            } else {
                ContentUnavailableView.search(text: query)
            }
        }
    }
}

/// A paper in progress, with its first page and where you stopped.
struct ReadingRow: View {
    let paper: Paper
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        HStack(alignment: .top, spacing: width == .compact ? 16 : 24) {
            PageThumbnail(paper: paper).frame(width: width == .compact ? 76 : 108)
            VStack(alignment: .leading, spacing: 6) {
                Text(paper.title).font(.reading(width == .compact ? .title3 : .title2, weight: .semibold)).multilineTextAlignment(.leading)
                Text(paper.byline).font(.subheadline).foregroundStyle(.secondary)
                if width != .compact, let abstract = paper.abstract {
                    Text(abstract).font(.reading(.subheadline)).foregroundStyle(.secondary).lineSpacing(2).lineLimit(2).padding(.top, 4)
                }
                VStack(alignment: .leading, spacing: 7) {
                    ProgressLine(value: paper.progress).frame(maxWidth: 260)
                    Text(place).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }.padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var place: String {
        guard paper.pageCount > 0 else { return "Not started" }
        return ["Page \(paper.positionPage + 1) of \(paper.pageCount)", paper.sectionTitle].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Set like an entry in a journal's table of contents.
struct PaperRow: View {
    let paper: Paper
    @Environment(Library.self) private var library

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(paper.title).font(.reading(.title3)).multilineTextAlignment(.leading)
                Text([AuthorFormatter.short(paper.authors), paper.venue].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                state
            }
            Spacer(minLength: 0)
            Text(paper.year.map(String.init) ?? "").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var state: some View {
        switch library.fetches[paper.id] {
        case .working: Text("Downloading…").font(.footnote).foregroundStyle(.secondary)
        case .failed: Text("Not downloaded").font(.footnote).foregroundStyle(.secondary)
        case nil: EmptyView()
        }
    }
}

struct ProgressLine: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.rule)
                Capsule().fill(Color.ink).frame(width: g.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 2.5)
        .accessibilityElement().accessibilityLabel("Progress").accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
    }
}

struct PageThumbnail: View {
    let paper: Paper
    @Environment(Library.self) private var library
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.white
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .aspectRatio(8.5 / 11, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 3))
        .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.rule, lineWidth: 1) }
        .task(id: library.filesVersion) { if image == nil { image = await library.files.loadThumbnail(paper.id) } }
        .accessibilityHidden(true)
    }
}

private struct PaperActions: ViewModifier {
    let paper: Paper
    @Binding var details: Paper?
    @Environment(Library.self) private var library
    @Query(sort: \PaperCollection.order) private var collections: [PaperCollection]
    @State private var confirmsDelete = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Button("Details", systemImage: "info.circle") { details = paper }
                Section {
                    ForEach(ReadingStatus.allCases.filter { $0 != paper.status }) { s in
                        Button("Move to \(s.title)") { withAnimation { paper.status = s } }
                    }
                }
                Menu("Collections", systemImage: "folder") {
                    ForEach(collections) { c in
                        Toggle(c.name, isOn: Binding(get: { paper.collections?.contains { $0.id == c.id } ?? false }, set: { on in
                            if on { paper.collections = (paper.collections ?? []) + [c] } else { paper.collections?.removeAll { $0.id == c.id } }
                        }))
                    }
                }
                Button("Remove from Library", systemImage: "trash", role: .destructive) { confirmsDelete = true }
            }
            .swipeActions(edge: .leading) {
                if paper.status != .finished { Button("Finished", systemImage: "checkmark") { withAnimation { paper.status = .finished } }.tint(.ink) }
            }
            .swipeActions { Button("Remove", systemImage: "trash") { confirmsDelete = true }.tint(.red) }
            .confirmationDialog("Remove “\(paper.shortTitle)”?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Remove Paper", role: .destructive) { withAnimation { library.delete(paper) } }
            } message: { Text("Its highlights, notes and conversations will be deleted too.") }
    }
}

extension View {
    func paperActions(_ paper: Paper, details: Binding<Paper?>) -> some View { modifier(PaperActions(paper: paper, details: details)) }
}

/// The paper's front matter. Extracted metadata is sometimes wrong, so all of it can be corrected.
struct PaperDetails: View {
    @Bindable var paper: Paper
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false

    var body: some View {
        NavigationStack {
            Group {
                if editing { form } else { reading }
            }
            .background(Color.page)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(editing ? "Back" : "Edit") { withAnimation { editing.toggle() } } }
                ToolbarItem(placement: .confirmationAction) { Button("Done", role: .confirm) { dismiss() } }
            }
        }
    }

    private var reading: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(paper.title).font(.reading(.title, weight: .semibold))
                Text(ListFormatter.localizedString(byJoining: paper.authors)).font(.body)
                Text([paper.venue, paper.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                if let note = paper.catalogID.flatMap(Catalog.entry)?.note { Text(note).font(.reading(.body)).italic() }
                if let abstract = paper.abstract { Eyebrow("Abstract").padding(.top, 8); Text(abstract).font(.reading(.body)).lineSpacing(5).textSelection(.enabled) }
                if let url = paper.landingURL ?? paper.pdfURL { Link(url.host() ?? "Source", destination: url).font(.subheadline).padding(.top, 8) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(28)
        }
    }

    private var form: some View {
        Form {
            TextField("Title", text: $paper.title, axis: .vertical)
            TextField("Authors, separated by commas", text: Binding(get: { paper.authors.joined(separator: ", ") }, set: { paper.authors = $0.components(separatedBy: ", ") }), axis: .vertical)
            TextField("Venue", text: Binding(get: { paper.venue ?? "" }, set: { paper.venue = $0.isEmpty ? nil : $0 }))
            TextField("Year", text: Binding(get: { paper.year.map(String.init) ?? "" }, set: { paper.year = Int($0) })).keyboardType(.numberPad)
            Section("Abstract") { TextField("Abstract", text: Binding(get: { paper.abstract ?? "" }, set: { paper.abstract = $0.isEmpty ? nil : $0 }), axis: .vertical) }
        }.scrollContentBackground(.hidden)
    }
}
