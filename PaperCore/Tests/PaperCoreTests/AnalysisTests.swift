import CoreGraphics
import CoreText
import Foundation
import PDFKit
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

    @Test(arguments: [("Jacob Devlin, Ming-Wei Chang", "Devlin"), ("LAMPORT, L.", "LAMPORT"), ("Duchi, John, Hazan, Elad, and Singer, Yoram", "Duchi"), ("Zeyuan Allen-Zhu and Yuanzhi Li", "Allen-Zhu"),
                      ("van den Oord, A., Li, Y.", "Oord"), ("Brown TB, Mann B", "Brown"), ("Tim Rockt¨ aschel, Edward Grefenstette", "Rocktaschel"), ("Rich Caruana", "Caruana"), ("Jimmy Lei Ba, Jamie Ryan Kiros", "Ba"), ("OpenAI", "OpenAI")])
    func findsSurname(authors: String, surname: String) { #expect(Bibliography.surname(authors) == surname) }

    @Test func matchesAuthorYear() {
        let entries = [("fischer1985", "Fischer, Lynch and Paterson 1985"), ("lamport1978", "Lamport 1978"), ("liu2019a", "Liu and Gao 2019a"), ("liu2019b", "Liu and Ott 2019b"),
                       ("chen2021", "Mark Chen and Jerry Tworek 2021"), ("chen2021a", "Danqi Chen and Wen Yih 2021"), ("rocktaschel2016", "Rocktaschel 2016"), ("ruckle2020", "Andreas R¨ uckl´ e 2020")]
            .map { ReferenceEntry(key: $0.0, text: $0.1, year: 2000, location: PageRect(page: 0, rect: .zero)) }
        func cited(_ s: String) -> [[String]] { Matcher(entries).matches(s).map(\.1) }
        #expect(cited("as shown by Fischer et al. [1985] and in [Lamport 1978].") == [["fischer1985"], ["lamport1978"]])
        #expect(cited("(Liu et al., 2019a; Rockt¨ aschel et al., 2016)") == [["liu2019a"], ["rocktaschel2016"]])
        #expect(cited("(R¨ uckl´ e et al., 2020)") == [["ruckle2020"]])
        #expect(cited("Liu et al. (2019a,b)") == [["liu2019a", "liu2019b"]])
        #expect(cited("Chen & Yih (2021)") == [["chen2021a"]], "the second author tells two Chens apart")
        #expect(cited("However, Lamport and Chen (1978) and Lamport’s (1978)") == [["lamport1978"], ["lamport1978"]])
        #expect(cited("In December 2019, Smith (2018) said") == [])
        let s = "However, Fischer and Lynch (1985) hold", r = Matcher(entries).matches(s)[0].0
        #expect((s as NSString).substring(with: r) == "Fischer and Lynch (1985)")
    }

    @Test func labelsKeys() {
        #expect(["12", "Bac78", "liu2019a", "radford-a"].map(ReferenceEntry.label) == ["[12]", "[Bac78]", "Liu 2019a", "Radford a"])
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

@Suite struct FlowTests {
    let flow = PaperAnalyzer.analyze(url: FlowPaper.url)!.flow

    @Test func setsProseAsOneColumn() throws {
        #expect(flow.first?.kind == .heading && flow.first?.text == "1 Introduction", "the printed title is left to the reader")
        let prose = flow.filter { $0.kind == .paragraph }.map(\.text)
        #expect(prose.contains { $0.contains("before the figure") && $0.contains("carries on after it") }, "a figure doesn't split the sentence it interrupts")
        #expect(!flow.contains { $0.text.contains("Label") }, "words inside a figure stay in the figure")
    }

    @Test func cutsFiguresFromThePage() throws {
        let i = try #require(flow.firstIndex { $0.kind == .picture })
        #expect(flow[i].place.rect.contains(FlowPaper.figure.insetBy(dx: 4, dy: 4)))
        #expect(flow[i].place.rect.height < FlowPaper.figure.height + 24)
        #expect(flow[i + 1].kind == .caption)
    }

    @Test func mapsTextToThePageAndBack() throws {
        let item = try #require(flow.first { $0.kind == .paragraph })
        let range = (item.text as NSString).range(of: "consensus")
        let place = try #require(item.places(range.location..<NSMaxRange(range)).first)
        let back = try #require(item.range(of: place))
        #expect(abs(back.lowerBound - range.location) < 3 && abs(back.upperBound - NSMaxRange(range)) < 3)
    }

    @Test func keepsCitations() throws {
        let item = try #require(flow.first { !$0.citations.isEmpty }), c = item.citations[0]
        #expect((item.text as NSString).substring(with: NSRange(location: c.start, length: c.length)) == "[1]")
    }

    @Test func linksToFiguresAndSections() throws {
        let item = try #require(flow.first { !$0.links.isEmpty })
        let linked = item.links.map { l -> String in
            guard case .item(let to) = l.target else { return "" }
            return (item.text as NSString).substring(with: NSRange(location: l.start, length: l.length)) + " → \(flow[to].kind)"
        }
        #expect(linked == ["Figure 1 → picture", "Section 1 → heading"], "but not Section 1 of another paper")
    }

    @Test func unmarksScripts() {
        let line = PageLine(text: "", rich: "so x\(Scripts.sub)i\(Scripts.end) and 10\(Scripts.sup)9\(Scripts.end) hold", rect: .zero, page: 0, column: 0, fontSize: 10, isBold: false)
        let item = FlowBuilder.item(.paragraph, [line, line])
        #expect(item.text == "so xi and 109 hold so xi and 109 hold")
        #expect(item.scripts.map { [$0.start, $0.length, $0.raised ? 1 : 0] } == [[4, 1, 0], [12, 1, 1], [23, 1, 0], [31, 1, 1]])
        #expect(item.lines.map(\.start) == [0, 19])
    }
}

/// One column of prose around a drawn figure.
enum FlowPaper {
    static let figure = CGRect(x: 200, y: 420, width: 200, height: 110)
    static let url: URL = {
        let url = FileManager.default.temporaryDirectory.appending(path: "flow-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let c = CGContext(url as CFURL, mediaBox: &box, nil)!
        func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat = 10, bold: Bool = false) {
            let font = CTFontCreateWithName((bold ? "Times-Bold" : "Times-Roman") as CFString, size, nil)
            c.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])), c)
        }
        let line = "Replicated logs are the basis of many fault tolerant systems, and the design here follows earlier work on"
        c.beginPDFPage(nil)
        text("A Paper With A Figure", 200, 730, 18, bold: true)
        text("1 Introduction", 90, 690, 12, bold: true)
        for i in 0..<9 { text(i == 3 ? "as Figure 1 shows and Section 1 says, and as Section 1 of [2] said well before that, the design is an old one and" : i == 1 ? "consensus [1] in most respects, though it differs in how the leader is chosen and how the members change. A" : line, 90, 670 - CGFloat(i) * 12) }
        text("few more words sit at the end of the page column and stop part way through a sentence just before the figure", 90, 562)
        c.stroke(figure, width: 1)
        c.fill(CGRect(x: 230, y: 450, width: 30, height: 40))
        text("Label one", 300, 470, 7); text("Label two", 300, 450, 7)
        text("Figure 1: The parts of a replicated log.", 200, 400, 10)
        text("which carries on after it as though nothing had come between the two halves of what is being said there.", 90, 370)
        for i in 0..<12 { text(line, 90, 358 - CGFloat(i) * 12) }
        c.endPDFPage()
        c.beginPDFPage(nil)
        for i in 0..<14 { text(line, 90, 700 - CGFloat(i) * 12) }
        text("References", 90, 500, 12, bold: true)
        for (i, s) in ["[1] Lamport, L. The part-time parliament. ACM Trans. Comput. Syst. 16, 2 (May 1998), 133-169.", "[2] Oki, B. M., and Liskov, B. H. Viewstamped replication. In Proc. PODC (1988), pp. 8-17.", "[3] Mike Burrows. The Chubby lock service. In Proceedings of OSDI, 2006."].enumerated() { text(s, 90, 480 - CGFloat(i) * 12) }
        c.endPDFPage()
        c.closePDF()
        return url
    }()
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

    /// Pictures expected within a range: too many means prose was cut up, too few means figures were lost.
    @Test(arguments: [("dynamo", 9...16), ("raft", 14...20), ("attention", 12...22), ("spanner", 14...30), ("resnet", 24...34)])
    func reflowsRealPapers(name: String, pictures: ClosedRange<Int>) throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["PAPERLOG_CORPUS"]!)
        let a = try #require(PaperAnalyzer.analyze(url: folder.appending(path: name + ".pdf")))
        #expect(pictures.contains(a.flow.count { $0.kind == .picture }))
        #expect(a.flow.flatMap(\.citations).count > a.mentions.count * 7 / 10)
    }

    /// Papers that cite by author and year. Their own links say which entry each citation means.
    @Test(arguments: [("lora", 120), ("bert", 85), ("cot", 140)]) func readsAuthorYearPapers(name: String, inText: Int) throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["PAPERLOG_CORPUS"]!)
        let a = try #require(PaperAnalyzer.analyze(url: folder.appending(path: name + ".pdf")))
        #expect(a.flow.flatMap(\.citations).count >= inText)
        // Hide the links, so what the text alone says is checked against them.
        var unlinked = a
        unlinked.links = []
        let document = try #require(PDFDocument(url: folder.appending(path: name + ".pdf")))
        let mentions = CitationFinder.find(in: document, analysis: unlinked)
        var right = 0, wrong = 0
        for link in a.links {
            guard case .page(let page, let to) = link.target, let entry = CitationFinder.entry(at: to, page: page, a) else { continue }
            let here = mentions.filter { m in m.page == link.page && m.rects.contains { $0.intersects(link.rect.insetBy(dx: 2, dy: 3)) } }
            if here.contains(where: { $0.keys.contains(entry.key) }) { right += 1 } else if !here.isEmpty { wrong += 1 }
        }
        #expect(right > 80 && wrong == 0, "\(right) right, \(wrong) wrong")
    }

    /// Chord's symbols have no text behind them. Setting it as text would silently drop its maths.
    @Test func leavesUnreliablePapersAsPrinted() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["PAPERLOG_CORPUS"]!)
        #expect(PaperAnalyzer.analyze(url: folder.appending(path: "chord.pdf"))?.flow.isEmpty == true)
    }
}
