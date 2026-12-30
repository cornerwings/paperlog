import Foundation

/// Decides whether a bibliography entry is a paper we already know about.
public enum ReferenceMatcher {
    public struct Candidate: Sendable {
        public var id: String
        public var title: String
        public var firstAuthor: String?
        public init(id: String, title: String, firstAuthor: String?) {
            self.id = id; self.title = title; self.firstAuthor = firstAuthor
        }
    }

    public static func match(_ entry: ReferenceEntry, in candidates: [Candidate]) -> String? {
        let printed = " " + TextTools.normalizedWords(entry.text).joined(separator: " ") + " "
        let title = entry.title.map { TextTools.normalizedWords($0) } ?? []
        return candidates.filter { c in
            let words = TextTools.normalizedWords(c.title)
            guard words.count > 1 else { return false }
            let joined = words.joined(separator: " ")
            // A short title such as "Paxos made simple" must be the whole printed title.
            let titled = title.count > 1 && TextTools.similarity(title.joined(separator: " "), joined) > 0.86
            let contained = words.count > 4 && printed.contains(" \(joined) ")
            guard titled || contained else { return false }
            guard let author = c.firstAuthor.map(AuthorFormatter.surname), author.count > 2 else { return true }
            return TextTools.normalizedWords(entry.text).contains(TextTools.normalizedWords(author).last ?? "")
        }.max { $0.title.count < $1.title.count }?.id
    }
}
