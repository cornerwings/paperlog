import Foundation

/// What someone pasted: an arXiv ID or URL, a DOI, or a link to a PDF.
public enum PaperIdentifier: Hashable, Sendable {
    case arxiv(String)
    case doi(String)
    case pdf(URL)

    public init?(_ input: String) {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = TextTools.firstMatch(#"^(?:arxiv:\s*)?(\d{4}\.\d{4,5})(?:v\d+)?$"#, in: s, options: .caseInsensitive)?[1]
            ?? TextTools.firstMatch(#"^(?:arxiv:\s*)?([a-z-]+(?:\.[A-Z]{2})?/\d{7})(?:v\d+)?$"#, in: s, options: .caseInsensitive)?[1]
            ?? TextTools.firstMatch(#"^(?:https?://)?(?:www\.|export\.)?arxiv\.org/(?:abs|pdf|html)/((?:\d{4}\.\d{4,5})|(?:[a-z-]+(?:\.[A-Z]{2})?/\d{7}))"#, in: s, options: .caseInsensitive)?[1] {
            self = .arxiv(id); return
        }
        if let doi = TextTools.firstMatch(#"^(?:doi:\s*|(?:https?://)?(?:dx\.)?doi\.org/|(?:https?://)?dl\.acm\.org/doi/(?:abs/|pdf/|full/)?)?(10\.\d{4,9}/[^\s?#]+)$"#, in: s, options: .caseInsensitive)?[1] {
            if let arxiv = TextTools.firstMatch(#"^10\.48550/arxiv\.(.+)$"#, in: doi, options: .caseInsensitive)?[1] {
                self = .arxiv(arxiv)
            } else {
                self = .doi(doi)
            }
            return
        }
        guard let url = URL(string: s.contains("://") ? s : "https://" + s), url.scheme?.hasPrefix("http") == true,
              let host = url.host(), host.contains("."), !s.contains(" ") else { return nil }
        self = .pdf(url.secured)
    }
}

extension URL {
    /// The app only makes encrypted requests, so plain http links are tried over https.
    public var secured: URL {
        guard scheme?.lowercased() == "http", var c = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        c.scheme = "https"
        return c.url ?? self
    }
}
