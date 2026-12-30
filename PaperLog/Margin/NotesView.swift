import PaperCore
import SwiftUI

/// Everything thought about this paper, in the order it appears on the page.
struct NotesView: View {
    let model: ReaderModel
    @State private var filter: AnnotationKind?

    private var all: [Annotation] { _ = model.annotationStamp; return (model.paper.annotations ?? []).sorted(by: Annotation.inReadingOrder) }
    private var shown: [Annotation] { filter.map { f in all.filter { $0.kind == f } } ?? all }

    var body: some View {
        if all.isEmpty {
            ContentUnavailableView {
                Label("No Notes Yet", systemImage: "text.quote")
            } description: {
                Text("Select a passage to highlight it, write a note, or ask about it.")
            } actions: {
                Button("New Note") { model.startNote(nil) }.buttonStyle(.glass)
            }
        } else {
            ScrollViewReader { proxy in
                List {
                    ForEach(shown) { a in
                        AnnotationRow(annotation: a, open: { jump(a) }, passage: follow) { model.changed() }
                            .id(a.id)
                            .listRowBackground(model.focusedAnnotation == a.id ? Color.ink.opacity(0.07) : .clear)
                            .listRowSeparatorTint(.rule)
                            .listRowInsets(EdgeInsets(top: 14, leading: 18, bottom: 14, trailing: 18))
                            .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { model.remove(a) } }
                            .contextMenu { menu(a) }
                    }
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                .safeAreaInset(edge: .top, spacing: 0) { header }
                .onChange(of: model.focusedAnnotation, initial: true) {
                    if let id = model.focusedAnnotation { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }

    private var header: some View {
        HStack {
            Menu {
                Picker("Show", selection: $filter) {
                    Text("Everything").tag(AnnotationKind?.none)
                    Text("Highlights").tag(AnnotationKind?.some(.highlight))
                    Text("Notes").tag(AnnotationKind?.some(.note))
                    Text("Saved answers").tag(AnnotationKind?.some(.answer))
                    Text("Open questions").tag(AnnotationKind?.some(.question))
                }
            } label: {
                HStack(spacing: 4) { Text(title); Image(systemName: "chevron.down").imageScale(.small) }.font(.subheadline)
            }
            Spacer()
            ShareLink(item: NotebookExport.markdown(for: model.paper)) { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share notes")
            Menu("Add", systemImage: "plus") {
                Button("Note", systemImage: "square.and.pencil") { model.startNote(nil) }
                Button("Open Question", systemImage: "questionmark.circle") { model.startNote(nil, kind: .question) }
            }.labelStyle(.iconOnly).padding(.leading, 14)
        }
        .padding(.horizontal, 18).padding(.vertical, 8).background(Color.page)
    }

    private var title: String {
        switch filter {
        case nil: "Everything"
        case .highlight: "Highlights"
        case .note: "Notes"
        case .answer: "Saved answers"
        case .question: "Open questions"
        }
    }

    @ViewBuilder private func menu(_ a: Annotation) -> some View {
        if a.kind != .answer { Button(a.body.isEmpty ? "Add Note" : "Edit", systemImage: "square.and.pencil") { model.draft = NoteDraft(kind: a.kind, anchor: a.anchor, editing: a) } }
        if let anchor = a.anchor { Button("Ask About This", systemImage: "text.bubble") { model.ask(about: anchor, image: nil) } }
        if a.kind == .highlight {
            Picker("Color", selection: Binding(get: { a.color }, set: { a.color = $0; UserDefaults.standard.set($0.rawValue, forKey: "highlight.color"); model.changed() })) {
                ForEach(HighlightColor.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.menu)
        }
        Button("Delete", systemImage: "trash", role: .destructive) { model.remove(a) }
    }

    private func jump(_ a: Annotation) {
        model.focusedAnnotation = a.id
        if let anchor = a.anchor { model.jump(to: anchor) }
    }

    private func follow(_ ref: PassageReference) {
        guard ref.paper == "A", let b = model.analysis?.blocks.first(where: { $0.id == ref.block }) else { return }
        model.jump(to: TextAnchor(rects: [PageRect(page: b.page, rect: b.rect)], quote: b.text))
    }
}

/// One highlight, note, saved answer or question. Shared by the margin and the notebook.
struct AnnotationRow: View {
    let annotation: Annotation
    let open: () -> Void
    let passage: (PassageReference) -> Void
    let changed: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let quote = annotation.anchor?.quote, !quote.isEmpty {
                Button(action: open) {
                    Text(quote).font(.reading(annotation.kind == .highlight ? .callout : .footnote)).lineSpacing(3).lineLimit(expanded ? nil : 5)
                        .foregroundStyle(annotation.kind == .highlight ? .primary : .secondary)
                        .multilineTextAlignment(.leading)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) {
                            (annotation.kind == .highlight ? annotation.color.swatch : Color.ink.opacity(0.5)).frame(width: 3).clipShape(.capsule)
                        }
                        .contentShape(.rect)
                }.buttonStyle(.plain)
            }
            switch annotation.kind {
            case .highlight, .note:
                if !annotation.body.isEmpty { Text(annotation.body).font(.body).textSelection(.enabled) }
            case .question:
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Button(annotation.isResolved ? "Reopen" : "Mark as answered", systemImage: annotation.isResolved ? "checkmark.circle" : "circle") {
                        annotation.isResolved.toggle(); changed()
                    }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Color.ink)
                    Text(annotation.body).font(.body).foregroundStyle(annotation.isResolved ? .secondary : .primary)
                }
            case .answer:
                if let prompt = annotation.prompt { Text(prompt).font(.subheadline.weight(.semibold)) }
                if expanded { AnswerView(markdown: annotation.body) } else { Text(AnswerView.inline(annotation.body)).font(.reading(.callout)).lineLimit(5).lineSpacing(3) }
                Button(expanded ? "Less" : "More") { withAnimation { expanded.toggle() } }.font(.footnote).buttonStyle(.plain).foregroundStyle(Color.ink)
            }
            HStack(spacing: 8) {
                if annotation.anchor != nil { Text("Page \(annotation.page + 1)") }
                Text(annotation.createdAt, format: .dateTime.month(.abbreviated).day())
            }.font(.caption).foregroundStyle(.secondary)
        }
        .environment(\.openURL, OpenURLAction { url in
            guard let ref = PassageReference(url: url) else { return .systemAction }
            passage(ref)
            return .handled
        })
    }
}

struct NoteEditor: View {
    let model: ReaderModel
    let draft: NoteDraft
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isQuestion = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                if let quote = draft.anchor?.quote, !quote.isEmpty {
                    Text(quote).font(.reading(.callout)).italic().foregroundStyle(.secondary).lineLimit(5)
                        .padding(.leading, 12).overlay(alignment: .leading) { Color.ink.opacity(0.5).frame(width: 2) }
                }
                TextEditor(text: $text).font(.body).scrollContentBackground(.hidden).focused($focused).accessibilityIdentifier("note-text")
                if draft.editing == nil { Toggle("Keep as an open question", isOn: $isQuestion).font(.subheadline) }
            }
            .padding(20)
            .navigationTitle(isQuestion ? "Open Question" : "Note").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", role: .confirm, action: save).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
            .background(Color.page)
        }
        .presentationDetents([.medium, .large])
        .onAppear { text = draft.editing?.body ?? ""; isQuestion = draft.kind == .question; focused = true }
    }

    private func save() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let editing = draft.editing { editing.body = body; model.changed() } else { model.add(Annotation(isQuestion ? .question : .note, anchor: draft.anchor, body: body)) }
        dismiss()
    }
}

enum NotebookExport {
    static func markdown(for paper: Paper) -> String {
        var out = ["# \(paper.title)", paper.byline, ""]
        for a in (paper.annotations ?? []).sorted(by: Annotation.inReadingOrder) {
            if let anchor = a.anchor, !anchor.quote.isEmpty { out.append("> \(anchor.quote) (p. \(anchor.page + 1))\n") }
            switch a.kind {
            case .answer: out.append("**\(a.prompt ?? "Answer")**\n\n" + a.body.replacingOccurrences(of: #"\[([^\]]+)\]\(paperlog://[^)]+\)"#, with: "($1)", options: .regularExpression) + "\n")
            case .question: out.append("- [\(a.isResolved ? "x" : " ")] \(a.body)\n")
            case .highlight, .note: if !a.body.isEmpty { out.append(a.body + "\n") }
            }
        }
        return out.joined(separator: "\n")
    }
}
