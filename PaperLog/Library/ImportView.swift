import PaperCore
import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    let open: (Paper) -> Void
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var found: PaperMetadata?
    @State private var file: URL?
    @State private var working = false
    @State private var problem: String?
    @State private var choosesFile = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        TextField("arXiv ID, DOI, or link", text: $input)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            .submitLabel(.search).focused($focused).onSubmit(look).font(.title3)
                            .accessibilityIdentifier("import-field")
                        if working { ProgressView() } else if !input.isEmpty, found == nil { Button("Find", action: look).fontWeight(.semibold) }
                    }
                    Rule()
                    if let problem { Text(problem).font(.subheadline).foregroundStyle(.secondary) }
                    if let found {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(found.title).font(.reading(.title2, weight: .semibold)).accessibilityIdentifier("import-title")
                            Text(AuthorFormatter.long(found.authors)).font(.subheadline)
                            Text([found.venue, found.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                Button("Read Now") { open(add()); dismiss() }.buttonStyle(.glassProminent)
                                Button("Add to Queue") { _ = add(); dismiss() }.buttonStyle(.glass)
                            }.padding(.vertical, 10)
                            if let abstract = found.abstract { Text(abstract).font(.reading(.subheadline)).lineSpacing(3) }
                            if found.pdfURL == nil, file == nil { Text("No freely available PDF was found. You can add the paper now and attach the PDF later.").font(.footnote).foregroundStyle(.secondary).padding(.top, 6) }
                        }
                    } else if !working {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("1706.03762\n10.1145/359545.359563\nhttps://raft.github.io/raft.pdf").font(.system(.footnote, design: .monospaced)).foregroundStyle(.tertiary).lineSpacing(5)
                            Button("Choose PDF File…", systemImage: "folder") { choosesFile = true }.buttonStyle(.glass)
                        }
                    }
                }.padding(24)
            }
            .background(Color.page)
            .navigationTitle("Add Paper").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } } }
            .onChange(of: input) { found = nil; file = nil; problem = nil }
            .onAppear { focused = true }
            .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.pdf]) { result in
                guard case .success(let url) = result else { return }
                run { open(try await library.importFile(url)); dismiss() }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func look() {
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty, !working else { return }
        focused = false
        let asked = input
        run {
            let result = try await library.lookUp(asked)
            if asked == input { (found, file) = result }
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        working = true
        problem = nil
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
            working = false
        }
    }

    private func add() -> Paper {
        let paper = library.add(found!)
        if let file, !library.files.hasPDF(paper.id) { try? library.attach(file, to: paper) } else { library.fetch(paper) }
        return paper
    }
}
