import Foundation
import PaperCore

for path in CommandLine.arguments.dropFirst() where !path.hasPrefix("-") {
    let started = Date()
    guard let a = PaperAnalyzer.analyze(url: URL(filePath: path)) else { print(path, "unreadable"); continue }
    let ms = Int(Date().timeIntervalSince(started) * 1000)
    let cited = Set(a.mentions.flatMap(\.keys)).count
    print("== \((path as NSString).lastPathComponent)  \(ms)ms  blocks \(a.blocks.count)  sections \(a.sections.count)  refs \(a.references.count) (titled \(a.references.filter { $0.title != nil }.count))  mentions \(a.mentions.count) covering \(cited)  links \(a.links.count)\(a.isScanned ? "  scanned" : "")")
    print("   title: \(a.extracted.title)  abstract: \(a.extracted.abstract?.count ?? 0)")
    guard CommandLine.arguments.contains("-v") else { continue }
    for s in a.sections { print("   §", String(repeating: "  ", count: s.level) + (s.number ?? ""), s.title, "p\(s.page + 1)") }
    for r in a.references { print("   [\(r.key)] \(r.authors ?? "—") | \(r.title ?? "—") | \(r.year ?? 0)") }
    for m in a.mentions.prefix(6) { print("   @p\(m.page + 1)", m.keys, m.context) }
}
if CommandLine.arguments.contains("-a") {
    for path in CommandLine.arguments.dropFirst() where !path.hasPrefix("-") {
        print("\n##", path, "\n", PaperAnalyzer.analyze(url: URL(filePath: path))?.extracted.abstract ?? "")
    }
}
// The paper as the text view would set it.
if CommandLine.arguments.contains("-f") {
    for path in CommandLine.arguments.dropFirst() where !path.hasPrefix("-") {
        for i in PaperAnalyzer.analyze(url: URL(filePath: path))?.flow ?? [] {
            let r = i.place.rect
            print("\(i.kind) p\(i.place.page + 1)", i.kind == .picture ? "\(Int(r.minX)) \(Int(r.minY)) \(Int(r.width)) \(Int(r.height))" : i.text)
        }
    }
}
// What a tap can reach in the text view.
if CommandLine.arguments.contains("-l") {
    for path in CommandLine.arguments.dropFirst() where !path.hasPrefix("-") {
        guard let a = PaperAnalyzer.analyze(url: URL(filePath: path)) else { continue }
        let placed = Set(a.flow.flatMap { $0.citations.map(\.mention) })
        let missed = a.mentions.filter { !placed.contains($0.id) }
        print("\((path as NSString).lastPathComponent): refs \(a.references.count)  mentions \(a.mentions.count)  in text \(placed.count)  links \(a.links.count)  followed \(a.flow.reduce(0) { $0 + $1.links.count })  flow \(a.flow.count)")
        if CommandLine.arguments.contains("-v") {
            for i in a.flow { for l in i.links {
                var to = ""
                if case .item(let n) = l.target { to = "\(a.flow[n].kind) \(a.flow[n].text.prefix(40))" } else if case .url(let u) = l.target { to = u.absoluteString }
                print("   “\((i.text as NSString).substring(with: NSRange(location: l.start, length: l.length)))” →", to)
            } }
        }
        for m in missed.prefix(6) { print("   missed", m.keys, "p\(m.page + 1)", m.context.prefix(90)) }
    }
}
