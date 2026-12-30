import PaperCore
import SwiftData
import SwiftUI

@main struct PaperLogApp: App {
    private let container: ModelContainer
    @State private var library: Library
    @State private var settings = AISettings()
    @State private var router = Router()

    init() {
        let schema = Schema([Paper.self, PaperCollection.self, Annotation.self, InkPage.self, Conversation.self])
        #if DEBUG
        if CommandLine.arguments.contains("-reset") { Self.reset() }
        #endif
        do {
            container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, cloudKitDatabase: .none))
        } catch {
            fatalError("The library could not be opened: \(error)")
        }
        let library = Library(context: container.mainContext)
        library.seedIfNeeded()
        _library = State(initialValue: library)
        Appearance.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(settings)
                .environment(router)
                .tint(.ink)
                .task { await library.fetchMissing() }
        }
        .modelContainer(container)
    }

    #if DEBUG
    /// UI tests start from a clean shelf.
    private static func reset() {
        UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: .applicationSupportDirectory, includingPropertiesForKeys: nil)) ?? [] where url.lastPathComponent.hasPrefix("default.store") || url.lastPathComponent.hasPrefix(".default") {
            try? fm.removeItem(at: url)
        }
    }
    #endif
}

/// One paper open on screen, optionally at a passage.
struct ReaderRoute: Hashable, Identifiable {
    var id = UUID()
    var paperID: UUID
    var anchor: TextAnchor?
}

/// The reading trail. The first paper opens over the library; each reference followed is pushed on top,
/// and every paper underneath stays exactly where it was left.
@Observable final class Router {
    var root: ReaderRoute?
    var path: [ReaderRoute] = []

    var trail: [ReaderRoute] { (root.map { [$0] } ?? []) + path }

    func open(_ paper: Paper, at anchor: TextAnchor? = nil) {
        path = []
        root = ReaderRoute(paperID: paper.id, anchor: anchor)
    }

    func follow(_ paper: Paper, at anchor: TextAnchor? = nil) {
        // Following a paper back to one already on the trail returns to it instead of stacking a copy.
        if anchor == nil, let i = trail.firstIndex(where: { $0.paperID == paper.id }) { path = Array(path.prefix(i)); return }
        path.append(ReaderRoute(paperID: paper.id, anchor: anchor))
    }

    func returnTo(_ route: ReaderRoute) {
        guard let i = trail.firstIndex(of: route) else { return }
        path = Array(path.prefix(i))
    }

    func close() { root = nil; path = [] }
}

enum Appearance {
    /// Set on the window, so the library, the reader and every sheet change together.
    static func apply(_ theme: ReadingTheme) {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.windows.forEach { $0.overrideUserInterfaceStyle = theme.interfaceStyle }
        }
    }

    /// Serif navigation titles, which SwiftUI has no modifier for.
    static func install() {
        func serif(_ style: UIFont.TextStyle, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: style).pointSize, weight: weight)
            return UIFont(descriptor: base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor, size: 0)
        }
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.font: serif(.largeTitle, .semibold)]
        bar.titleTextAttributes = [.font: serif(.headline, .semibold)]
    }
}

struct RootView: View {
    @Environment(Router.self) private var router
    @Environment(Library.self) private var library
    @Query(sort: \PaperCollection.order) private var collections: [PaperCollection]
    @Environment(\.horizontalSizeClass) private var width
    @State private var importError: String?
    @AppStorage("theme") private var theme = ReadingTheme.automatic

    var body: some View {
        @Bindable var router = router
        TabView {
            Tab("Library", systemImage: "books.vertical") { NavigationStack { LibraryView() } }
            Tab("Discover", systemImage: "sparkle.magnifyingglass") { NavigationStack { DiscoverView() } }
            Tab("Notebook", systemImage: "text.quote") { NavigationStack { NotebookView() } }
            // A phone's tab bar has no room for these; the library's filter menu lists them there.
            if width != .compact {
                TabSection("Collections") {
                    ForEach(collections) { c in
                        Tab(c.name, systemImage: "folder") { NavigationStack { LibraryView(collection: c) } }
                    }
                }
                .defaultVisibility(.hidden, for: .tabBar)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .onAppear { Appearance.apply(theme) }
        .fullScreenCover(item: $router.root) { route in ReaderTrail(root: route) }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            Task {
                do { router.open(try await library.importFile(url)) } catch { importError = error.localizedDescription }
            }
        }
        .alert("Couldn’t open that file", isPresented: .init(get: { importError != nil }, set: { if !$0 { importError = nil } })) {} message: { Text(importError ?? "") }
    }
}
