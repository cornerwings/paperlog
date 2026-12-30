import Foundation

/// BM25 over a paper's paragraphs. Used to pick grounding passages for small-context models and to
/// find the part of a cited paper that a citation is talking about.
public struct PassageSearch: Sendable {
    private let blocks: [TextBlock]
    private let terms: [[String: Int]]
    private let lengths: [Double]
    private let documentFrequency: [String: Int]
    private let average: Double

    public init(_ blocks: [TextBlock]) {
        self.blocks = blocks.filter { $0.kind != .heading && $0.text.count > 60 }
        terms = self.blocks.map { Self.tokens($0.text).reduce(into: [:]) { $0[$1, default: 0] += 1 } }
        lengths = terms.map { Double($0.values.reduce(0, +)) }
        average = max(1, lengths.reduce(0, +) / Double(max(1, lengths.count)))
        documentFrequency = terms.reduce(into: [:]) { df, t in for k in t.keys { df[k, default: 0] += 1 } }
    }

    public func top(_ query: String, limit: Int) -> [TextBlock] {
        let q = Set(Self.tokens(query)), n = Double(blocks.count)
        let scored = blocks.indices.compactMap { i -> (Double, Int)? in
            let s = q.reduce(0.0) { sum, t in
                guard let tf = terms[i][t], let df = documentFrequency[t] else { return sum }
                let idf = log(1 + (n - Double(df) + 0.5) / (Double(df) + 0.5))
                return sum + idf * Double(tf) * 2.2 / (Double(tf) + 1.2 * (0.25 + 0.75 * lengths[i] / average))
            }
            return s > 0 ? (s, i) : nil
        }
        return scored.sorted { $0.0 > $1.0 }.prefix(limit).map { blocks[$0.1] }
    }

    private static let stopWords: Set<String> = ["the", "a", "an", "of", "and", "or", "to", "in", "is", "are", "was", "be", "by", "for", "on", "with", "that", "this", "it", "as", "we", "from", "at", "which", "can", "has", "have", "not", "their", "they", "its", "how", "why", "what", "does", "do", "paper", "use", "used", "uses", "using"]

    static func tokens(_ s: String) -> [String] {
        TextTools.normalizedWords(s).filter { $0.count > 1 && !stopWords.contains($0) }.map { w in
            // Light stemming: enough to match "replicas" with "replica" and "versioning" with "version".
            for suffix in ["ations", "ation", "ing", "ies", "es", "ed", "s"] where w.count > suffix.count + 3 && w.hasSuffix(suffix) {
                return String(w.dropLast(suffix.count))
            }
            return w
        }
    }
}
