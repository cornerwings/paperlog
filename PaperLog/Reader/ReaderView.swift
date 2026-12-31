import PaperCore
import SwiftUI
import UniformTypeIdentifiers

struct ReaderTrail: View {
    let root: ReaderRoute
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.path) {
            ReaderView(route: root)
                .navigationDestination(for: ReaderRoute.self) { ReaderView(route: $0) }
        }
        .tint(.ink)
    }
}

struct ReaderView: View {
    let route: ReaderRoute
    @Environment(Library.self) private var library
    @Environment(AISettings.self) private var settings
    @State private var model: ReaderModel?

    var body: some View {
        Group {
            if let model { ReaderScreen(model: model, route: route) } else { Color.page.ignoresSafeArea() }
        }
        .task {
            guard model == nil, let paper = library.paper(route.paperID) else { return }
            let m = ReaderModel(paper: paper, library: library, settings: settings, anchor: route.anchor)
            model = m
            library.fetch(paper)
            await m.open()
        }
    }
}

private struct ReaderScreen: View {
    @Bindable var model: ReaderModel
    let route: ReaderRoute
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.colorScheme) private var system
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase
    @AppStorage("theme") private var themeChoice = ReadingTheme.automatic
    @AppStorage("trimsMargins") private var trimsMargins = true
    @AppStorage("marksCitations") private var marksCitations = true
    @AppStorage("readsAsText") private var prefersText = UIDevice.current.userInterfaceIdiom == .phone
    @AppStorage("textScale") private var textScale = 1.0
    @State private var showsContents = false
    @State private var showsAppearance = false

    private var theme: ReadingTheme { themeChoice.resolved(system) }
    private var showsText: Bool { model.readsAsText(byDefault: prefersText) }

    var body: some View {
        ZStack {
            Color(uiColor: theme.background).ignoresSafeArea()
            if model.document != nil, showsText {
                TextCanvas(model: model, theme: theme, annotationStamp: model.annotationStamp, marksCitations: marksCitations, scale: textScale)
                    .overlay(alignment: .topLeading) { citationAnchor }
                    .ignoresSafeArea(edges: .vertical)
            } else if model.document != nil {
                PDFCanvas(model: model, theme: theme, annotationStamp: model.annotationStamp, isDrawing: model.isDrawing,
                          marksCitations: marksCitations, trimsMargins: trimsMargins)
                    .overlay(alignment: .topLeading) { citationAnchor }
                    .overlay { if model.isSelectingRegion { RegionSelector(model: model) } }
                    .ignoresSafeArea(edges: .vertical)
            } else {
                PaperArrival(paper: model.paper)
            }
        }
        .overlay(alignment: .top) {
            if model.document != nil, model.showsChrome || model.isDrawing {
                Color.clear.frame(height: 0).background { Color(uiColor: theme.background).opacity(0.96).ignoresSafeArea(edges: .top) }
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) { footer }
        .inspector(isPresented: $model.showsMargin) {
            MarginView(model: model).inspectorColumnWidth(min: 320, ideal: 380, max: 460)
        }
        .navigationTitle(model.paper.shortTitle)
        .navigationSubtitle(model.section?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .toolbarVisibility(model.showsChrome || model.isDrawing ? .visible : .hidden, for: .navigationBar)
        .statusBarHidden(!model.showsChrome)
        .persistentSystemOverlays(model.showsChrome ? .automatic : .hidden)
        .sheet(isPresented: Binding(get: { showsAppearance && width == .compact }, set: { showsAppearance = $0 })) { AppearancePanel(isText: showsText) }
        .fullScreenCover(item: $model.figure) { FigureView(model: model, figure: $0, theme: theme) }
        .sheet(item: $model.draft) { NoteEditor(model: model, draft: $0) }
        .onChange(of: library.filesVersion) { Task { await model.open() } }
        .onChange(of: width, initial: true) { model.isCompact = width == .compact }
        .onChange(of: phase) { if phase != .active { model.savePosition() } }
        .onDisappear { model.savePosition() }
        .background { shortcuts }
    }

    // MARK: Bars

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if route.id == router.root?.id {
            ToolbarItem(placement: .topBarLeading) {
                Button("Library", systemImage: "chevron.backward") { model.savePosition(); router.close() }
            }
        }
        if model.document != nil {
            ToolbarItem(placement: .topBarLeading) {
                Button("Contents", systemImage: "list.bullet") { showsContents = true }
                    .popover(isPresented: $showsContents) { ContentsView(model: model, isPresented: $showsContents) }
                    .disabled(model.analysis?.sections.isEmpty ?? true)
            }
            if model.isDrawing {
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { model.isDrawing = false }.fontWeight(.semibold) }
            } else {
                if width == .compact {
                    // One menu on a phone, so the paper's name has room.
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("More", systemImage: "ellipsis") {
                            layoutAction
                            Divider()
                            markUpActions
                            Divider()
                            Button("Reading Appearance", systemImage: "textformat.size") { showsAppearance = true }
                        }
                    }
                } else {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("Reading Appearance", systemImage: "textformat.size") { showsAppearance = true }
                            .popover(isPresented: $showsAppearance) { AppearancePanel(isText: showsText) }
                        Menu("Mark Up", systemImage: "pencil.tip") {
                            markUpActions
                            if model.canReadAsText { Divider(); layoutAction }
                        }
                    }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Margin", systemImage: width == .compact ? "text.bubble" : "sidebar.trailing") { model.showsMargin.toggle() }
                }
            }
        }
        if router.trail.count > 1 {
            ToolbarTitleMenu {
                Section("Reading trail") {
                    ForEach(router.trail) { step in
                        Button { router.returnTo(step) } label: {
                            Label(library.paper(step.paperID)?.shortTitle ?? "", systemImage: step == route ? "checkmark" : "")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var layoutAction: some View {
        if model.canReadAsText {
            Button(showsText ? "Show Printed Page" : "Read as Text", systemImage: showsText ? "doc.richtext" : "text.alignleft") {
                let choice = !showsText
                model.textChoice = choice
                // Choosing text for a scan says nothing about other papers.
                if model.analysis?.isScanned != true { prefersText = choice }
            }
        }
    }

    @ViewBuilder private var markUpActions: some View {
        Button("Draw with Pencil", systemImage: "pencil.and.scribble") { model.showsMargin = false; model.isDrawing = true }
        Button("Ask About a Figure or Equation", systemImage: "viewfinder") { model.showsMargin = false; model.isSelectingRegion = true }
        Button("New Note", systemImage: "square.and.pencil") { model.startNote(nil) }
    }

    /// Where you are, and the way back after a jump.
    @ViewBuilder private var footer: some View {
        if model.document != nil, !model.isDrawing, !model.isSelectingRegion {
            // The count sits in the outer margin where there is one, clear of the text.
            ZStack(alignment: width == .compact ? .bottom : .bottomTrailing) {
                if let back = model.returnPoints.last {
                    Button { model.goBack() } label: {
                        Label("Back to page \(back.page + 1)", systemImage: "arrow.uturn.backward").font(.subheadline.weight(.medium)).padding(.horizontal, 4)
                    }
                    .buttonStyle(.glass)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .accessibilityIdentifier("return")
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity)
                }
                if model.showsChrome, width != .compact || model.returnPoints.isEmpty {
                    Text("\(model.page + 1) of \(model.document?.pageCount ?? 0)")
                        .font(.caption).monospacedDigit().foregroundStyle(Color(uiColor: theme.text).opacity(0.55))
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Color(uiColor: theme.background).opacity(0.95), in: .capsule)
                        .accessibilityLabel("Page \(model.page + 1) of \(model.document?.pageCount ?? 0)")
                }
            }
            .frame(maxWidth: .infinity, alignment: width == .compact ? .bottom : .bottomTrailing)
            .padding(.bottom, 6)
            .padding(.horizontal, width == .compact ? 0 : 14)
            .animation(.snappy, value: model.returnPoints)
        }
    }

    private var citationAnchor: some View {
        let rect = model.citation?.rect ?? .zero
        return Color.clear
            .frame(width: max(1, rect.width), height: max(1, rect.height))
            .popover(item: $model.citation, attachmentAnchor: .rect(.bounds)) { open in
                CitationCard(model: model, keys: open.keys, mention: open.mention)
                    .frame(minWidth: 380, idealWidth: 420, maxWidth: 480, minHeight: 320, idealHeight: 520)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
    }

    /// For iPad keyboards.
    private var shortcuts: some View {
        Group {
            Button("Show conversation") { model.show(.ask) }.keyboardShortcut("j")
            Button("Show notes") { model.show(.notes) }.keyboardShortcut("2")
            Button("Hide or show margin") { model.showsMargin.toggle() }.keyboardShortcut("0")
            Button("Back to where I was") { model.goBack() }.keyboardShortcut("[")
            Button("Distraction-free") { model.toggleChrome() }.keyboardShortcut("f", modifiers: [.command, .control])
        }
        .opacity(0).accessibilityHidden(true)
    }
}

/// Shown when the PDF isn't on the device yet: the paper's front matter, and what is happening.
private struct PaperArrival: View {
    let paper: Paper
    @Environment(Library.self) private var library
    @State private var choosesFile = false
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(paper.title).font(.reading(.largeTitle, weight: .semibold))
                Text(AuthorFormatter.long(paper.authors)).font(.body)
                Text([paper.venue, paper.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                status
                if let abstract = paper.abstract { Text(abstract).font(.reading(.body)).lineSpacing(5) }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.pdf]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do { try library.attach(url, to: paper) } catch { problem = error.localizedDescription }
        }
    }

    @ViewBuilder private var status: some View {
        if library.files.hasPDF(paper.id) || library.fetches[paper.id] == .working {
            HStack(spacing: 10) {
                ProgressView()
                Text(library.files.hasPDF(paper.id) ? "Opening…" : "Fetching the paper…").foregroundStyle(.secondary)
            }.font(.subheadline)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(problem ?? message).font(.subheadline).foregroundStyle(.secondary)
                HStack {
                    if paper.pdfURL != nil { Button("Try Again") { library.fetch(paper) }.buttonStyle(.glassProminent) }
                    Button("Choose a PDF…") { choosesFile = true }.buttonStyle(.glass)
                    if let url = paper.landingURL { Link("Publisher’s Page", destination: url).buttonStyle(.glass) }
                }
            }
        }
    }

    private var message: String {
        if case .failed(let why) = library.fetches[paper.id], paper.pdfURL != nil { return why }
        return "No freely available copy of this paper was found. If you have the PDF, you can add it."
    }
}

/// Drag a box around a figure, table or equation to ask about it.
private struct RegionSelector: View {
    let model: ReaderModel
    @State private var start: CGPoint?
    @State private var end: CGPoint?

    private var rect: CGRect? {
        guard let start, let end else { return nil }
        return CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(start.x - end.x), height: abs(start.y - end.y))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Canvas { context, size in
                var shade = Path(CGRect(origin: .zero, size: size))
                if let rect { shade.addRoundedRect(in: rect, cornerSize: CGSize(width: 4, height: 4)) }
                context.fill(shade, with: .color(.black.opacity(0.18)), style: FillStyle(eoFill: true))
                if let rect { context.stroke(Path(roundedRect: rect, cornerRadius: 4), with: .color(.ink), lineWidth: 1.5) }
            }
            HStack(spacing: 14) {
                Text("Drag around a figure or equation").font(.subheadline)
                Button("Cancel") { model.isSelectingRegion = false }.font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 18).padding(.vertical, 11)
            .glassEffect()
            .padding(.top, 120)
        }
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 4).onChanged { start = $0.startLocation; end = $0.location }.onEnded { _ in
            if let rect { model.isSelectingRegion = false; (model.canvas as? CanvasController)?.capture(rect) }
        })
        .accessibilityIdentifier("region")
    }
}

struct ContentsView: View {
    let model: ReaderModel
    @Binding var isPresented: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.analysis?.sections ?? []) { s in
                        let current = s.id == model.section?.id
                        Button {
                            isPresented = false
                            model.jump(to: s)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text([s.number, s.title].compactMap { $0 }.joined(separator: "  "))
                                    .font(s.level == 0 ? .reading(.body, weight: .semibold) : .reading(.callout))
                                    .foregroundStyle(current ? Color.ink : .primary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 12)
                                Text("\(s.page + 1)").font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .padding(.leading, CGFloat(s.level) * 18)
                            .padding(.vertical, s.level == 0 ? 9 : 6)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .id(s.id)
                        .accessibilityAddTraits(current ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 18)
            }
            .onAppear { if let id = model.section?.id { proxy.scrollTo(id, anchor: .center) } }
        }
        .frame(minWidth: 320, idealWidth: 380, minHeight: 300, idealHeight: 560)
        .presentationDetents([.medium, .large])
    }
}

struct AppearancePanel: View {
    var isText = false
    @AppStorage("textScale") private var textScale = 1.0
    @AppStorage("theme") private var theme = ReadingTheme.automatic
    @AppStorage("trimsMargins") private var trimsMargins = true
    @AppStorage("marksCitations") private var marksCitations = true

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                ForEach(ReadingTheme.allCases) { option in
                    Button { theme = option; Appearance.apply(option) } label: {
                        VStack(spacing: 7) {
                            sample(option)
                                .frame(width: 58, height: 58)
                                .clipShape(.circle)
                                .overlay { Circle().strokeBorder(theme == option ? Color.ink : .rule, lineWidth: theme == option ? 2.5 : 1) }
                            Text(option.title).font(.caption).foregroundStyle(theme == option ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(theme == option ? .isSelected : [])
                }
            }
            VStack(spacing: 12) {
                if isText {
                    HStack(spacing: 14) {
                        Text("A").font(.reading(.footnote)).accessibilityHidden(true)
                        Slider(value: $textScale, in: 0.8...1.6, step: 0.1) { Text("Text size") }
                        Text("A").font(.reading(.title2)).accessibilityHidden(true)
                    }
                } else {
                    Toggle("Trim page margins", isOn: $trimsMargins)
                }
                Toggle("Underline citations", isOn: $marksCitations)
            }.font(.subheadline)
        }
        .padding(22)
        .frame(minWidth: 320)
        .presentationDetents([.height(230)])
        .presentationCompactAdaptation(.sheet)
    }

    @ViewBuilder private func sample(_ t: ReadingTheme) -> some View {
        if t == .automatic {
            HStack(spacing: 0) { Color(uiColor: ReadingTheme.light.background); Color(uiColor: ReadingTheme.dark.background) }
                .overlay { Image(systemName: "circle.lefthalf.filled").foregroundStyle(.gray) }
        } else {
            Color(uiColor: t.background).overlay { Text("Aa").font(.reading(.title3)).foregroundStyle(Color(uiColor: t.text)) }
        }
    }
}
