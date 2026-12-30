import PaperCore
import SwiftData
import SwiftUI

struct DiscoverView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Query private var papers: [Paper]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("Foundational papers, chosen in the spirit of Papers We Love.").font(.reading(.title3)).foregroundStyle(.secondary).padding(.bottom, 34)
                ForEach(Catalog.themes, id: \.self) { theme in
                    Text(theme).font(.reading(.title2, weight: .semibold)).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                    ForEach(Catalog.entries.filter { $0.theme == theme }) { entry in
                        row(entry)
                        Rule()
                    }
                    Color.clear.frame(height: 40)
                }
            }
            .padding(.horizontal, 20).padding(.top, 8)
            .frame(maxWidth: 820).frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.page)
        .navigationTitle("Discover")
    }

    private func row(_ entry: CatalogEntry) -> some View {
        let owned = papers.first { $0.catalogID == entry.id }
        return HStack(alignment: .top, spacing: 18) {
            Button { router.open(library.add(entry)) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.metadata.title).font(.reading(.title3))
                    Text([AuthorFormatter.short(entry.metadata.authors), entry.metadata.venue, entry.metadata.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(entry.note).font(.reading(.callout)).foregroundStyle(.secondary).lineSpacing(3).padding(.top, 3)
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }.buttonStyle(.plain)
            if owned != nil {
                Image(systemName: "checkmark").foregroundStyle(.tertiary).frame(width: 44, height: 44).accessibilityLabel("In your library")
            } else {
                Button("Add \(entry.metadata.title) to queue", systemImage: "plus") { withAnimation { library.fetch(library.add(entry)) } }
                    .labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(.rect)
            }
        }.padding(.vertical, 18)
    }
}
