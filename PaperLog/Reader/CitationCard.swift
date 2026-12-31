import PaperCore
import SwiftUI

/// What a citation points to: the work, why it is cited here, and what to do about it.
struct CitationCard: View {
    let model: ReaderModel
    let keys: [String]
    var mention: CitationMention?
    @State private var selected: String?

    private var key: String { selected ?? keys.first ?? "" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if keys.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(keys, id: \.self) { k in
                                Button(ReferenceEntry.label(k)) { selected = k }
                                    .font(.subheadline.weight(k == key ? .semibold : .regular)).monospacedDigit()
                                    .foregroundStyle(k == key ? Color.ink : .secondary)
                                    .padding(.trailing, 10).padding(.vertical, 6)
                            }
                        }
                    }
                }
                if let entry = model.analysis?.reference(key) { ReferenceDetail(model: model, entry: entry, mention: mention).id(key) }
            }
            .padding(24)
        }
        .accessibilityIdentifier("citation")
    }
}

struct ReferenceDetail: View {
    let model: ReaderModel
    let entry: ReferenceEntry
    var mention: CitationMention?

    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.openURL) private var openURL
    @State private var found: PaperMetadata?
    @State private var searching = true
    @State private var shelf: Paper?
    @State private var passage: TextBlock?
    @State private var expanded = false

    private var mentions: [CitationMention] { model.analysis?.mentions(of: entry.key) ?? [] }
    private var why: CitationMention? { mention?.keys.contains(entry.key) == true ? mention : mentions.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            actions
            if let why, !why.context.isEmpty { cited(why) }
            if let passage, let shelf {
                VStack(alignment: .leading, spacing: 8) {
                    Eyebrow("Related passage in \(shelf.shortTitle)")
                    Button { leave { router.follow(shelf, at: TextAnchor(rects: [PageRect(page: passage.page, rect: passage.rect)], quote: passage.text)) } } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(passage.text).font(.reading(.subheadline)).lineSpacing(3).lineLimit(7).multilineTextAlignment(.leading)
                            Text("Page \(passage.page + 1)").font(.footnote).foregroundStyle(Color.ink)
                        }.contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            }
            if let abstract = found?.abstract ?? shelf?.abstract {
                VStack(alignment: .leading, spacing: 8) {
                    Eyebrow("Abstract")
                    Text(abstract).font(.reading(.subheadline)).lineSpacing(3).lineLimit(expanded ? nil : 6)
                        .onTapGesture { withAnimation { expanded.toggle() } }
                        .accessibilityHint("Tap to read more")
                }
            }
            if found != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow("As printed")
                    Text(entry.key.first?.isLowercase == true ? entry.text : "[\(entry.key)] \(entry.text)").font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
        .task(id: entry.key) { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(found?.title ?? entry.title ?? entry.text)
                .font(.reading(.title3, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("citation-title")
            if let authors = found.map({ AuthorFormatter.long($0.authors) }) ?? entry.authors, !authors.isEmpty {
                Text(authors).font(.subheadline)
            }
            let place = [found?.venue, (found?.year ?? entry.year).map(String.init)].compactMap { $0 }.joined(separator: " · ")
            if !place.isEmpty { Text(place).font(.subheadline).foregroundStyle(.secondary) }
            if searching {
                HStack(spacing: 7) { ProgressView().controlSize(.mini); Text("Looking up this paper…") }.font(.footnote).foregroundStyle(.secondary)
            } else if found == nil {
                Text("Not found in arXiv, OpenAlex or Crossref. Shown as printed.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            if shelf != nil || found != nil {
                Button("Read", systemImage: "book") { read() }.buttonStyle(.glassProminent)
                if let shelf {
                    Label(shelf.status == .queue ? "In your queue" : shelf.status.title, systemImage: "checkmark").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Button("Add to Queue", systemImage: "plus") { enqueue() }.buttonStyle(.glass)
                }
            }
            Spacer(minLength: 0)
            Menu("More", systemImage: "ellipsis") {
                Button("Ask Why It’s Cited", systemImage: "text.bubble") { ask() }
                if shelf != nil, let shelf, library.files.hasPDF(shelf.id) {
                    Button("Ask Across Both Papers", systemImage: "rectangle.split.2x1") { compare(shelf) }
                }
                Button("Show in References", systemImage: "list.number") {
                    leave { model.jump(to: TextAnchor(rects: [entry.location], quote: entry.text)) }
                }
                if let url = found?.landingURL ?? entry.url { Button("Open in Browser", systemImage: "safari") { openURL(url) } }
            }
            .labelStyle(.iconOnly).buttonStyle(.glass)
        }
        .lineLimit(1)
    }

    private func cited(_ m: CitationMention) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow("Why it’s cited here")
            Text(m.context).font(.reading(.callout)).italic().lineSpacing(4)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Color.ink.opacity(0.5).frame(width: 2) }
            let others = mentions.filter { $0.id != m.id }
            if !others.isEmpty {
                HStack(spacing: 12) {
                    Text("Also cited on").foregroundStyle(.secondary)
                    ForEach(others.prefix(5)) { o in
                        Button("p. \(o.page + 1)") {
                            leave { model.jump(to: TextAnchor(rects: o.rects.map { PageRect(page: o.page, rect: $0) }, quote: o.context)) }
                        }
                    }
                }.font(.footnote)
            }
        }
    }

    // MARK: Actions

    private func load() async {
        shelf = library.shelfMatch(entry)
        found = await library.resolve(entry, citedBy: model.paper)
        searching = false
        if shelf == nil, let found { shelf = library.existing(found) }
        if let shelf, let why { passage = await library.relevantPassage(in: shelf, for: why.context) }
    }

    /// Closes the popover, and on iPhone the sheet, before going somewhere.
    private func leave(_ then: @escaping () -> Void) {
        let wasOpen = model.citation != nil || (model.isCompact && model.showsMargin)
        model.citation = nil
        if model.isCompact { model.showsMargin = false }
        guard wasOpen else { then(); return }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            then()
        }
    }

    private func read() {
        guard let paper = shelf ?? found.map({ library.add($0) }) else { return }
        leave { router.follow(paper) }
    }

    private func enqueue() {
        guard let found else { return }
        let paper = library.add(found)
        library.fetch(paper)
        withAnimation { shelf = paper }
    }

    private func ask() {
        guard let why else { return }
        let anchor = TextAnchor(rects: why.rects.map { PageRect(page: why.page, rect: $0) }, quote: why.context)
        leave {
            model.companion.attach(anchor, image: nil, isRegion: false)
            model.show(.ask)
            model.companion.ask("Why does this paper cite “\(found?.title ?? entry.title ?? entry.text)”, and what does it take from it?")
        }
    }

    private func compare(_ other: Paper) {
        leave {
            Task {
                if !model.companion.compared.contains(where: { $0.id == other.id }), !model.companion.turns.isEmpty { model.companion.startOver() }
                await model.companion.compare(with: other)
                model.show(.ask)
            }
        }
    }
}
