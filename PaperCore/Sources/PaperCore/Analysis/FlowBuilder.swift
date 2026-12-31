import CoreGraphics
import Foundation
import PDFKit

/// Separates prose from everything else on the page. Lines that read as sentences become text;
/// whatever ink is left over (figures, tables, code, equations) becomes pictures.
enum FlowBuilder {
    static func build(_ document: PDFDocument, all: [[PageLine]], lines: [PageLine], bibliography: Bibliography.Result, bodySize: CGFloat, analysis: PaperAnalysis) -> [FlowItem] {
        var items: [(order: Double, item: FlowItem)] = []
        let list = bibliography.range ?? 0..<0
        let rows = rows(lines, except: list)
        // A gap in recognised text says more about the recognition than about the paper.
        let lossy: Set<Int> = analysis.isScanned ? [] : Set(Dictionary(grouping: rows.filter { !$0.1.gaps.isEmpty }, by: \.1.page).flatMap { p, rows in
            guard let sheet = document.page(at: p).flatMap(Sheet.init) else { return [Int]() }
            return rows.filter { $0.1.gaps.contains(where: sheet.hasInk) }.map(\.0)
        })
        let headings = Dictionary(grouping: analysis.blocks.filter { $0.kind == .heading }, by: \.page)
        let widths = columnWidths(lines), edges = Blocks.leftEdges(lines)

        func isHeading(_ l: PageLine) -> TextBlock? {
            headings[l.page]?.first { $0.rect.insetBy(dx: -1, dy: -1).contains(CGPoint(x: l.rect.midX, y: l.rect.midY)) }
        }

        /// An equation set on a line of its own: centred, with a relation and hardly a word.
        func isEquation(_ l: PageLine) -> Bool {
            let column = Blocks.Column(page: l.page, index: l.column), edge = edges[column] ?? 0
            return l.rect.minX - edge > 14 && edge + (widths[column] ?? 0) - l.rect.maxX > 14 && hasRelation(l) && wordCount(l.text) < 2
        }

        let leading = usualGap(lines)

        // 1. Group lines that were set together, and decide what each group is.
        var groups: [Group] = []
        for (i, line) in rows {
            let heading = isHeading(line)
            let label = TextTools.firstMatch(#"^\s*(?:Figure|Fig\.|Table|Algorithm|Listing)\s+\d+\s*([:.])"#, in: line.text, options: .caseInsensitive)?[1]
            let last = groups.last?.lines.last?.line
            let follows = last.map { last in
                last.page == line.page && last.column == line.column && abs(last.fontSize - line.fontSize) < 1.2 && last.isMonospaced == line.isMonospaced
                    && last.rect.minY - line.rect.maxY < last.rect.height * 0.75 && line.rect.maxY < last.rect.maxY && isTall(last) == isTall(line) && isEquation(last) == isEquation(line)
            } ?? false
            // "Figure 4. The…" can also be a sentence that happens to start a line.
            let isCaption = label == ":" || (label == "." && !follows)
            if let g = groups.last, !isCaption, heading?.id == g.heading?.id, follows {
                groups[groups.count - 1].lines.append((i, line))
            } else {
                groups.append(Group(lines: [(i, line)], heading: heading, isCaption: isCaption))
            }
        }
        for i in groups.indices {
            let first = groups[i].lines[0].line, column = Blocks.Column(page: first.page, index: first.column)
            groups[i].kind = groups[i].heading == nil && groups[i].lines.contains { lossy.contains($0.index) || isTall($0.line) } ? nil : kind(groups[i], bodySize: bodySize, columnWidth: widths[column] ?? 300, edge: edges[column] ?? first.rect.minX)
        }

        // The reader sets the title and authors itself, so skip the printed ones.
        let opening = groups.firstIndex { $0.lines[0].line.page == 0 && ($0.kind == .heading || $0.lines.count > 4 && $0.kind == .paragraph) }
        let frontMatter = Set(groups[..<(opening ?? 0)].flatMap { $0.lines.map(\.index) })

        // 2. Paragraphs, which may run on past a figure, a column or a page.
        var open: (items: [(index: Int, line: PageLine)], kind: FlowItem.Kind)?
        var passedCaption = false
        func close() {
            passedCaption = false
            guard let run = open else { return }
            open = nil
            let item = item(run.kind, run.items.map(\.line))
            if item.text.count > 1 { items.append((Double(run.items[0].index), item)) }
        }
        for g in groups {
            guard let kind = g.kind, !frontMatter.contains(g.lines[0].index) else { continue }
            if kind == .caption || kind == .note {
                // Set aside from the paragraph they interrupt.
                items.append((Double(g.lines[0].index), item(kind, g.lines.map(\.line))))
                if kind == .caption { passedCaption = true }
                continue
            }
            if kind == .heading {
                close()
                var h = item(.heading, g.lines.map(\.line))
                if let block = g.heading {
                    h.text = block.text; h.scripts = []
                    h.level = analysis.section(block.sectionID)?.level ?? 0
                    if let n = TextTools.firstMatch(#"^(\d+(?:\.\d+)*)\s"#, in: block.text)?[1] { h.level = n.filter { $0 == "." }.count }
                    h.lines = [.init(start: 0, place: PageRect(page: block.page, rect: block.rect))]
                } else { h.level = 2 }
                items.append((Double(g.lines[0].index), h))
                continue
            }
            for (i, line) in g.lines {
                if let last = open?.items.last?.line {
                    let edge = edges[Blocks.Column(page: line.page, index: line.column)] ?? line.rect.minX
                    let ends = ".?!:”\")".contains(last.text.trimmingCharacters(in: .whitespacesAndNewlines).last ?? " ")
                    let sameColumn = last.page == line.page && last.column == line.column
                    let gap = last.rect.minY - line.rect.maxY
                    let indented = line.rect.minX - edge > 6 && line.rect.minX - edge < 30 && line.rect.minX - last.rect.minX > 4
                    let bullet = TextTools.firstMatch(#"^\s*([•◦▪–∙·]|\(?[a-z0-9]{1,2}[.)])\s"#, in: line.text) != nil
                    let resumes = passedCaption && !ends && line.text.first(where: \.isLetter)?.isLowercase == true
                    if resumes { passedCaption = false }
                    else if sameColumn ? gap > last.rect.height * 0.75 || (ends && gap > leading + last.rect.height * 0.18) || (indented && ends) || (bullet && ends) : ends { close() }
                }
                if open == nil { open = ([], .paragraph) }
                open!.items.append((i, line))
            }
        }
        close()

        // 3. The reference list.
        if let range = bibliography.range, let heading = bibliography.heading {
            items.append((Double(range.lowerBound), FlowItem(id: 0, kind: .heading, text: "References", printedSize: bodySize, lines: [.init(start: 0, place: PageRect(page: heading.page, rect: heading.rect))])))
            for (i, e) in bibliography.entries.enumerated() {
                let label = e.key.count <= 4 ? "[\(e.key)] " : ""
                items.append((Double(range.lowerBound) + Double(i + 1) / 1000, FlowItem(id: 0, kind: .reference, text: label + e.text, printedSize: bodySize, lines: [.init(start: 0, place: e.location)], reference: e.key)))
            }
        }

        // 4. Pictures, from the ink nothing above accounts for.
        let firstBody = opening.map { groups[$0].lines.map(\.line.rect).map(\.maxY).max() ?? .infinity } ?? .infinity
        let kept = Set(groups.filter { $0.kind != nil }.flatMap { $0.lines.map(\.index) })
        // Blank whole paragraphs, not just their lines: symbols poke out between lines, and the text behind a scan is often askew.
        let paragraphs = Dictionary(grouping: groups.filter { $0.kind != nil && $0.lines.count > 1 }, by: { $0.lines[0].line.page })
            .mapValues { $0.map { g in g.lines.map(\.line.rect).reduce(g.lines[0].line.rect) { $0.union($1) }.insetBy(dx: -4, dy: -3) } }
        var found: [(page: Int, rect: CGRect, order: Double)] = []
        for p in 0..<document.pageCount {
            guard let page = document.page(at: p) else { continue }
            let here = rows.map { (offset: $0.0, element: $0.1) }.filter { $0.element.page == p } + list.filter { lines[$0].page == p }.map { (offset: $0, element: lines[$0]) }
            let covered = here.filter { kept.contains($0.offset) || list.contains($0.offset) || frontMatter.contains($0.offset) }
            // Running heads were dropped from `lines` but are still printed.
            let furniture = all[p].filter { l in !here.contains { $0.element.rect.contains(l.rect) } }.map(\.rect)
            for region in LeftoverInk.regions(page, covered: covered.map(\.element.rect) + furniture + (paragraphs[p] ?? []), within: analysis.contentBox) {
                if p == 0, region.midY > firstBody { continue }
                let order = position(region, covered.map { (Double($0.offset), $0.element.rect) }) ?? (here.first.map { Double($0.offset) } ?? Double(lines.filter { $0.page < p }.count)) - 0.5
                found.append((p, region, order))
            }
        }
        for f in found {
            // The same small thing at the same height on page after page is a footer or a logo.
            let repeats = Set(found.filter { abs($0.rect.minY - f.rect.minY) < 7 && abs($0.rect.height - f.rect.height) < 7 }.map(\.page)).count
            let texts = rows.filter { $0.1.page == f.page && kept.contains($0.0) }.map(\.1.rect)
            let isOutside = texts.allSatisfy { $0.minY > f.rect.midY } || texts.allSatisfy { $0.maxY < f.rect.midY }
            if repeats > 2, f.rect.height < 50, isOutside { continue }
            items.append((f.order, FlowItem(id: 0, kind: .picture, printedSize: bodySize, lines: [.init(start: 0, place: PageRect(page: f.page, rect: f.rect))])))
        }

        var out = items.enumerated().sorted { ($0.element.order, $0.offset) < ($1.element.order, $1.offset) }.map(\.element.item)
        for i in out.indices { out[i].id = i }
        cite(&out, analysis, document)
        link(&out, analysis, document)

        // Some papers are only good to read as printed: scans with little text behind them, and PDFs whose symbols
        // have none, where the prose would quietly lose its variables.
        let prose = out.filter { $0.kind != .picture }.reduce(0) { $0 + $1.text.count }
        let isReadable = prose > 2000 && Double(prose) > 0.5 * Double(lines.reduce(0) { $0 + $1.text.count }) && lossy.count * 25 < rows.count
        return isReadable ? out : []
    }

    private static func hasRelation(_ l: PageLine) -> Bool { l.text.contains(where: "=≤≥∈→←⇒≈≡∑∏∫".contains) }

    private static func wordCount(_ s: String) -> Int {
        TextTools.collapse(s).split(separator: " ").count { w in w.count >= 3 && w.allSatisfy { $0.isLetter || ".,;:".contains($0) } }
    }

    /// Taller than its type: a displayed fraction, or several lines PDFKit ran together.
    private static func isTall(_ l: PageLine) -> Bool { l.rect.height > l.fontSize * 2.2 }

    /// Lines in reading order, with pieces of one printed line put back together. Inline maths often splits them.
    private static func rows(_ lines: [PageLine], except list: Range<Int>) -> [(Int, PageLine)] {
        var out: [(Int, PageLine)] = []
        for (i, line) in lines.enumerated() where !list.contains(i) {
            if let last = out.last?.1, last.page == line.page, last.column == line.column,
               min(last.rect.maxY, line.rect.maxY) - max(last.rect.minY, line.rect.minY) > 0.5 * min(last.rect.height, line.rect.height) {
                let (a, b) = last.rect.minX <= line.rect.minX ? (last, line) : (line, last)
                var joined = a.text.count >= b.text.count ? a : b
                joined.text = a.text.trimmingCharacters(in: .newlines) + " " + b.text
                joined.rich = a.rich.trimmingCharacters(in: .newlines) + " " + b.rich
                joined.rect = a.rect.union(b.rect)
                joined.gaps = a.gaps + b.gaps
                joined.isBold = a.isBold && b.isBold
                out[out.count - 1].1 = joined
            } else { out.append((i, line)) }
        }
        return out
    }

    /// Whether most pages are one large picture, with any text only recognised from it.
    static func isScanned(_ document: PDFDocument) -> Bool {
        let scans = (0..<document.pageCount).count { i in
            guard let page = document.page(at: i)?.pageRef?.dictionary else { return false }
            var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?, found = false
            guard CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
                  CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return false }
            CGPDFDictionaryApplyBlock(objects, { _, value, _ in
                var stream: CGPDFStreamRef?, w: CGPDFInteger = 0, h: CGPDFInteger = 0
                if CGPDFObjectGetValue(value, .stream, &stream), let stream, let d = CGPDFStreamGetDictionary(stream),
                   CGPDFDictionaryGetInteger(d, "Width", &w), CGPDFDictionaryGetInteger(d, "Height", &h), w > 900, h > 1200 { found = true }
                return !found
            }, nil)
            return found
        }
        return scans * 2 > document.pageCount
    }

    private struct Group {
        var lines: [(index: Int, line: PageLine)]
        var heading: TextBlock?
        var isCaption: Bool
        var kind: FlowItem.Kind?
    }

    private static func columnWidths(_ lines: [PageLine]) -> [Blocks.Column: CGFloat] {
        Dictionary(grouping: lines) { Blocks.Column(page: $0.page, index: $0.column) }.mapValues { group in
            let w = group.map(\.rect.width).sorted()
            return w[min(w.count - 1, w.count * 7 / 10)]
        }
    }

    /// The space between two lines of one paragraph, so a slightly larger one can be read as a break.
    private static func usualGap(_ lines: [PageLine]) -> CGFloat {
        let gaps = zip(lines, lines.dropFirst()).filter { $0.page == $1.page && $0.column == $1.column && $0.rect.minY > $1.rect.minY && $0.text.count > 30 }
            .map { $0.rect.minY - $1.rect.maxY }.sorted()
        return gaps.isEmpty ? 2 : gaps[gaps.count / 2]
    }

    /// Nil means it isn't prose, and should be shown as printed.
    private static func kind(_ g: Group, bodySize: CGFloat, columnWidth: CGFloat, edge: CGFloat) -> FlowItem.Kind? {
        if g.heading != nil { return .heading }
        if g.isCaption { return .caption }
        let ls = g.lines.map(\.line), first = ls[0]
        guard ls.filter(\.isMonospaced).count * 2 < ls.count else { return nil }
        let words = ls.flatMap { TextTools.collapse($0.text).split(separator: " ") }
        let plain = words.filter { w in w.filter(\.isLetter).count >= 2 && Double(w.filter { $0.isLetter && $0.isASCII }.count) > 0.6 * Double(w.count) }
        let wordiness = Double(plain.count) / Double(max(1, words.count))
        // Characters per point against what this size normally holds. Gaps between table cells bring it down.
        let density = ls.map { CGFloat($0.text.count) * $0.fontSize * 0.45 / max(1, $0.rect.width) }.sorted()[ls.count / 2]
        let widest = ls.map(\.rect.width).max()!, small = first.fontSize < bodySize - 0.8
        let size = ls.map(\.fontSize).sorted()[ls.count / 2]
        guard wordiness > 0.5, density > 0.68 else { return nil }
        // A displayed equation: set in from the edge, with a relation in it and few words.
        let relation = ls.contains(where: hasRelation), prose = ls.reduce(0) { $0 + wordCount($1.text) }
        if relation, ls.count <= 3, prose < (first.rect.minX - edge > 14 ? 5 : 2) { return nil }
        // Pseudocode with numbered lines.
        if ls.count > 2, ls.count(where: { TextTools.firstMatch(#"^\s*\d{1,2}:?\s"#, in: $0.text) != nil }) * 2 > ls.count { return nil }
        let ends = ".?!:,;".contains(TextTools.collapse(ls.last!.text).last ?? " ")
        if ls.count == 1 {
            if first.isBold, !small, words.count < 12, first.rect.minX - edge < 16, !ends || words.count < 4 { return .heading }
            let inset = first.rect.minX - edge
            guard plain.count >= 2, inset < 40, inset < 8 || density >= 0.8, abs(size - bodySize) < 1.3 || widest > columnWidth * 0.6 else { return nil }
            let short = abs(inset) < 4 && !relation && abs(size - bodySize) < 0.6
            return ends || short || widest > columnWidth * 0.5 ? (small ? .note : .paragraph) : nil
        }
        // Figure labels stack in short lines; prose fills its measure.
        guard widest > columnWidth * 0.6 else { return nil }
        if ls.count > 3 {
            let full = ls.dropLast().count { $0.rect.width > widest * 0.72 }
            guard Double(full) > 0.45 * Double(ls.count - 1) else { return nil }
        }
        return small && size < bodySize - 0.8 ? .note : .paragraph
    }

    /// Joins printed lines into prose, keeping track of where each began and which characters were scripts.
    static func item(_ kind: FlowItem.Kind, _ lines: [PageLine]) -> FlowItem {
        var text = "", starts: [Int] = []
        for l in lines {
            let line = TextTools.collapse(l.rich.isEmpty ? l.text : l.rich)
            if text.hasSuffix("-"), line.first?.isLowercase == true, text.dropLast().last?.isLetter == true {
                // "English-" + "to-German" was hyphenated already; "toler-" + "ant" wasn't.
                if line.prefix(while: { $0 != " " }).dropLast().contains("-") {} else { text.removeLast() }
            }
            else if !text.isEmpty, !text.hasSuffix("/") { text += " " }
            starts.append((text as NSString).length)
            text += line
        }
        // PDFKit puts a space between a script and the punctuation after it.
        for mark in [",", ".", ";", ":", ")", "]"] { text = text.replacingOccurrences(of: "\(Scripts.end) \(mark)", with: "\(Scripts.end)\u{E003}\(mark)") }
        // Take the script marks out again, moving everything after them back.
        var plain = "", scripts: [FlowItem.Script] = [], removed: [Int] = [], at = 0, begun: (Int, Bool)?
        for ch in text {
            switch ch {
            case Scripts.sub, Scripts.sup: begun = ((plain as NSString).length, ch == Scripts.sup); removed.append(at)
            case Scripts.end:
                let end = (plain as NSString).length
                if let (s, up) = begun, end > s { scripts.append(.init(start: s, length: end - s, raised: up)) }
                begun = nil; removed.append(at)
            case "\u{E003}": removed.append(at)
            default: plain.append(ch)
            }
            at += ch.utf16.count
        }
        let moved = starts.map { s in s - removed.count { $0 < s } }
        return FlowItem(id: 0, kind: kind, text: plain, printedSize: lines[0].fontSize,
                        lines: zip(moved, lines).map { .init(start: $0, place: PageRect(page: $1.page, rect: $1.rect)) }, scripts: scripts)
    }

    /// Just before the text printed under a picture, or after the text above it.
    private static func position(_ r: CGRect, _ lines: [(order: Double, rect: CGRect)]) -> Double? {
        let near = lines.filter { min($0.rect.maxX, r.maxX) - max($0.rect.minX, r.minX) > 4 }
        if let below = near.filter({ $0.rect.midY < r.midY }).map(\.order).min() { return below - 0.5 }
        return near.map(\.order).max().map { $0 + 0.5 }
    }

    private static let prose: Set<FlowItem.Kind> = [.paragraph, .caption, .note]

    private static func cite(_ items: inout [FlowItem], _ analysis: PaperAnalysis, _ document: PDFDocument) {
        let matcher = Matcher(analysis.references), byPage = Dictionary(grouping: analysis.mentions, by: \.page)
        var placed = Set<Int>()
        for i in items.indices where prose.contains(items[i].kind) {
            let item = items[i]
            for (range, cited) in matcher.matches(item.text) {
                guard let place = item.places(range.location..<NSMaxRange(range)).first else { continue }
                let mention = byPage[place.page]?.filter { Set($0.keys).isSubset(of: cited) }.min { a, b in
                    distance(a.rects[0], place.rect) < distance(b.rects[0], place.rect)
                }
                if let mention { items[i].citations.append(.init(start: range.location, length: range.length, mention: mention.id)); placed.insert(mention.id) }
            }
        }
        // The rest were found some other way, so go by where they are printed.
        for m in analysis.mentions where !placed.contains(m.id) {
            for r in m.rects {
                guard let (i, range) = locate(PageRect(page: m.page, rect: r), items, document), !isTaken(range, items[i]) else { continue }
                items[i].citations.append(.init(start: range.location, length: range.length, mention: m.id))
            }
        }
    }

    /// Makes cross-references work: those the PDF links, and those it only prints.
    private static func link(_ items: inout [FlowItem], _ analysis: PaperAnalysis, _ document: PDFDocument) {
        var targets: [String: Int] = [:]
        for (i, item) in items.enumerated() {
            if item.kind == .caption, let m = TextTools.firstMatch(#"^\s*(Fig|Tab|Alg|List)\w*\.?\s+([A-Z]?\.?\d+)"#, in: item.text, options: .caseInsensitive) {
                // Land on the figure when it is printed above its caption.
                let isBelow = i > 0 && items[i - 1].kind == .picture && items[i - 1].place.page == item.place.page
                targets[m[1]!.lowercased() + m[2]!, default: isBelow ? i - 1 : i] += 0
            } else if item.kind == .heading, let m = TextTools.firstMatch(#"^(?:Appendix\s+)?(\d+(?:\.\d+)*|[A-Z](?:\.\d+)*)\.?\s"#, in: item.text) {
                targets["sec" + m[1]!, default: i] += 0
            }
        }
        let number = #"(?:[A-Z]?\.?\d+(?:\.\d+)*|[A-Z](?:\.\d+)*\b)"#
        let pattern = #"(?:\b(Fig|Tab|Alg|List|Sec|App)(?:ures?|s?\.|les?|orithms?|ings?|tions?|endix|endices)\s*|(§)§?\s*)(\#(number)(?:(?:,\s*(?:and\s+)?|\s+and\s+)\#(number))*)"#
        for i in items.indices where prose.contains(items[i].kind) {
            let ns = items[i].text as NSString
            for m in TextTools.matches(pattern, in: items[i].text, options: []) {
                // "Section 4 of [12]" is in another paper.
                let rest = ns.substring(with: NSRange(location: NSMaxRange(m.range), length: min(8, ns.length - NSMaxRange(m.range))))
                if TextTools.firstMatch(#"^\s+(of|in)\s+\["#, in: rest) != nil { continue }
                let word = m.range(at: 1).location == NSNotFound ? "sec" : ns.substring(with: m.range(at: 1)).lowercased(), list = m.range(at: 3)
                for (n, found) in TextTools.matches(number, in: ns.substring(with: list)).enumerated() {
                    let printed = NSRange(location: list.location + found.range.location, length: found.range.length)
                    guard let target = targets[(word == "app" ? "sec" : word) + ns.substring(with: printed)], target != i, target != i - 1 || items[i].kind != .caption else { continue }
                    let range = n == 0 ? NSRange(location: m.range.location, length: NSMaxRange(printed) - m.range.location) : printed
                    if !isTaken(range, items[i]) { items[i].links.append(.init(start: range.location, length: range.length, target: .item(target))) }
                }
            }
        }
        for l in analysis.links {
            guard let (i, range) = locate(PageRect(page: l.page, rect: l.rect), items, document), !isTaken(range, items[i]) else { continue }
            switch l.target {
            case .url(let url): items[i].links.append(.init(start: range.location, length: range.length, target: .url(url)))
            case .page(let page, let point):
                if let t = item(at: point, page: page, items), t != i { items[i].links.append(.init(start: range.location, length: range.length, target: .item(t))) }
            }
        }
    }

    private static func isTaken(_ r: NSRange, _ item: FlowItem) -> Bool {
        (item.citations.map { NSRange(location: $0.start, length: $0.length) } + item.links.map { NSRange(location: $0.start, length: $0.length) })
            .contains { NSIntersectionRange($0, r).length > 0 }
    }

    /// The words printed in a small region, found again in the text. The region says roughly where; the words say exactly.
    private static func locate(_ place: PageRect, _ items: [FlowItem], _ document: PDFDocument) -> (Int, NSRange)? {
        for (i, item) in items.enumerated() where prose.contains(item.kind) {
            guard let near = item.range(of: place) else { continue }
            guard let words = document.page(at: place.page)?.selection(for: place.rect.insetBy(dx: 0, dy: place.rect.height * 0.25))?.string.map(TextTools.collapse), !words.isEmpty else { return nil }
            let ns = item.text as NSString, reach = max(0, near.lowerBound - 12), end = min(ns.length, near.upperBound + 12 + words.utf16.count)
            guard reach < end else { return nil }
            let window = ns.substring(with: NSRange(location: reach, length: end - reach))
            let best = TextTools.matches(NSRegularExpression.escapedPattern(for: words), in: window).map(\.range)
                .min { abs(reach + $0.location - near.lowerBound) < abs(reach + $1.location - near.lowerBound) }
            return best.map { (i, NSRange(location: reach + $0.location, length: $0.length)) }
        }
        return nil
    }

    /// What a link into the page lands on: the first thing below it, in its column.
    private static func item(at p: CGPoint, page: Int, _ items: [FlowItem]) -> Int? {
        let below = items.indices.flatMap { i in items[i].lines.filter { $0.place.page == page && $0.place.rect.maxY < p.y + 6 }.map { (i, $0.place.rect) } }
        let column = below.filter { $0.1.maxX > p.x && $0.1.minX < p.x + 60 }
        return (p.x > 0 && !column.isEmpty ? column : below).max { $0.1.maxY < $1.1.maxY }?.0 ?? items.firstIndex { $0.place.page == page }
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat { hypot(a.midX - b.midX, a.midY - b.midY) }
}

/// A page drawn in grey at one pixel per point.
final class Sheet {
    let width: Int, height: Int
    let box: CGRect
    private let context: CGContext

    init?(_ page: PDFPage) {
        box = page.bounds(for: .cropBox)
        (width, height) = (Int(box.width), Int(box.height))
        guard let ref = page.pageRef, (50..<4000).contains(width), (50..<4000).contains(height),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context = c
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        c.translateBy(x: -box.minX, y: -box.minY)
        c.saveGState()
        c.drawPDFPage(ref)
        c.restoreGState()
        c.setFillColor(gray: 1, alpha: 1)
    }

    /// Blanks long thin upright rules in the outer margins, such as change bars, which would tie a whole column together.
    func eraseMarginBars(outside text: ClosedRange<CGFloat>) {
        for x in 0..<width where CGFloat(x) + box.minX < text.lowerBound - 2 || CGFloat(x) + box.minX > text.upperBound + 2 {
            var run = 0, longest = 0
            for y in 0..<height { run = isDark(x, y) ? run + 1 : 0; longest = max(longest, run) }
            if longest > 60 { erase(CGRect(x: CGFloat(x) + box.minX - 0.5, y: box.minY, width: 2, height: box.height)) }
        }
    }

    func erase(_ r: CGRect) { context.fill(r) }

    /// Rows run top to bottom.
    func isDark(_ x: Int, _ y: Int) -> Bool { context.data!.assumingMemoryBound(to: UInt8.self)[y * width + x] < 205 }

    /// A line drawn across the page, rather than a line of small type.
    func isRule(_ r: CGRect) -> Bool {
        let xs = max(0, Int(r.minX - box.minX))..<min(width, max(1, Int(r.maxX - box.minX))), top = height - Int(r.maxY - box.minY)
        guard xs.lowerBound < xs.upperBound else { return true }
        return (max(0, top)..<min(height, max(1, top + Int(r.height)))).count { y in xs.contains { isDark($0, y) } } <= 3
    }

    /// Whether something the size of a letter is printed inside a rectangle in page space.
    func hasInk(_ r: CGRect) -> Bool {
        let inner = r.insetBy(dx: 1, dy: r.height * 0.15).offsetBy(dx: -box.minX, dy: -box.minY)
        let xs = max(0, Int(inner.minX))..<max(0, min(width, Int(inner.maxX))), ys = max(0, height - Int(inner.maxY))..<max(0, min(height, height - Int(inner.minY)))
        guard xs.lowerBound < xs.upperBound, ys.lowerBound < ys.upperBound else { return false }
        return ys.reduce(0) { n, y in n + xs.count { isDark($0, y) } } >= 6
    }
}

/// Finds the parts of a page that still have ink once the text we know about is blanked out.
enum LeftoverInk {
    /// Points per grid cell.
    private static let cell = 4

    static func regions(_ page: PDFPage, covered: [CGRect], within content: CGRect?) -> [CGRect] {
        guard let sheet = Sheet(page) else { return [] }
        let box = sheet.box, w = sheet.width, h = sheet.height
        for r in covered { sheet.erase(r.insetBy(dx: -2, dy: -1.2)) }
        if let left = covered.map(\.minX).min(), let right = covered.map(\.maxX).max() { sheet.eraseMarginBars(outside: left...right) }

        let gw = w / cell + 1, gh = h / cell + 1
        var ink = [Bool](repeating: false, count: gw * gh)
        for y in 0..<h { for x in 0..<w where sheet.isDark(x, y) { ink[(y / cell) * gw + x / cell] = true } }

        // Join cells that touch or nearly touch.
        var seen = [Bool](repeating: false, count: gw * gh), boxes: [CGRect] = []
        for start in ink.indices where ink[start] && !seen[start] {
            var stack = [start], x0 = gw, x1 = 0, y0 = gh, y1 = 0
            seen[start] = true
            while let i = stack.popLast() {
                let x = i % gw, y = i / gw
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                for dy in -2...2 { for dx in -3...3 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < gw, ny < gh else { continue }
                    let n = ny * gw + nx
                    if ink[n], !seen[n] { seen[n] = true; stack.append(n) }
                } }
            }
            // Bitmap rows run top to bottom; the page runs bottom to top.
            let r = CGRect(x: x0 * cell, y: h - (y1 + 1) * cell, width: (x1 - x0 + 1) * cell, height: (y1 - y0 + 1) * cell)
            boxes.append(r.offsetBy(dx: box.minX, dy: box.minY))
        }
        if let content { boxes.removeAll { !content.insetBy(dx: -4, dy: -4).contains(CGPoint(x: $0.midX, y: $0.midY)) } }
        // Tall symbols poke out of a line of prose, and rules are only rules.
        boxes.removeAll { b in
            if b.height <= 8, b.width > 30, sheet.isRule(b) { return true }
            let overlap = covered.map { $0.intersection(b) }.filter { !$0.isNull }.reduce(0) { $0 + $1.width * $1.height }
            return b.height < 26 && overlap > 0.3 * b.width * b.height
        }
        return merged(boxes, around: covered).filter { $0.width > 14 && $0.height > 7 && $0.width * $0.height > 260 }
            .map { $0.insetBy(dx: -3, dy: -3).intersection(box) }
    }

    /// Joins the parts of one figure or one equation, unless prose runs between them.
    private static func merged(_ input: [CGRect], around prose: [CGRect]) -> [CGRect] {
        var boxes = input, changed = true
        while changed {
            changed = false
            outer: for i in boxes.indices { for j in boxes.indices where j > i {
                let a = boxes[i], b = boxes[j], u = a.union(b)
                let sideBySide = min(a.maxY, b.maxY) - max(a.minY, b.minY) > 0.4 * min(a.height, b.height)
                let stacked = min(a.maxX, b.maxX) - max(a.minX, b.minX) > 0 && max(a.minY, b.minY) - min(a.maxY, b.maxY) < 16
                guard a.intersects(b) || sideBySide || stacked,
                      !prose.contains(where: { let o = $0.intersection(u); return !o.isNull && o.width > 3 && o.height > 3 && o.width * o.height > 0.25 * $0.width * $0.height }) else { continue }
                boxes[i] = u; boxes.remove(at: j); changed = true
                break outer
            } }
        }
        return boxes
    }
}
