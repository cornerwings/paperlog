import PaperCore
import PDFKit
import PencilKit
import SwiftUI

/// PDFView with Paper Log's selection menu.
final class PaperPDFView: PDFView {
    var onAction: ((SelectionAction) -> Void)?
    var onLayout: (() -> Void)?
    private var laidOutWidth: CGFloat = 0

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context, currentSelection?.string?.isEmpty == false else { return }
        let actions = SelectionAction.allCases.map { action in
            UIAction(title: action.title, image: UIImage(systemName: action.symbol)) { [weak self] _ in self?.onAction?(action) }
        }
        // Reading actions come first. PDFKit's own highlight tools write into the PDF, so they go.
        for id in [UIMenu.Identifier.standardEdit, .lookup, .share] where builder.menu(for: id) != nil {
            builder.insertSibling(UIMenu(options: .displayInline, children: actions), beforeMenu: id)
            return
        }
        builder.insertChild(UIMenu(options: .displayInline, children: actions), atStartOfMenu: .root)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - laidOutWidth) > 0.5 { laidOutWidth = bounds.width; onLayout?() }
    }
}

enum SelectionAction: CaseIterable {
    case ask, highlight, note
    var title: String {
        switch self {
        case .ask: "Ask"
        case .highlight: "Highlight"
        case .note: "Note"
        }
    }
    var symbol: String {
        switch self {
        case .ask: "text.bubble"
        case .highlight: "highlighter"
        case .note: "square.and.pencil"
        }
    }
}

struct PDFCanvas: UIViewRepresentable {
    let model: ReaderModel
    let theme: ReadingTheme
    // Read here so SwiftUI updates the canvas when they change.
    let annotationStamp: Int
    let isDrawing: Bool
    let marksCitations: Bool
    let trimsMargins: Bool

    func makeCoordinator() -> CanvasController { CanvasController(model: model) }
    func makeUIView(context: Context) -> UIView { context.coordinator.host }
    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.update(theme: theme, isDrawing: isDrawing, marksCitations: marksCitations, trimsMargins: trimsMargins)
    }
    static func dismantleUIView(_ view: UIView, coordinator: CanvasController) { coordinator.tearDown() }
}

/// Drives the PDF view: layout, position, taps, overlays and ink.
final class CanvasController: NSObject {
    let host = UIView()
    let view = PaperPDFView()
    private let citations = CitationAccessibilityView()
    private unowned let model: ReaderModel
    private var overlays: [Int: PageOverlay] = [:]
    private var theme = ReadingTheme.light
    private var isDrawing = false, marksCitations = true, trimsMargins = true, configured = false
    private var isFitted = true, restoring = false
    private var touchDown: TimeInterval = 0
    private var observation: NSKeyValueObservation?
    private let toolPicker = PKToolPicker()
    private var inkSaves: [Int: Task<Void, Never>] = [:]

    init(model: ReaderModel) {
        self.model = model
        super.init()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageBreakMargins = UIEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)
        view.pageShadowsEnabled = false
        view.autoScales = false
        view.pageOverlayViewProvider = self
        view.accessibilityIdentifier = "paper"
        view.onAction = { [weak self] in self?.perform($0) }
        view.onLayout = { [weak self] in self?.refit() }
        model.canvas = self
        for v in [view, citations] {
            v.frame = host.bounds
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(v)
        }
        citations.visible = { [weak self] in self?.visibleCitations() ?? [] }
        citations.open = { [weak model] mention, rect in model?.open(mention, at: rect) }

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        double.delegate = self
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
        single.delegate = self
        single.require(toFail: double)
        view.addGestureRecognizer(double)
        view.addGestureRecognizer(single)
    }

    private var scroll: UIScrollView? { view.subviews.lazy.compactMap { $0 as? UIScrollView }.first }

    // MARK: Configuration

    func update(theme: ReadingTheme, isDrawing: Bool, marksCitations: Bool, trimsMargins: Bool) {
        let reload = !configured || theme != self.theme || trimsMargins != self.trimsMargins
        let drawingChanged = isDrawing != self.isDrawing
        (self.theme, self.isDrawing, self.marksCitations, self.trimsMargins) = (theme, isDrawing, marksCitations, trimsMargins)
        if reload { load(animated: configured) }
        if drawingChanged { setDrawing(isDrawing) }
        refreshOverlays()
    }

    /// PDFKit caches rendered tiles, so a new theme or crop needs the document set again. The old
    /// rendering is faded out over the new one to hide the swap.
    private func load(animated: Bool) {
        guard let document = model.document else { return }
        let position = configured ? currentPosition() : model.savedPosition
        let snapshot = animated ? view.snapshotView(afterScreenUpdates: false) : nil
        configured = true
        ThemedPage.theme = theme
        view.backgroundColor = theme.background
        view.document = nil
        overlays = [:]
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            let full = page.pageRef?.getBoxRect(.cropBox) ?? page.bounds(for: .mediaBox)
            let trimmed = trimsMargins ? model.analysis?.contentBox?.intersection(full) : nil
            page.setBounds(trimmed.flatMap { $0.width > 100 ? $0 : nil } ?? full, for: .cropBox)
        }
        view.document = document
        scroll?.contentInsetAdjustmentBehavior = .never
        scroll?.showsHorizontalScrollIndicator = false
        // The system's edge effect tints the toolbar from what last scrolled under it, so it lags a theme change.
        // ReaderScreen draws a strip of page colour there instead.
        scroll?.topEdgeEffect.isHidden = true
        scroll?.pinchGestureRecognizer?.addTarget(self, action: #selector(pinched))
        fit()
        restore(position)
        if let snapshot, let host = view.superview {
            snapshot.frame = view.frame
            host.insertSubview(snapshot, aboveSubview: view)
            UIView.animate(withDuration: 0.35, animations: { snapshot.alpha = 0 }) { _ in snapshot.removeFromSuperview() }
        }
        observation = scroll?.observe(\.contentOffset) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scrolled() }
        }
    }

    // MARK: Fit

    /// Text at a comfortable measure: the full width on a phone, capped on a wide iPad.
    private var fittedScale: CGFloat {
        guard let page = view.document?.page(at: 0), view.bounds.width > 0 else { return 1 }
        let width = page.bounds(for: .cropBox).width
        let compact = view.bounds.width < 600
        return min(view.bounds.width - (compact ? 0 : 56), 1000) / max(1, width)
    }

    private func fit() {
        let s = fittedScale
        view.minScaleFactor = s * 0.75
        view.maxScaleFactor = max(6, s * 5)
        view.scaleFactor = s
        view.layoutDocumentView()
        isFitted = true
        applyInsets()
    }

    /// Room to scroll the first and last lines clear of the bars.
    private func applyInsets() {
        let safe = view.window?.safeAreaInsets ?? .zero
        let insets = UIEdgeInsets(top: safe.top + 52, left: 0, bottom: safe.bottom + 72, right: 0)
        if let scroll, scroll.contentInset != insets { scroll.contentInset = insets }
    }

    /// The margin opening or the device rotating changes the width. Keep the same line at the top.
    private func refit() {
        guard configured, view.document != nil, view.bounds.width > 0 else { return }
        let position = model.lastPosition ?? model.savedPosition
        if isFitted { fit() } else { view.minScaleFactor = fittedScale * 0.75; applyInsets() }
        restore(position)
    }

    // MARK: Position

    /// The point just under the top bar, in page space.
    private func currentPosition() -> ReadingPosition? {
        let probe = CGPoint(x: view.bounds.midX, y: (scroll?.contentInset.top ?? 0) + 1)
        guard let page = view.page(for: probe, nearest: true), let document = view.document else { return nil }
        return ReadingPosition(page: document.index(for: page), y: view.convert(probe, to: page).y)
    }

    private func restore(_ position: ReadingPosition?) {
        guard let position, view.document != nil else { return }
        restoring = true
        scrollTo(page: position.page, y: position.y, below: 0, animated: false)
        // PDFKit finishes laying out pages on the next pass, which can shift the offset.
        Task { [weak self] in
            self?.view.layoutIfNeeded()
            self?.scrollTo(page: position.page, y: position.y, below: 0, animated: false)
            self?.restoring = false
            self?.scrolled()
        }
    }

    private func scrollTo(page index: Int, y: CGFloat, below: CGFloat, animated: Bool) {
        guard let page = view.document?.page(at: index), let scroll, let content = view.documentView else { return }
        let inView = view.convert(CGPoint(x: page.bounds(for: .cropBox).minX, y: y), from: page)
        let point = view.convert(inView, to: scroll)
        let limit = max(-scroll.contentInset.top, content.frame.height + scroll.contentInset.bottom - scroll.bounds.height)
        let target = min(limit, max(-scroll.contentInset.top, point.y - scroll.contentInset.top - below))
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: animated)
    }

    private func scrolled() {
        guard !restoring, let position = currentPosition(), let document = view.document, let scroll else { return }
        let travelled = scroll.contentOffset.y + scroll.bounds.height - scroll.contentInset.bottom
        let total = max(1, scroll.contentSize.height)
        model.moved(to: position, progress: min(1, max(0, travelled / total)), pageCount: document.pageCount)
    }

    func go(to anchor: TextAnchor, flashing: Bool = true) {
        guard let first = anchor.rects.first else { return }
        // Near landings glide; far ones cut, because racing past ten pages is disorienting.
        let near = abs((currentPosition()?.page ?? 0) - first.page) <= 1 && !UIAccessibility.isReduceMotionEnabled
        scrollTo(page: first.page, y: first.rect.maxY, below: view.bounds.height * 0.22, animated: near)
        guard flashing else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(near ? 380 : 120))
            for (page, group) in Dictionary(grouping: anchor.rects, by: \.page) { overlays[page]?.flash(group.map(\.rect), theme: theme) }
        }
    }

    func go(page: Int, y: CGFloat, animated: Bool = false) { scrollTo(page: page, y: y, below: 12, animated: animated) }

    // MARK: Taps

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        guard g.state == .ended || g.state == .cancelled else { return }
        isFitted = abs(view.scaleFactor / fittedScale - 1) < 0.03
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let point = g.location(in: view)
        if view.currentSelection != nil { view.clearSelection(); model.selection = nil; return }
        guard let page = view.page(for: point, nearest: false), let index = view.document?.index(for: page) else { model.toggleChrome(); return }
        let p = view.convert(point, to: page)
        // Fingers are wider than "[12]". Take the nearest citation within a comfortable reach.
        let reach = 11 / view.scaleFactor
        let hit = model.analysis?.mentions.filter { $0.page == index }
            .compactMap { m -> (CitationMention, CGFloat)? in
                m.rects.map { Self.distance(p, $0) }.min().flatMap { $0 <= reach ? (m, $0) : nil }
            }.min { $0.1 < $1.1 }?.0
        if let hit {
            model.open(hit, at: view.convert(hit.rects[0], from: page))
        } else if let a = model.annotation(at: p, page: index, reach: reach) {
            model.reveal(a)
        } else if let link = model.analysis?.links.first(where: { $0.page == index && $0.rect.insetBy(dx: -3, dy: -3).contains(p) }) {
            model.follow(link)
        } else {
            model.toggleChrome()
        }
    }

    private func visibleCitations() -> [(mention: CitationMention, frame: CGRect)] {
        guard let document = view.document, let mentions = model.analysis?.mentions else { return [] }
        return view.visiblePages.flatMap { page in
            let index = document.index(for: page)
            return mentions.filter { $0.page == index }.compactMap { m in
                let frame = view.convert(m.rects[0], from: page)
                return view.bounds.contains(frame) ? (m, frame) : nil
            }
        }
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
    }

    /// Double-tap reads the column under the finger; again to see the whole page.
    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        let point = g.location(in: view)
        guard let page = view.page(for: point, nearest: true), let index = view.document?.index(for: page), let scroll else { return }
        let p = view.convert(point, to: page)
        let column = model.analysis?.column(at: p, page: index)
        let zoomIn = isFitted
        let s = zoomIn ? min(view.maxScaleFactor, max(fittedScale * 1.25, min(view.bounds.width, 900) / ((column?.width ?? page.bounds(for: .cropBox).width / 2) + 20))) : fittedScale
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.3) { [self] in
            view.scaleFactor = s
            view.layoutIfNeeded()
            let target = view.convert(view.convert(CGPoint(x: zoomIn ? column?.midX ?? p.x : p.x, y: p.y), from: page), to: scroll)
            let x = min(max(0, scroll.contentSize.width - scroll.bounds.width), max(0, target.x - scroll.bounds.width / 2))
            scroll.contentOffset = CGPoint(x: x, y: max(-scroll.contentInset.top, target.y - point.y))
        }
        isFitted = !zoomIn
    }

    // MARK: Selection

    private func anchor(from selection: PDFSelection) -> TextAnchor? {
        guard let document = view.document, let text = selection.string, !text.isEmpty else { return nil }
        let rects = selection.selectionsByLine().compactMap { line -> PageRect? in
            guard let page = line.pages.first else { return nil }
            let r = line.bounds(for: page)
            return r.width > 0.5 ? PageRect(page: document.index(for: page), rect: r) : nil
        }
        return rects.isEmpty ? nil : TextAnchor(rects: rects, quote: PassageText.clean(text))
    }

    private func perform(_ action: SelectionAction) {
        guard let anchor = view.currentSelection.flatMap(anchor) else { return }
        view.clearSelection()
        switch action {
        case .ask: model.ask(about: anchor, image: image(of: anchor))
        case .highlight: model.addHighlight(anchor)
        case .note: model.startNote(anchor)
        }
    }

    private func image(of anchor: TextAnchor) -> UIImage? {
        let onPage = anchor.rects.filter { $0.page == anchor.page }.map(\.rect)
        guard let first = onPage.first, let page = view.document?.page(at: anchor.page) as? ThemedPage else { return nil }
        return page.image(of: onPage.reduce(first) { $0.union($1) }.insetBy(dx: -10, dy: -8).intersection(page.bounds(for: .mediaBox)))
    }

    /// Turns a rectangle drawn on screen into a figure to ask about.
    func capture(_ rect: CGRect) {
        guard let page = view.page(for: CGPoint(x: rect.midX, y: rect.midY), nearest: true) as? ThemedPage, let index = view.document?.index(for: page) else { return }
        let region = view.convert(rect, to: page).intersection(page.bounds(for: .cropBox))
        guard region.width > 12, region.height > 12, let image = page.image(of: region) else { return }
        let text = page.selection(for: region)?.string.map(PassageText.clean) ?? ""
        model.ask(about: TextAnchor(rects: [PageRect(page: index, rect: region)], quote: String(text.prefix(1200))), image: image, isRegion: true)
    }

    // MARK: Overlays and ink

    func refreshOverlays() { overlays.values.forEach(refresh) }

    private func refresh(_ overlay: PageOverlay) {
        overlay.show(annotations: model.annotations(on: overlay.pageIndex),
                     mentions: marksCitations ? model.analysis?.mentions.filter { $0.page == overlay.pageIndex } ?? [] : [],
                     theme: theme)
        overlay.setInk(model.ink(on: overlay.pageIndex), isDrawing: isDrawing, delegate: self)
    }

    private func setDrawing(_ on: Bool) {
        view.isInMarkupMode = on
        refreshOverlays()
        guard let index = currentPosition()?.page, let canvas = overlays[index]?.canvas else {
            toolPicker.setVisible(false, forFirstResponder: view)
            return
        }
        toolPicker.setVisible(on, forFirstResponder: canvas)
        if on {
            overlays.values.compactMap(\.canvas).forEach(toolPicker.addObserver)
            canvas.becomeFirstResponder()
        } else {
            canvas.resignFirstResponder()
        }
    }

    func tearDown() {
        observation = nil
        flushInk()
        model.savePosition()
    }

    private func flushInk() {
        for (page, task) in inkSaves {
            task.cancel()
            if let d = overlays[page]?.inkForStorage { model.saveInk(d, page: page) }
        }
        inkSaves = [:]
    }
}

extension CanvasController: PDFPageOverlayViewProvider {
    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        guard let index = view.document?.index(for: page) else { return nil }
        if let existing = overlays[index] { return existing }
        let overlay = PageOverlay(page: page, index: index)
        overlays[index] = overlay
        refresh(overlay)
        if isDrawing, let canvas = overlay.canvas { toolPicker.addObserver(canvas) }
        return overlay
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        guard let overlay = overlayView as? PageOverlay, overlays[overlay.pageIndex] === overlay else { return }
        if inkSaves[overlay.pageIndex] != nil, let d = overlay.inkForStorage {
            inkSaves.removeValue(forKey: overlay.pageIndex)?.cancel()
            model.saveInk(d, page: overlay.pageIndex)
        }
        overlays[overlay.pageIndex] = nil
    }
}

extension CanvasController: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvas: PKCanvasView) {
        guard isDrawing, let overlay = canvas.superview as? PageOverlay else { return }
        let page = overlay.pageIndex
        inkSaves[page]?.cancel()
        inkSaves[page] = Task { [weak self, weak overlay] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let drawing = overlay?.inkForStorage else { return }
            self?.model.saveInk(drawing, page: page)
            self?.inkSaves[page] = nil
        }
    }
}

extension CanvasController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchDown = touch.timestamp
        return true
    }
    /// A tap recogniser also accepts a long press, which here has just selected text.
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { !isDrawing && ProcessInfo.processInfo.systemUptime - touchDown < 0.35 }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    /// Our double-tap replaces PDFKit's, which zooms to an arbitrary scale.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        (g as? UITapGestureRecognizer)?.numberOfTapsRequired == 2 && (other as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
    }
}
