import PaperCore
import PDFKit
import SwiftUI
import UIKit

/// What the reader needs from whichever view is showing the paper.
@MainActor protocol ReadingSurface: AnyObject {
    func go(to anchor: TextAnchor)
    func go(to position: ReadingPosition)
    func go(to section: PaperSection)
}

/// The paper as one column of text, for screens too narrow for a printed page.
struct TextCanvas: UIViewRepresentable {
    let model: ReaderModel
    let theme: ReadingTheme
    let annotationStamp: Int
    let marksCitations: Bool
    let scale: Double

    func makeCoordinator() -> TextController { TextController(model: model) }
    func makeUIView(context: Context) -> UIView { context.coordinator.view }
    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.update(theme: theme, marksCitations: marksCitations, scale: scale, stamp: annotationStamp)
    }
    static func dismantleUIView(_ view: UIView, coordinator: TextController) { coordinator.tearDown() }
}

final class PaperTextView: UITextView {
    var onLayout: (() -> Void)?
    private var laidOutWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - laidOutWidth) > 0.5 { laidOutWidth = bounds.width; onLayout?() }
    }
}

/// Drives the text view: setting the type, position, taps, highlights.
final class TextController: NSObject, ReadingSurface {
    let view: PaperTextView
    private unowned let model: ReaderModel
    private let items: [FlowItem]
    /// Where each item starts in the whole text.
    private var starts: [Int] = []
    private var sections: [PaperSection?] = []
    private var marks: [(range: NSRange, annotation: Annotation)] = []
    private var settings: (theme: ReadingTheme, marksCitations: Bool, scale: Double)?
    private var stamp = -1
    private var restoring = false
    private var touchDown: TimeInterval = 0
    private var lastFollowed: TimeInterval = 0
    private let flash = CAShapeLayer()

    init(model: ReaderModel) {
        self.model = model
        items = model.analysis?.flow ?? []
        // TextKit 1 lays the whole paper out up front, so jumps land exactly and the scroll bar tells the truth.
        view = PaperTextView(usingTextLayoutManager: false)
        super.init()
        view.isEditable = false
        view.delegate = self
        view.contentInsetAdjustmentBehavior = .never
        view.showsHorizontalScrollIndicator = false
        view.linkTextAttributes = [:]
        view.textContainer.lineFragmentPadding = 0
        view.layoutManager.allowsNonContiguousLayout = false
        view.topEdgeEffect.isHidden = true
        view.accessibilityIdentifier = "paper"
        view.onLayout = { [weak self] in self?.refit() }
        view.layer.addSublayer(flash)
        flash.opacity = 0
        sections = Self.sections(items, model.analysis)
        model.canvas = self
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        view.addGestureRecognizer(tap)
    }

    func tearDown() { model.savePosition() }

    /// The section each item falls in. Headings are matched to the contents list, which may come from the PDF's own outline.
    private static func sections(_ items: [FlowItem], _ analysis: PaperAnalysis?) -> [PaperSection?] {
        var current: PaperSection?
        let all = analysis?.sections ?? []
        return items.map { item in
            if item.kind == .heading {
                let title = item.text.lowercased()
                let here = all.filter { $0.page == item.place.page }
                current = here.first { title.hasSuffix($0.title.lowercased()) }
                    ?? here.min { abs($0.y - item.place.rect.maxY) < abs($1.y - item.place.rect.maxY) }.flatMap { abs($0.y - item.place.rect.maxY) < 16 ? $0 : nil }
                    ?? current
            }
            return current
        }
    }

    // MARK: Setting the type

    func update(theme: ReadingTheme, marksCitations: Bool, scale: Double, stamp: Int) {
        let same = settings.map { $0 == (theme, marksCitations, scale) } ?? false
        if !same {
            let position = settings == nil ? model.savedPosition : currentPosition()
            settings = (theme, marksCitations, scale)
            ThemedPage.theme = theme
            view.backgroundColor = theme.background
            view.attributedText = compose()
            self.stamp = -1
            applyInsets()
            restore(position)
        }
        if self.stamp != stamp { self.stamp = stamp; showAnnotations() }
    }

    private func compose() -> NSAttributedString {
        guard let settings else { return NSAttributedString() }
        let type = Typesetter(theme: settings.theme, scale: settings.scale)
        let out = NSMutableAttributedString()
        out.append(type.title(model.paper))
        starts = []
        for item in items {
            starts.append(out.length)
            if item.kind == .picture {
                out.append(type.picture(item, document: model.document))
                continue
            }
            let text = NSMutableAttributedString(attributedString: type.text(item))
            for c in item.citations where c.start + c.length <= item.text.utf16.count {
                let range = NSRange(location: c.start, length: c.length)
                text.addAttributes([.link: URL(string: "paperlog:cite/\(c.mention)")!, .foregroundColor: type.ink], range: range)
                if settings.marksCitations { text.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: type.ink.withAlphaComponent(0.35)], range: range) }
            }
            for l in item.links where l.start + l.length <= item.text.utf16.count {
                let url = switch l.target { case .item(let i): URL(string: "paperlog:item/\(i)")!; case .url(let url): url }
                text.addAttributes([.link: url, .foregroundColor: type.ink], range: NSRange(location: l.start, length: l.length))
            }
            out.append(text)
        }
        return out
    }

    private func applyInsets() {
        let safe = view.window?.safeAreaInsets ?? .zero
        // A comfortable measure on anything wider than a phone.
        let side = max(20, (view.bounds.width - 660) / 2)
        let insets = UIEdgeInsets(top: safe.top + 60, left: side, bottom: safe.bottom + 90, right: side)
        if view.textContainerInset != insets { view.textContainerInset = insets }
        view.verticalScrollIndicatorInsets = UIEdgeInsets(top: safe.top + 44, left: 0, bottom: safe.bottom, right: 0)
    }

    private func refit() {
        guard settings != nil, view.bounds.width > 0 else { return }
        let position = model.savedPosition
        restoring = true
        applyInsets()
        restore(position)
    }

    // MARK: Position

    private var topInset: CGFloat { view.textContainerInset.top - 8 }

    private func item(at character: Int) -> Int? {
        var low = 0, high = starts.count
        while low < high { let m = (low + high) / 2; if starts[m] <= character { low = m + 1 } else { high = m } }
        return low > 0 ? low - 1 : nil
    }

    private func character(atHeight y: CGFloat) -> Int {
        let p = CGPoint(x: 1, y: y - view.textContainerInset.top)
        return view.layoutManager.characterIndexForGlyph(at: view.layoutManager.glyphIndex(for: p, in: view.textContainer))
    }

    /// The printed line that starts at or just after the top of the screen.
    private func currentPosition() -> ReadingPosition? {
        guard !items.isEmpty, view.bounds.height > 0 else { return nil }
        let top = character(atHeight: view.contentOffset.y + topInset + 4)
        guard let i = item(at: top) else { return position(items[0], line: 0) }
        let local = top - starts[i], line = items[i].lines.firstIndex { $0.start >= local } ?? items[i].lines.count - 1
        return position(items[i], line: line)
    }

    private func position(_ item: FlowItem, line: Int) -> ReadingPosition {
        let place = item.lines[line].place
        return ReadingPosition(page: place.page, y: place.rect.maxY, x: place.rect.minX)
    }

    /// The character printed at a place on a page.
    private func character(at position: ReadingPosition) -> Int? {
        var nearest: (Int, CGFloat)?
        for (i, item) in items.enumerated() {
            for line in item.lines where line.place.page == position.page {
                let r = line.place.rect
                if let x = position.x {
                    let d = abs(r.maxY - position.y) + abs(r.minX - x) * 0.5
                    if d < nearest?.1 ?? .infinity { nearest = (starts[i] + line.start, d) }
                } else if r.minY < position.y - 2 {
                    // Coming from the page, which doesn't say which column was meant. Take the first.
                    return starts[i] + line.start
                }
            }
        }
        return nearest?.0 ?? items.firstIndex { $0.place.page >= position.page }.map { starts[$0] }
    }

    private func restore(_ position: ReadingPosition?) {
        guard let position, let at = character(at: position) else {
            Task { [weak self] in self?.restoring = false; self?.scrolled() }
            return
        }
        restoring = true
        // The very start of the paper means its title, which was never printed as text here.
        let isStart = at == starts.first
        scroll(to: isStart ? 0 : at, below: 0, animated: false)
        Task { [weak self] in
            self?.view.layoutIfNeeded()
            self?.scroll(to: isStart ? 0 : at, below: 0, animated: false)
            self?.restoring = false
            self?.scrolled()
        }
    }

    private func scroll(to character: Int, below: CGFloat, animated: Bool) {
        guard view.textStorage.length > 0 else { return }
        let glyph = view.layoutManager.glyphIndexForCharacter(at: min(character, view.textStorage.length - 1))
        let line = view.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let limit = max(0, view.contentSize.height - view.bounds.height)
        let y = character == 0 ? 0 : line.minY + view.textContainerInset.top - topInset - below
        view.setContentOffset(CGPoint(x: 0, y: min(limit, max(0, y))), animated: animated)
    }

    private func scrolled() {
        guard !restoring, let document = model.document, let position = currentPosition() else { return }
        let i = item(at: character(atHeight: view.contentOffset.y + topInset + 4)) ?? 0
        let progress = (view.contentOffset.y + view.bounds.height) / max(1, view.contentSize.height)
        model.moved(to: position, progress: min(1, max(0, progress)), pageCount: document.pageCount, section: sections.indices.contains(i) ? sections[i] : nil)
    }

    func go(to position: ReadingPosition) {
        if let at = character(at: position) { jump(to: at, below: 0) }
    }

    func go(to section: PaperSection) {
        if let i = items.indices.first(where: { items[$0].kind == .heading && sections[$0]?.id == section.id }) { jump(to: starts[i], below: 0) }
        else { go(to: ReadingPosition(page: section.page, y: section.y)) }
    }

    func go(to anchor: TextAnchor) {
        let ranges = ranges(of: anchor)
        guard let first = ranges.first else {
            if let r = anchor.rects.first { go(to: ReadingPosition(page: r.page, y: r.rect.maxY, x: r.rect.minX)) }
            return
        }
        jump(to: first.location, below: view.bounds.height * 0.2)
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            show(ranges)
        }
    }

    private func jump(to character: Int, below: CGFloat) {
        scroll(to: character, below: below, animated: false)
        scrolled()
    }

    // MARK: The page and the text

    /// Where a passage of the page sits in the text. The quote is exact when it matches; geometry is close enough when it doesn't.
    private func ranges(of anchor: TextAnchor) -> [NSRange] {
        items.indices.compactMap { i in
            let item = items[i]
            let found = anchor.rects.compactMap { r -> Range<Int>? in
                if item.kind == .picture { return item.place.page == r.page && item.place.rect.contains(CGPoint(x: r.rect.midX, y: r.rect.midY)) ? 0..<1 : nil }
                return item.range(of: r)
            }
            guard let first = found.first else { return nil }
            if item.kind == .picture { return NSRange(location: starts[i], length: 1) }
            let text = item.text as NSString
            let quote = text.range(of: anchor.quote)
            if quote.location != NSNotFound { return NSRange(location: starts[i] + quote.location, length: quote.length) }
            let all = found.dropFirst().reduce(first) { min($0.lowerBound, $1.lowerBound)..<max($0.upperBound, $1.upperBound) }
            // Out to whole words, since letter positions are estimates.
            var low = all.lowerBound, high = all.upperBound
            let isSpace = { (n: Int) in text.character(at: n) == 32 }
            while low > 0, low < text.length, !isSpace(low - 1) { low -= 1 }
            while high < text.length, !isSpace(high) { high += 1 }
            return high > low ? NSRange(location: starts[i] + low, length: high - low) : nil
        }
    }

    private func anchor(for range: NSRange) -> TextAnchor? {
        var rects: [PageRect] = []
        for i in items.indices {
            let length = items[i].kind == .picture ? 1 : items[i].text.utf16.count
            let a = max(range.location, starts[i]) - starts[i], b = min(NSMaxRange(range), starts[i] + length) - starts[i]
            guard a < b else { continue }
            rects += items[i].kind == .picture ? [items[i].place] : items[i].places(a..<b)
        }
        let quote = (view.textStorage.string as NSString).substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
        return rects.isEmpty ? nil : TextAnchor(rects: rects, quote: PassageText.clean(quote))
    }

    private func showAnnotations() {
        guard let theme = settings?.theme else { return }
        let ink = Typesetter.ink(theme), storage = view.textStorage
        storage.beginEditing()
        for m in marks where NSMaxRange(m.range) <= storage.length { storage.removeAttribute(.backgroundColor, range: m.range) }
        marks = (model.paper.annotations ?? []).sorted { $0.createdAt < $1.createdAt }
            .flatMap { a in (a.anchor.map(ranges) ?? []).map { ($0, a) } }
        for m in marks {
            storage.addAttribute(.backgroundColor, value: m.annotation.kind == .highlight ? m.annotation.color.fill(theme) : ink.withAlphaComponent(0.13), range: m.range)
        }
        storage.endEditing()
    }

    private func show(_ ranges: [NSRange]) {
        let path = CGMutablePath(), origin = view.textContainerInset
        for r in ranges {
            let glyphs = view.layoutManager.glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            view.layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: view.textContainer) { rect, _ in
                path.addRoundedRect(in: rect.offsetBy(dx: origin.left, dy: origin.top).insetBy(dx: -3, dy: 0), cornerWidth: 3, cornerHeight: 3)
            }
        }
        flash.path = path
        flash.fillColor = Typesetter.ink(settings?.theme ?? .light).withAlphaComponent(0.22).cgColor
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.1, 0.6, 1]
        fade.duration = 2.2
        flash.add(fade, forKey: "flash")
    }

    // MARK: Taps

    private func rect(of range: NSRange) -> CGRect {
        let glyphs = view.layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return view.layoutManager.boundingRect(forGlyphRange: glyphs, in: view.textContainer)
            .offsetBy(dx: view.textContainerInset.left, dy: view.textContainerInset.top - view.contentOffset.y)
    }

    private func character(under p: CGPoint) -> Int? {
        let q = CGPoint(x: p.x - view.textContainerInset.left, y: p.y - view.textContainerInset.top)
        let glyph = view.layoutManager.glyphIndex(for: q, in: view.textContainer)
        guard view.layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.textContainer).insetBy(dx: -6, dy: -4).contains(q) else { return nil }
        let at = view.layoutManager.characterIndexForGlyph(at: glyph)
        return at < view.textStorage.length ? at : nil
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: view), at = character(under: p)
        if let at, link(at: at) != nil { return } // Has its own action.
        if let at, view.textStorage.attribute(.attachment, at: at, effectiveRange: nil) != nil, let i = item(at: at) {
            if !follow(in: items[i], at: at, p) { model.figure = items[i] }
            return
        }
        // Fingers are wider than "[12]".
        for (dx, dy) in [(-10, 0), (10, 0), (0, -8), (0, 8), (-10, -8), (10, -8), (-10, 8), (10, 8)] as [(CGFloat, CGFloat)] {
            if let near = character(under: CGPoint(x: p.x + dx, y: p.y + dy)), let (url, range) = link(at: near) { follow(url, range); return }
        }
        if let at, let m = marks.last(where: { NSLocationInRange(at, $0.range) }) { model.reveal(m.annotation); return }
        if let at, let i = item(at: at), let key = items[i].reference {
            model.open(OpenCitation(keys: [key], rect: rect(of: NSRange(location: starts[i], length: items[i].text.utf16.count))))
            return
        }
        model.toggleChrome()
    }

    private func link(at character: Int) -> (URL, NSRange)? {
        var range = NSRange()
        return (view.textStorage.attribute(.link, at: character, effectiveRange: &range) as? URL).map { ($0, range) }
    }

    private func follow(_ url: URL, _ range: NSRange) {
        // The text view and `tapped` can both answer a tap at the edge of a link.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFollowed > 0.4 else { return }
        lastFollowed = now
        guard url.scheme == "paperlog" else { UIApplication.shared.open(url); return }
        guard let n = Int(url.lastPathComponent) else { return }
        if url.absoluteString.hasPrefix("paperlog:cite"), let mention = model.analysis?.mentions.first(where: { $0.id == n }) { model.open(mention, at: rect(of: range)) }
        else if items.indices.contains(n) { model.jump(to: position(items[n], line: 0)) }
    }

    /// Follows a citation or link printed inside a picture, such as a table or a passage too mathematical to set as text.
    private func follow(in item: FlowItem, at character: Int, _ point: CGPoint) -> Bool {
        let layout = view.layoutManager, glyph = layout.glyphIndexForCharacter(at: character), size = layout.attachmentSize(forGlyphAt: glyph)
        guard let analysis = model.analysis, size.width > 0, size.height > 0 else { return false }
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil), baseline = layout.location(forGlyphAt: glyph), region = item.place.rect
        let left = line.minX + baseline.x + view.textContainerInset.left, top = line.minY + baseline.y - size.height + view.textContainerInset.top
        let k = size.width / region.width
        let p = CGPoint(x: region.minX + (point.x - left) / k, y: region.maxY - (point.y - top) / k), reach = min(9, 11 / k)
        let mentions = analysis.mentions.filter { $0.page == item.place.page }.flatMap { m in m.rects.map { (m, $0) } }
        if let (mention, r) = mentions.filter({ $0.1.distance(to: p) <= reach }).min(by: { $0.1.distance(to: p) < $1.1.distance(to: p) }) {
            let onScreen = CGRect(x: left + (r.minX - region.minX) * k, y: top + (region.maxY - r.maxY) * k - view.contentOffset.y, width: r.width * k, height: r.height * k)
            model.open(mention, at: onScreen)
            return true
        }
        guard let link = analysis.links.first(where: { $0.page == item.place.page && $0.rect.distance(to: p) <= 3 }) else { return false }
        model.follow(link)
        return true
    }

    private func perform(_ action: SelectionAction, _ range: NSRange) {
        guard let anchor = anchor(for: range) else { return }
        view.selectedTextRange = nil
        switch action {
        case .ask: model.ask(about: anchor, image: model.image(of: anchor))
        case .highlight: model.addHighlight(anchor)
        case .note: model.startNote(anchor)
        }
    }
}

extension TextController: UITextViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) { scrolled() }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard range.length > 0 else { return nil }
        let actions = SelectionAction.allCases.map { action in
            UIAction(title: action.title, image: UIImage(systemName: action.symbol)) { [weak self] _ in self?.perform(action, range) }
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: actions)] + suggestedActions)
    }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        switch textItem.content {
        case .link(let url):
            let range = textItem.range
            return UIAction { [weak self] _ in self?.follow(url, range) }
        case .textAttachment: return nil // `tapped` opens figures.
        default: return defaultAction
        }
    }

    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? { nil }
}

extension TextController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchDown = touch.timestamp
        return true
    }
    /// A long press selects, and a tap that ends a selection only does that.
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { ProcessInfo.processInfo.systemUptime - touchDown < 0.35 && view.selectedRange.length == 0 }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

// MARK: - Type

/// Turns the paper's structure into styled text.
@MainActor struct Typesetter {
    let theme: ReadingTheme
    /// Body size in points, following the system's text size.
    private let size: CGFloat
    private var quiet: UIColor { theme.text.withAlphaComponent(0.62) }
    var ink: UIColor { Self.ink(theme) }
    static func ink(_ theme: ReadingTheme) -> UIColor { UIColor(hex: theme == .dark ? 0x93B4DE : 0x2A4B7C) }

    init(theme: ReadingTheme, scale: Double) {
        self.theme = theme
        size = (UIFont.preferredFont(forTextStyle: .body).pointSize + 1) * scale
    }

    private func serif(_ size: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        return UIFont(descriptor: base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor, size: size)
    }

    private func style(before: CGFloat = 0, after: CGFloat, leading: CGFloat = 0.32, hanging: CGFloat = 0, size: CGFloat? = nil) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.paragraphSpacingBefore = before
        p.paragraphSpacing = after
        p.lineSpacing = (size ?? self.size) * leading
        p.headIndent = hanging
        p.lineBreakStrategy = .pushOut
        return p
    }

    func title(_ paper: Paper) -> NSAttributedString {
        let out = NSMutableAttributedString(string: paper.title + "\n", attributes: [.font: serif(size * 1.55, .semibold), .foregroundColor: theme.text, .paragraphStyle: style(after: size * 0.6, leading: 0.12)])
        let about = [AuthorFormatter.long(paper.authors), [paper.venue, paper.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")].filter { !$0.isEmpty }
        for (i, line) in about.enumerated() {
            out.append(NSAttributedString(string: line + "\n", attributes: [.font: UIFont.systemFont(ofSize: size * 0.82), .foregroundColor: quiet, .paragraphStyle: style(after: i == about.count - 1 ? size * 1.2 : size * 0.2, leading: 0.2)]))
        }
        return out
    }

    func text(_ item: FlowItem) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: theme.text]
        var font = serif(size)
        switch item.kind {
        case .heading:
            font = serif(size * [1.3, 1.12, 1.0][min(2, max(0, item.level))], .semibold)
            attributes[.paragraphStyle] = style(before: size * (item.level == 0 ? 1.3 : 0.8), after: size * 0.45, leading: 0.12)
            attributes[.accessibilityTextHeadingLevel] = min(6, item.level + 1)
        case .caption:
            font = .systemFont(ofSize: size * 0.8)
            attributes[.foregroundColor] = quiet
            attributes[.paragraphStyle] = style(before: size * 0.2, after: size * 1.2, leading: 0.2)
        case .note, .reference:
            font = item.kind == .note ? .systemFont(ofSize: size * 0.78) : serif(size * 0.88)
            attributes[.foregroundColor] = quiet
            attributes[.paragraphStyle] = style(after: size * 0.7, leading: 0.2, hanging: item.kind == .reference ? size * 1.4 : 0)
        case .paragraph, .picture:
            let isListed = item.text.range(of: #"^([•◦▪–∙·]|\(?[a-z0-9]{1,2}[.)])\s"#, options: .regularExpression) != nil
            attributes[.paragraphStyle] = style(after: size * 0.8, hanging: isListed ? size * 1.1 : 0)
        }
        attributes[.font] = font
        let out = NSMutableAttributedString(string: item.text + "\n", attributes: attributes)
        for s in item.scripts where s.start + s.length <= item.text.utf16.count {
            out.addAttributes([.font: font.withSize(font.pointSize * 0.7), .baselineOffset: font.pointSize * (s.raised ? 0.34 : -0.14)], range: NSRange(location: s.start, length: s.length))
        }
        return out
    }

    func picture(_ item: FlowItem, document: PDFDocument?) -> NSAttributedString {
        let attachment = PageCutting(item, page: document?.page(at: item.place.page) as? ThemedPage, theme: theme, typeSize: size)
        attachment.accessibilityLabel = item.place.rect.height < 40 ? "Equation" : "Figure"
        let out = NSMutableAttributedString(attachment: attachment)
        out.append(NSAttributedString(string: "\n"))
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.paragraphSpacingBefore = size * 0.4
        p.paragraphSpacing = size * 0.8
        out.addAttributes([.paragraphStyle: p, .font: serif(size)], range: NSRange(location: 0, length: out.length))
        return out
    }
}

/// A figure, table or equation, cut from the page when it is first drawn.
nonisolated final class PageCutting: NSTextAttachment {
    /// NSCache is safe to share between threads.
    private nonisolated(unsafe) static let images: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 90_000_000
        return c
    }()
    private let region: PageRect
    private weak var page: ThemedPage?
    private let theme: ReadingTheme
    /// Screen points per page point that would match its type to the text around it.
    private let natural: CGFloat

    init(_ item: FlowItem, page: ThemedPage?, theme: ReadingTheme, typeSize: CGFloat) {
        region = item.place; self.page = page; self.theme = theme
        natural = typeSize / max(6, item.printedSize)
        super.init(data: nil, ofType: nil)
    }
    required init?(coder: NSCoder) { fatalError("Not archived") }

    override func attachmentBounds(for container: NSTextContainer?, proposedLineFragment line: CGRect, glyphPosition: CGPoint, characterIndex: Int) -> CGRect {
        let k = min(natural, line.width / max(1, region.rect.width))
        return CGRect(x: 0, y: 0, width: region.rect.width * k, height: region.rect.height * k)
    }

    override func image(forBounds bounds: CGRect, textContainer: NSTextContainer?, characterIndex: Int) -> UIImage? {
        guard let page, bounds.width > 1 else { return nil }
        let scale = bounds.width / region.rect.width * UITraitCollection.current.displayScale
        let key = "\(ObjectIdentifier(page).hashValue) \(region.rect) \(theme.rawValue) \(scale)" as NSString
        if let ready = Self.images.object(forKey: key) { return ready }
        guard let image = page.image(of: region.rect, scale: scale, limit: 3000, theme: theme) else { return nil }
        Self.images.setObject(image, forKey: key, cost: Int(image.size.width * image.size.height * 4))
        return image
    }
}

// MARK: - One figure

/// A figure by itself, to zoom into, ask about, or find on its page.
struct FigureView: View {
    let model: ReaderModel
    let figure: FlowItem
    let theme: ReadingTheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZoomingImage(image: image(theme: theme, limit: 3600))
                .ignoresSafeArea()
                .background(Color(uiColor: theme.background).ignoresSafeArea())
                .accessibilityIdentifier("figure")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done", systemImage: "xmark") { dismiss() } }
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button("Show on Page") { dismiss(); model.showPage(at: figure.place) }
                        Spacer()
                        Button("Ask About This") {
                            dismiss()
                            let anchor = TextAnchor(rects: [figure.place], quote: model.text(in: figure.place))
                            let picture = image(theme: nil, limit: 1600)
                            Task {
                                // A phone shows one sheet at a time.
                                try? await Task.sleep(for: .milliseconds(450))
                                model.ask(about: anchor, image: picture, isRegion: true)
                            }
                        }
                    }
                }
        }
        .tint(.ink)
    }

    private func image(theme: ReadingTheme?, limit: CGFloat) -> UIImage? {
        (model.document?.page(at: figure.place.page) as? ThemedPage)?.image(of: figure.place.rect, scale: theme == nil ? 2.5 : 8, limit: limit, theme: theme)
    }
}

private struct ZoomingImage: UIViewRepresentable {
    let image: UIImage?
    func makeUIView(context: Context) -> ZoomView { ZoomView(image) }
    func updateUIView(_ view: ZoomView, context: Context) {}

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        private let picture = UIImageView()
        private var fitted = CGSize.zero

        init(_ image: UIImage?) {
            super.init(frame: .zero)
            picture.image = image
            picture.isAccessibilityElement = true
            picture.accessibilityLabel = "Figure"
            addSubview(picture)
            delegate = self
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
            double.numberOfTapsRequired = 2
            addGestureRecognizer(double)
        }
        required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

        override func layoutSubviews() {
            super.layoutSubviews()
            if fitted != bounds.size, let size = picture.image?.size, size.width > 0, bounds.width > 0 {
                fitted = bounds.size
                minimumZoomScale = 0.01
                zoomScale = 1
                picture.frame = CGRect(origin: .zero, size: size)
                contentSize = size
                let fit = min((bounds.width - 24) / size.width, (bounds.height - safeAreaInsets.top - safeAreaInsets.bottom - 24) / size.height)
                minimumZoomScale = fit
                maximumZoomScale = max(fit * 6, 1)
                zoomScale = fit
            }
            centre()
        }

        /// Keeps the figure in the middle while it is smaller than the screen.
        private func centre() {
            let x = max(0, (bounds.width - contentSize.width) / 2), y = max(0, (bounds.height - contentSize.height) / 2)
            let insets = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
            if contentInset != insets { contentInset = insets }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

        @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
            guard zoomScale < minimumZoomScale * 1.1 else { setZoomScale(minimumZoomScale, animated: true); return }
            let p = g.location(in: picture), k = minimumZoomScale * 2.5
            zoom(to: CGRect(x: p.x - bounds.width / k / 2, y: p.y - bounds.height / k / 2, width: bounds.width / k, height: bounds.height / k), animated: true)
        }
    }
}
