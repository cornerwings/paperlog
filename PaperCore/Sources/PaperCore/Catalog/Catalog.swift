import Foundation

/// The curated starter collection. It ships metadata and links only; each PDF is fetched from its
/// author's or publisher's own page when the reader wants it.
public struct CatalogEntry: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var metadata: PaperMetadata
    public var topics: [String]
    public var theme: String
    /// On the shelf from first launch.
    public var starter: Bool
    /// Why it is worth reading.
    public var note: String
}

public enum Catalog {
    public static let entries: [CatalogEntry] = {
        guard let url = Bundle.module.url(forResource: "catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([CatalogEntry].self, from: data)) ?? []
    }()

    public static let themes: [String] = entries.reduce(into: []) { if !$0.contains($1.theme) { $0.append($1.theme) } }
    public static func entry(_ id: String) -> CatalogEntry? { entries.first { $0.id == id } }
}
