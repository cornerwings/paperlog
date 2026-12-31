import CoreGraphics
import Foundation
import PDFKit

/// Reads a PDF once and produces a `PaperAnalysis`. Synchronous and self-contained: it opens its
/// own `PDFDocument`, so callers can run it off the main actor.
public enum PaperAnalyzer {
    public static func analyze(url: URL) -> PaperAnalysis? {
        guard let document = PDFDocument(url: url) else { return nil }
        return analyze(document)
    }

    static func analyze(_ document: PDFDocument) -> PaperAnalysis {
        var pages: [[PageLine]] = []
        for i in 0..<document.pageCount {
            pages.append(document.page(at: i).map { PageLines.extract($0, index: i) } ?? [])
        }
        let printed = pages
        pages = removingRunningHeads(pages)
        let lines = pages.flatMap { $0 }
        let bodySize = dominantFontSize(lines)

        let bibliography = Bibliography.extract(lines)
        var body = lines
        if let range = bibliography.range { body.removeSubrange(range) }

        var sections: [PaperSection] = []
        var blocks = Blocks.build(body, bodySize: bodySize, sections: &sections)
        if var outline = outlineSections(document), outline.count > 3 {
            // LaTeX leaves the reference list out of the outline.
            if let at = bibliography.heading, !outline.contains(where: { ["references", "bibliography"].contains($0.title.lowercased()) }) {
                let next = outline.firstIndex { $0.page > at.page || ($0.page == at.page && $0.y < at.rect.maxY) } ?? outline.count
                outline.insert(PaperSection(id: (outline.map(\.id).max() ?? 0) + 1, number: nil, title: "References", level: 0, page: at.page, y: at.rect.maxY), at: next)
            }
            sections = outline
            for i in blocks.indices {
                let b = blocks[i]
                blocks[i].sectionID = outline.last { s in
                    s.page < b.page || (s.page == b.page && s.y >= b.rect.midY)
                }?.id
            }
        } else if let at = bibliography.heading {
            sections.append(PaperSection(id: (sections.last?.id ?? -1) + 1, number: nil, title: "References",
                                         level: 0, page: at.page, y: at.rect.maxY))
        }

        var analysis = PaperAnalysis(
            pageCount: document.pageCount, blocks: blocks, sections: sections,
            references: bibliography.entries, mentions: [], links: links(document),
            contentBox: contentBox(pages, document: document),
            extracted: FirstPage.metadata(pages.first ?? [], document: document)
        )
        analysis.mentions = CitationFinder.find(in: document, analysis: analysis)
        analysis.isScanned = FlowBuilder.isScanned(document)
        analysis.flow = FlowBuilder.build(document, all: printed, lines: lines, bibliography: bibliography, bodySize: bodySize, analysis: analysis)
        return analysis
    }

    // MARK: Page furniture

    /// Drops page numbers and running heads, which repeat near the page edge.
    static func removingRunningHeads(_ pages: [[PageLine]]) -> [[PageLine]] {
        func signature(_ l: PageLine) -> String {
            String(l.text.lowercased().filter { $0.isLetter })
        }
        var counts: [String: Int] = [:]
        for page in pages {
            let edge = edges(page)
            for s in Set(edge.map { signature(page[$0]) }) { counts[s, default: 0] += 1 }
        }
        return pages.map { page in
            let drop = edges(page).filter { i in
                let s = signature(page[i])
                if s.count < 3 || s.allSatisfy("ivxlc".contains) {
                    return TextTools.firstMatch(#"^[\s\-–—·•.|]*(\d{1,4}|[ivxlc]{1,6}|[A-Z]?-?\d{1,3})[\s\-–—·•.|]*$"#, in: page[i].text) != nil
                }
                return pages.count > 3 && (counts[s] ?? 0) >= max(3, pages.count / 3)
            }
            return page.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
        }
    }

    private static func edges(_ page: [PageLine]) -> Set<Int> {
        let byY = page.indices.sorted { page[$0].rect.midY > page[$1].rect.midY }
        return Set(byY.prefix(2) + byY.suffix(2))
    }

    static func dominantFontSize(_ lines: [PageLine]) -> CGFloat {
        var weight: [Int: Int] = [:]
        for l in lines { weight[Int((l.fontSize * 2).rounded()), default: 0] += l.text.count }
        return CGFloat(weight.max { $0.value < $1.value }?.key ?? 20) / 2
    }

    /// One crop shared by every page, so trimming margins never makes pages jump in size.
    static func contentBox(_ pages: [[PageLine]], document: PDFDocument) -> CGRect? {
        guard let first = document.page(at: 0) else { return nil }
        let media = first.bounds(for: .cropBox)
        var minX: [CGFloat] = [], maxX: [CGFloat] = [], minY: [CGFloat] = [], maxY: [CGFloat] = []
        for page in pages where page.count > 8 {
            let rects = page.filter { $0.text.count > 2 }.map(\.rect)
            minX.append(rects.map(\.minX).min()!); maxX.append(rects.map(\.maxX).max()!)
            minY.append(rects.map(\.minY).min()!); maxY.append(rects.map(\.maxY).max()!)
        }
        guard let x0 = minX.min(), let x1 = maxX.max(), let y0 = minY.min(), let y1 = maxY.max() else { return nil }
        let box = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).insetBy(dx: -18, dy: -22).intersection(media)
        return box.width > media.width * 0.4 && box.height > media.height * 0.4 ? box : nil
    }

    // MARK: Structure already in the file

    static func outlineSections(_ document: PDFDocument) -> [PaperSection]? {
        guard let root = document.outlineRoot else { return nil }
        var out: [PaperSection] = []
        func walk(_ node: PDFOutline, _ level: Int) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                if let label = child.label, let page = destination?.page {
                    let y = destination!.point.y
                    let bounds = page.bounds(for: .mediaBox)
                    let m = TextTools.firstMatch(#"^(\d+(?:\.\d+)*|[A-Z](?:\.\d+)*)\.?\s+(.+)$"#, in: label)
                    out.append(PaperSection(id: out.count, number: m?[1], title: TextTools.collapse(m?[2] ?? label),
                                            level: level, page: document.index(for: page),
                                            y: y > 0 && y <= bounds.maxY ? y : bounds.maxY))
                }
                if level < 2 { walk(child, level + 1) }
            }
        }
        walk(root, 0)
        return out
    }

    static func links(_ document: PDFDocument) -> [PaperLink] {
        var out: [PaperLink] = []
        for i in 0..<document.pageCount {
            for a in document.page(at: i)?.annotations ?? [] where a.type == "Link" {
                if let url = a.url ?? (a.action as? PDFActionURL)?.url {
                    out.append(PaperLink(page: i, rect: a.bounds, target: .url(url)))
                } else if let d = a.destination ?? (a.action as? PDFActionGoTo)?.destination, let p = d.page {
                    let y = d.point.y > 0 && d.point.y < 1e5 ? d.point.y : p.bounds(for: .mediaBox).maxY
                    out.append(PaperLink(page: i, rect: a.bounds, target: .page(document.index(for: p), CGPoint(x: d.point.x > 0 && d.point.x < 1e5 ? d.point.x : 0, y: y))))
                }
            }
        }
        return out
    }
}

// MARK: - Blocks and headings

enum Blocks {
    static func build(_ lines: [PageLine], bodySize: CGFloat, sections: inout [PaperSection]) -> [TextBlock] {
        var blocks: [TextBlock] = [], run: [PageLine] = []
        let columnLeft = leftEdges(lines)

        func flush() {
            guard let first = run.first else { return }
            let text = TextTools.join(run.map(\.text))
            let onPage = run.filter { $0.page == first.page && $0.column == first.column }.map(\.rect)
            let rect = onPage.dropFirst().reduce(onPage[0]) { $0.union($1) }
            let caption = TextTools.firstMatch(#"^(Figure|Fig\.|Table|Algorithm|Listing)\s+\d+\s*[:.]"#, in: text, options: .caseInsensitive) != nil
            if text.count > 2 {
                blocks.append(TextBlock(id: blocks.count, kind: caption ? .caption : .paragraph, text: text,
                                        page: first.page, rect: rect, sectionID: sections.last?.id))
            }
            run = []
        }

        var headingLine: PageLine?, sawEmphasis = false
        for line in lines {
            if let h = heading(line, bodySize: bodySize, previous: sections.last(where: { $0.number != nil }), strict: sawEmphasis) {
                flush()
                headingLine = line
                if h.number != nil, line.isBold || line.fontSize > bodySize + 0.9 { sawEmphasis = true }
                sections.append(PaperSection(id: sections.count, number: h.number, title: h.title, level: h.level,
                                             page: line.page, y: line.rect.maxY))
                blocks.append(TextBlock(id: blocks.count, kind: .heading, text: [h.number, h.title].compactMap { $0 }.joined(separator: " "),
                                        page: line.page, rect: line.rect, sectionID: sections.last?.id))
                continue
            }
            // Long titles wrap; an emphasised line directly under a heading continues it.
            if let h = headingLine, run.isEmpty, h.page == line.page, h.column == line.column, h.isBold, line.isBold,
               abs(h.fontSize - line.fontSize) < 0.3, h.rect.minY - line.rect.maxY < h.rect.height * 0.5, line.text.count < 60 {
                headingLine = nil
                let more = TextTools.headingCase(TextTools.collapse(line.text))
                sections[sections.count - 1].title += " " + more
                blocks[blocks.count - 1].text += " " + more
                blocks[blocks.count - 1].rect = blocks[blocks.count - 1].rect.union(line.rect)
                continue
            }
            headingLine = nil
            if let last = run.last {
                let sameColumn = last.page == line.page && last.column == line.column
                let gap = last.rect.minY - line.rect.maxY
                let edge = columnLeft[Column(page: line.page, index: line.column)] ?? line.rect.minX
                let indented = line.rect.minX - edge > 6 && line.rect.minX - edge < 30 && last.rect.minX - edge < 4
                let caption = TextTools.firstMatch(#"^\s*(Figure|Table|Algorithm)\s+\d+\s*[:.]"#, in: line.text, options: .caseInsensitive) != nil
                let ends = ".?!:”\")".contains(last.text.trimmingCharacters(in: .whitespacesAndNewlines).last ?? " ")
                let length = run.reduce(0) { $0 + $1.text.count }
                let breaks = sameColumn
                    ? gap > last.rect.height * 0.75 || (indented && ends) || abs(line.fontSize - last.fontSize) > 1.6
                    : ends
                if breaks || caption || (length > 1500 && ends) { flush() }
            }
            run.append(line)
        }
        flush()
        return blocks
    }

    struct Column: Hashable { var page: Int; var index: Int }

    static func leftEdges(_ lines: [PageLine]) -> [Column: CGFloat] {
        Dictionary(grouping: lines) { Column(page: $0.page, index: $0.column) }.mapValues { group in
            let xs = group.map(\.rect.minX).sorted()
            return xs[xs.count / 5]
        }
    }

    static func heading(_ line: PageLine, bodySize: CGFloat, previous: PaperSection?, strict: Bool) -> (number: String?, title: String, level: Int)? {
        let text = TextTools.collapse(line.text)
        guard text.count < 80, text.contains(where: \.isLetter) else { return nil }
        let emphasised = line.isBold || line.fontSize > bodySize + 0.9
        let caps = text.filter(\.isLetter).allSatisfy(\.isUppercase)

        if let m = TextTools.firstMatch(#"^(\d{1,2}(?:\.\d{1,2}){0,3})\.?\s+([A-Z“][^.;]*[^.;,]|[A-Z][^;]*\?)$"#, in: text),
           let number = m[1], let title = m[2], title.count > 2, emphasised || ((!strict || number.contains(".")) && (caps || line.rect.width < 200)),
           follows(number, previous?.number), emphasised || caps || !title.contains(",") {
            guard TextTools.firstMatch(#"^[\d\s.,()%-]+$"#, in: title) == nil,
                  title.filter({ $0.isASCII || $0.isLetter || "–—’“”".contains($0) }).count == title.count else { return nil }
            return (number, TextTools.headingCase(title), number.filter { $0 == "." }.count)
        }
        let named = ["abstract", "introduction", "acknowledgments", "acknowledgements", "acknowledgment", "conclusion", "conclusions", "related work", "appendix"]
        if named.contains(text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". :"))), emphasised || caps || text.count < 20 {
            return (nil, text.capitalized.trimmingCharacters(in: CharacterSet(charactersIn: ". :")), 0)
        }
        return nil
    }

    /// Section numbers only move forward one step, which rejects numbered lists and table rows.
    static func follows(_ number: String, _ previous: String?) -> Bool {
        let n = number.split(separator: ".").compactMap { Int($0) }
        guard let previous else { return n == [1] || n == [0] || n == [1, 1] }
        let p = previous.split(separator: ".").compactMap { Int($0) }
        if n.count == p.count + 1 { return Array(n.dropLast()) == p && n.last! <= 1 }
        guard n.count <= p.count else { return false }
        let k = n.count - 1
        return Array(n[..<k]) == Array(p[..<k]) && n[k] > p[k] && n[k] <= p[k] + 2
    }
}
