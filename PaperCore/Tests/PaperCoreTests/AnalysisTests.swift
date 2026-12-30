import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import PaperCore

/// Draws a small two-column paper, so the analyzer is tested against a real PDF without shipping one.
enum SamplePaper {
    static let url: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "sample-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let c = CGContext(url as CFURL, mediaBox: &box, nil)!
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 9, bold: Bool = false) {
            let font = CTFontCreateWithName((bold ? "Times-Bold" : "Times-Roman") as CFString, size, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
            c.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, c)
        }
        func column(_ lines: [String], x: CGFloat, top: CGFloat) {
            for (i, l) in lines.enumerated() { text(l, x, top - CGFloat(i) * 11) }
        }
        c.beginPDFPage(nil)
        text("A Study of Replicated Logs", 180, 720, 18, bold: true)
        text("1. INTRODUCTION", 54, 660, 11, bold: true)
        column(["Replicated logs are the basis of many fault toler-", "ant systems. Our design follows earlier work on",
                "consensus [1, 2] and borrows its leases from a lock", "service [3]. Values lie in the interval [0, 1] and",
                "are never cited. We describe the protocol below,", "then evaluate it on a cluster of modest machines.",
                "The left column ends with this very sentence."], x: 54, top: 640)
        text("2. DESIGN", 320, 660, 11, bold: true)
        column(["The right column begins here and must be read after", "the left. A leader orders entries before they are",
                "copied to followers, as in viewstamped systems [2].", "Followers acknowledge entries once they are stored",
                "on disk, and the leader commits them after a quorum", "has replied. Reads are served by the leader alone,",
                "which holds a lease for a bounded period of time."], x: 320, top: 640)
        c.endPDFPage()
        c.beginPDFPage(nil)
        text("REFERENCES", 54, 700, 11, bold: true)
        column(["[1] Lamport, L. The part-time parliament. ACM Trans. Comput.", "Syst. 16, 2 (May 1998), 133-169.",
                "[2] Oki, B. M., and Liskov, B. H. Viewstamped replication: a new", "primary copy method. In Proc. PODC (1988), pp. 8-17.",
                "[3] Mike Burrows. The Chubby lock service for loosely-coupled", "distributed systems. In Proceedings of OSDI, 2006."], x: 54, top: 680)
        c.endPDFPage()
        c.closePDF()
        return url
    }()
}

@Suite struct AnalyzerTests {
    let analysis = PaperAnalyzer.analyze(url: SamplePaper.url)!

    @Test func readsTitleAndSections() {
        #expect(analysis.extracted.title == "A Study of Replicated Logs")
        #expect(analysis.sections.map(\.title) == ["Introduction", "Design", "References"])
        #expect(analysis.sections.first?.number == "1")
    }

    @Test func readsColumnsInOrder() throws {
        let prose = analysis.blocks.filter { $0.kind == .paragraph }.map(\.text).joined(separator: " ")
        let left = try #require(prose.range(of: "The left column ends")), right = try #require(prose.range(of: "The right column begins"))
        #expect(left.lowerBound < right.lowerBound)
        #expect(prose.contains("fault tolerant systems"), "hyphenation is undone")
    }

    @Test func splitsBibliography() {
        #expect(analysis.references.map(\.key) == ["1", "2", "3"])
        #expect(analysis.references.map(\.title) == ["The part-time parliament", "Viewstamped replication: a new primary copy method",
                                                     "The Chubby lock service for loosely-coupled distributed systems"])
        #expect(analysis.references.map(\.year) == [1998, 1988, 2006])
    }

    @Test func findsCitationsButNotIntervals() throws {
        #expect(analysis.mentions.map(\.keys) == [["1", "2"], ["3"], ["2"]])
        let lease = try #require(analysis.mentions(of: "3").first)
        #expect(lease.context.contains("borrows its leases"))
        #expect(analysis.section(lease.sectionID)?.title == "Introduction")
        // Geometry has to land on the marker itself, or taps miss.
        let rect = try #require(lease.rects.first)
        #expect(rect.width < 20 && (54...320).contains(rect.minX))
    }

    @Test func survivesCoding() throws {
        let copy = try JSONDecoder().decode(PaperAnalysis.self, from: JSONEncoder().encode(analysis))
        #expect(copy.references == analysis.references && copy.mentions == analysis.mentions)
    }

    @Test func locatesSectionFromPosition() {
        #expect(analysis.section(page: 1, y: 690)?.title == "References")
    }
}

@Suite struct ReferenceParsingTests {
    static let printed: [(String, String, Int)] = [
        ("Lamport, L. Time, clocks, and the ordering of events in a distributed system. ACM Communications, 21(7), pp. 558-565, 1978.", "Time, clocks, and the ordering of events in a distributed system", 1978),
        ("Chang, F., Dean, J., Ghemawat, S., and Gruber, R. E. 2006. Bigtable: a distributed storage system for structured data. In Proceedings of OSDI.", "Bigtable: a distributed storage system for structured data", 2006),
        ("Jimmy Lei Ba, Jamie Ryan Kiros, and Geoffrey E Hinton. Layer normalization. arXiv preprint arXiv:1607.06450, 2016.", "Layer normalization", 2016),
        ("Hal Berenson et al. “A critique of ANSI SQL isolation levels”. Proc. of SIGMOD. 1995, pp. 1–10.", "A critique of ANSI SQL isolation levels", 1995),
        ("BURROWS, M. The Chubby lock service for loosely coupled distributed systems. In Proc. OSDI’06 (2006), USENIX, pp. 335–350.", "The Chubby lock service for loosely coupled distributed systems", 2006),
        ("Schwartz, J.T. Relativity in Illustrations. New York U. Press, New York, 1962.", "Relativity in Illustrations", 1962),
    ]

    @Test(arguments: printed) func findsTitleAndYear(_ sample: (String, String, Int)) {
        let e = ReferenceParser.parse(key: "1", text: sample.0, location: PageRect(page: 0, rect: .zero))
        #expect(e.title == sample.1)
        #expect(e.year == sample.2)
    }

    @Test func findsIdentifiers() {
        let e = ReferenceParser.parse(key: "1", text: "A. Author. Some title here. doi:10.1145/1294261.1294281. arXiv:1706.03762", location: PageRect(page: 0, rect: .zero))
        #expect(e.doi == "10.1145/1294261.1294281" && e.arxivID == "1706.03762")
    }

    @Test func expandsRanges() {
        let keys = Set((1...9).map(String.init))
        #expect(CitationFinder.expand("3, 5-7", keys) == ["3", "5", "6", "7"])
        #expect(CitationFinder.expand("12", keys).isEmpty)
        #expect(CitationFinder.expand("0, 1", keys).isEmpty)
        #expect(CitationFinder.expand("4, §2", keys) == ["4"])
    }

    @Test func matchesAuthorYear() {
        let found = CitationFinder.authorYearMatches("as shown by Fischer et al. [1985] and in [Lamport 1978].", ["fischer1985", "lamport1978"])
        #expect(found.map(\.1) == [["fischer1985"], ["lamport1978"]])
    }

    @Test func matchesLibraryPapers() {
        let shelf = Catalog.entries.map { ReferenceMatcher.Candidate(id: $0.id, title: $0.metadata.title, firstAuthor: $0.metadata.authors.first) }
        func match(_ s: String) -> String? { ReferenceMatcher.match(ReferenceParser.parse(key: "1", text: s, location: PageRect(page: 0, rect: .zero)), in: shelf) }
        #expect(match("Ghemawat, S., Gobioff, H., and Leung, S. 2003. The Google file system. In Proceedings of SOSP.") == "gfs")
        #expect(match("LAMPORT, L. The part-time parliament. ACM TOCS 16, 2 (1998).") == "paxos")
        #expect(match("LAMPORT, L. Paxos made simple. ACM SIGACT News 32, 4 (Dec. 2001).") == "paxos-simple")
        #expect(match("LAMPORT, L. Fast paxos. Distributed Computing 19, 2 (2006).") == nil)
        #expect(match("Someone, E. A comparison with the Google file system approach. 2009.") == nil)
    }
}

/// Runs against real papers when PAPERLOG_CORPUS names a folder of catalog PDFs (dynamo.pdf, raft.pdf, …).
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PAPERLOG_CORPUS"] != nil)) struct CorpusTests {
    @Test(arguments: [("dynamo", 24, 23, 30), ("raft", 39, 39, 24), ("spanner", 42, 42, 26), ("attention", 40, 40, 20), ("lfs", 24, 24, 20), ("codd", 10, 8, 6), ("paxos", 15, 14, 12)])
    func readsRealPapers(name: String, references: Int, cited: Int, sections: Int) throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["PAPERLOG_CORPUS"]!)
        let a = try #require(PaperAnalyzer.analyze(url: folder.appending(path: name + ".pdf")))
        #expect(a.references.count == references)
        #expect(Set(a.mentions.flatMap(\.keys)).count >= cited)
        #expect(a.sections.count >= sections)
    }
}
