import Foundation
import PaperCore

for path in CommandLine.arguments.dropFirst() where !path.hasPrefix("-") {
    let started = Date()
    guard let a = PaperAnalyzer.analyze(url: URL(filePath: path)) else { print(path, "unreadable"); continue }
    let ms = Int(Date().timeIntervalSince(started) * 1000)
    let cited = Set(a.mentions.flatMap(\.keys)).count
    print("== \((path as NSString).lastPathComponent)  \(ms)ms  blocks \(a.blocks.count)  sections \(a.sections.count)  refs \(a.references.count) (titled \(a.references.filter { $0.title != nil }.count))  mentions \(a.mentions.count) covering \(cited)  links \(a.links.count)")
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
