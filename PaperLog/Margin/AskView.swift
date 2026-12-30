import PaperCore
import SwiftData
import SwiftUI

struct AskView: View {
    let model: ReaderModel
    @Bindable var companion: Companion
    @Environment(AISettings.self) private var settings
    @Environment(Router.self) private var router
    @State private var question = ""
    @State private var showsSettings = false
    @FocusState private var typing: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if companion.turns.isEmpty, companion.streaming == nil { opening }
                    ForEach(companion.turns) { turn in
                        TurnView(model: model, companion: companion, turn: turn).id(turn.id)
                    }
                    if let text = companion.streaming {
                        if text.isEmpty {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading…") }.font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            AnswerView(markdown: companion.markdown(text))
                        }
                    }
                    if let failure = companion.failure {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(failure).font(.subheadline).foregroundStyle(.secondary)
                            HStack {
                                if settings.missing != nil { Button("Settings") { showsSettings = true } }
                                if companion.turns.last?.role == .user { Button("Try Again") { companion.retry() } }
                            }.buttonStyle(.glass).font(.subheadline)
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: companion.turns.count) {
                // Bring a new question to the top and let its answer grow beneath it.
                if let last = companion.turns.last(where: { $0.role == .user }) { withAnimation { proxy.scrollTo(last.id, anchor: .top) } }
            }
            .task { if !companion.turns.isEmpty { proxy.scrollTo("end") } }
        }
        .safeAreaInset(edge: .bottom) { composer }
        .environment(\.openURL, OpenURLAction { url in
            guard let ref = PassageReference(url: url) else { return .systemAction }
            follow(ref)
            return .handled
        })
        .sheet(isPresented: $showsSettings) { SettingsView() }
    }

    private func follow(_ ref: PassageReference) {
        guard let (paper, block) = companion.resolve(ref) else { return }
        let anchor = TextAnchor(rects: [PageRect(page: block.page, rect: block.rect)], quote: block.text)
        if paper.id == model.paper.id { model.jump(to: anchor); return }
        if model.isCompact { model.showsMargin = false }
        router.follow(paper, at: anchor)
    }

    // MARK: Before the first question

    private var suggestions: [String] {
        if let other = companion.compared.first {
            return ["How do these two approaches differ?", "What does \(other.shortTitle) assume that this paper doesn’t?", "When would you choose one over the other?"]
        }
        if let a = companion.attachment {
            return a.isRegion ? ["Explain this", "Walk me through it step by step", "What should I notice here?"]
                : ["Explain this", "Walk me through a concrete example", "Why did they design it this way?", "What does this assume?"]
        }
        return ["What problem is this paper solving?", "What is the key idea?", "What assumptions does this approach make?", "Is this still relevant today?"]
    }

    @ViewBuilder private var opening: some View {
        if let missing = settings.missing {
            VStack(alignment: .leading, spacing: 12) {
                Text("Ask questions in the margin").font(.reading(.title3, weight: .semibold))
                Text("Answers cite the passages they came from. You choose the model: Apple’s on-device model, Claude, OpenAI, or one you run yourself.").font(.subheadline).foregroundStyle(.secondary)
                Text(missing).font(.subheadline).foregroundStyle(.secondary)
                Button("Choose a Model") { showsSettings = true }.buttonStyle(.glass)
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(suggestions, id: \.self) { s in
                    Button { companion.ask(s) } label: {
                        Text(s).font(.reading(.body)).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
                            .padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let a = companion.attachment {
                HStack(alignment: .top, spacing: 10) {
                    if a.isRegion, let image = a.image.flatMap(UIImage.init(data:)) {
                        Image(uiImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 4)).frame(maxWidth: 180, maxHeight: 80, alignment: .leading)
                            .accessibilityLabel("Selected region")
                    } else {
                        Text(a.anchor.quote).font(.reading(.footnote)).italic().lineLimit(3).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("Remove passage", systemImage: "xmark") { companion.attachment = nil }.labelStyle(.iconOnly).font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("attachment")
            }
            if !companion.compared.isEmpty {
                ForEach(companion.compared) { p in
                    HStack {
                        Label("With \(p.shortTitle)", systemImage: "rectangle.split.2x1").lineLimit(1)
                        Spacer()
                        if companion.canRemoveCompared { Button("Remove", systemImage: "xmark") { companion.removeCompared(p) }.labelStyle(.iconOnly).font(.caption) }
                    }.font(.footnote).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                options
                TextField(companion.turns.isEmpty ? "Ask about this paper" : "Ask a follow-up", text: $question, axis: .vertical)
                    .lineLimit(1...6).focused($typing).submitLabel(.send).onSubmit(send)
                    .accessibilityIdentifier("question")
                if companion.streaming != nil {
                    Button("Stop", systemImage: "stop.circle.fill") { companion.stop() }.labelStyle(.iconOnly).font(.title2)
                } else {
                    Button("Send", systemImage: "arrow.up.circle.fill", action: send).labelStyle(.iconOnly).font(.title2)
                        .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding(.horizontal, 12).padding(.bottom, 8)
        .onChange(of: companion.attachment) { if companion.attachment != nil, !model.isCompact { typing = true } }
    }

    private var options: some View {
        Menu("Options", systemImage: "plus") {
            Menu("Compare With…", systemImage: "rectangle.split.2x1") { CompareMenu(companion: companion) }
            if !companion.turns.isEmpty { Button("New Conversation", systemImage: "square.and.pencil") { companion.startOver() } }
            let earlier = companion.history.filter { $0.id != companion.conversation?.id }
            if !earlier.isEmpty {
                Menu("Earlier Conversations", systemImage: "clock") {
                    ForEach(earlier.prefix(12)) { c in Button(c.turns.first?.text ?? "Conversation") { companion.load(c) } }
                }
            }
            Button("Model Settings", systemImage: "gearshape") { showsSettings = true }
        }
        .labelStyle(.iconOnly).font(.body).padding(.bottom, 4)
    }

    private func send() {
        companion.ask(question)
        question = ""
        typing = false
    }
}

private struct CompareMenu: View {
    let companion: Companion
    @Environment(Library.self) private var library
    @Query(sort: \Paper.title) private var papers: [Paper]

    var body: some View {
        ForEach(papers.filter { p in p.id != companion.paper.id && library.files.hasPDF(p.id) && !companion.compared.contains { $0.id == p.id } }) { p in
            Button(p.shortTitle) { Task { await companion.compare(with: p) } }
        }
    }
}

private struct TurnView: View {
    let model: ReaderModel
    let companion: Companion
    let turn: Turn
    @State private var saved = false

    var body: some View {
        if turn.role == .user {
            VStack(alignment: .leading, spacing: 8) {
                if let anchor = turn.anchor {
                    Button { model.jump(to: anchor) } label: {
                        Text(anchor.quote.isEmpty ? "Region on page \(anchor.page + 1)" : anchor.quote)
                            .font(.reading(.footnote)).italic().lineLimit(4).multilineTextAlignment(.leading).foregroundStyle(.secondary)
                            .padding(.leading, 10)
                            .overlay(alignment: .leading) { Color.ink.opacity(0.5).frame(width: 2) }
                    }.buttonStyle(.plain)
                }
                Text(turn.text).font(.body.weight(.semibold)).textSelection(.enabled)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                AnswerView(markdown: companion.markdown(turn.text))
                HStack(spacing: 18) {
                    Button(saved ? "Saved" : "Save to Notes", systemImage: saved ? "checkmark" : "bookmark", action: save).disabled(saved)
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = companion.plain(turn.text) }
                }
                .font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain)
            }
            .task { saved = (model.paper.annotations ?? []).contains { $0.kind == .answer && $0.body == body(for: turn) } }
        }
    }

    /// Links into this paper stay live in the notebook. Links to other papers become plain text, because
    /// their labels only mean something inside this conversation.
    private func body(for turn: Turn) -> String {
        AnswerText.markdown(turn.text, label: companion.citationLabel)
            .replacingOccurrences(of: #"\[([^\]]+)\]\(paperlog://passage/[B-Z]\d+\)"#, with: "($1)", options: .regularExpression)
    }

    private func save() {
        let i = companion.turns.firstIndex(of: turn) ?? 0
        let asked = companion.turns[..<i].last { $0.role == .user }
        model.add(Annotation(.answer, anchor: asked?.anchor, body: body(for: turn), prompt: asked?.text))
        withAnimation { saved = true }
    }
}

/// Renders an answer in the reading face. Handles what models produce: paragraphs, lists and code.
struct AnswerView: View {
    let markdown: String

    private enum Piece: Hashable { case text(String), item(String, String), code(String) }

    private var pieces: [Piece] {
        var out: [Piece] = [], paragraph: [String] = [], code: [String]?
        func flush() { if !paragraph.isEmpty { out.append(.text(paragraph.joined(separator: " "))); paragraph = [] } }
        for line in markdown.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code?.append(line); continue }
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { flush() }
            else if let m = t.firstMatch(of: /^(\d{1,2}[.)]|[-*•])\s+(.*)$/) { flush(); out.append(.item(m.1.count > 1 ? String(m.1) : "•", String(m.2))) }
            else if t.hasPrefix("#") { flush(); out.append(.text("**\(t.drop { $0 == "#" || $0 == " " })**")) }
            else { paragraph.append(t) }
        }
        flush()
        if let code { out.append(.code(code.joined(separator: "\n"))) }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                switch piece {
                case .text(let s): Text(Self.inline(s))
                case .item(let marker, let s):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 18, alignment: .trailing)
                        Text(Self.inline(s))
                    }
                case .code(let s):
                    ScrollView(.horizontal, showsIndicators: false) { Text(s).font(.system(.footnote, design: .monospaced)) }
                }
            }
        }
        .font(.reading(.body)).lineSpacing(4).textSelection(.enabled)
        .accessibilityElement(children: .contain).accessibilityIdentifier("answer")
    }

    /// Passage links are set small and sans-serif, like a margin reference rather than a web link.
    static func inline(_ s: String) -> AttributedString {
        var text = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for run in text.runs where run.link?.scheme == "paperlog" {
            text[run.range].font = .footnote.weight(.medium)
            text[run.range].foregroundColor = .ink
        }
        return text
    }
}
