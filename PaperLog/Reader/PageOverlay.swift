import PaperCore
import PDFKit
import PencilKit
import UIKit

/// Sits on top of one page: highlights, margin marks, citation underlines, the arrival flash and Pencil ink.
final class PageOverlay: UIView {
    let pageIndex: Int
    /// Visible part of the page, in page space.
    private let crop: CGRect
    private let media: CGRect
    private let marks = CALayer()
    private let flashLayer = CAShapeLayer()
    private(set) var canvas: PKCanvasView?

    init(page: PDFPage, index: Int) {
        pageIndex = index
        crop = page.bounds(for: .cropBox)
        media = page.bounds(for: .mediaBox)
        super.init(frame: CGRect(origin: .zero, size: crop.size))
        backgroundColor = .clear
        layer.addSublayer(marks)
        layer.addSublayer(flashLayer)
        flashLayer.opacity = 0
    }

    required init?(coder: NSCoder) { fatalError("Not used from a storyboard") }

    /// Lets every touch through to PDFKit unless the reader is drawing.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let canvas, canvas.isUserInteractionEnabled else { return nil }
        return super.hitTest(point, with: event)
    }

    private var unit: CGFloat { crop.width > 0 ? bounds.width / crop.width : 1 }

    func viewRect(_ r: CGRect) -> CGRect {
        CGRect(x: (r.minX - crop.minX) * unit, y: (crop.maxY - r.maxY) * unit, width: r.width * unit, height: r.height * unit)
    }

    private var content: (annotations: [Annotation], mentions: [CitationMention], theme: ReadingTheme)?

    func show(annotations: [Annotation], mentions: [CitationMention], theme: ReadingTheme) {
        content = (annotations, mentions, theme)
        redraw()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        redraw()
        layoutCanvas()
    }

    private func redraw() {
        guard let content else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        marks.sublayers?.forEach { $0.removeFromSuperlayer() }

        let ink = UIColor(hex: content.theme == .dark ? 0x93B4DE : 0x2A4B7C)
        let underline = CGMutablePath()
        for r in content.mentions.flatMap(\.rects) {
            let v = viewRect(r)
            underline.addRect(CGRect(x: v.minX, y: v.maxY - 0.2 * unit, width: v.width, height: 0.7 * unit))
        }
        marks.addSublayer(shape(underline, ink.withAlphaComponent(0.45)))

        for a in content.annotations {
            guard let anchor = a.anchor else { continue }
            let rects = anchor.rects.filter { $0.page == pageIndex }.map { viewRect($0.rect) }
            guard let first = rects.first else { continue }
            switch a.kind {
            case .highlight:
                let path = CGMutablePath()
                for r in rects { path.addRoundedRect(in: r.insetBy(dx: -1, dy: -0.5), cornerWidth: min(2, r.height / 3), cornerHeight: min(2, r.height / 3)) }
                marks.addSublayer(shape(path, a.color.fill(content.theme)))
            case .note, .answer, .question:
                let path = CGMutablePath()
                for r in rects { path.addRect(CGRect(x: r.minX, y: r.maxY, width: r.width, height: 0.9 * unit)) }
                marks.addSublayer(shape(path, ink.withAlphaComponent(0.7)))
            }
            if a.kind != .highlight || !a.body.isEmpty { marks.addSublayer(marginMark(beside: first, ink: ink)) }
        }
    }

    /// A short vertical stroke in the margin, the way a pencil would mark a passage.
    private func marginMark(beside r: CGRect, ink: UIColor) -> CAShapeLayer {
        let x = max(2 * unit, r.minX - 9 * unit)
        return shape(CGPath(roundedRect: CGRect(x: x, y: r.minY, width: 2 * unit, height: r.height), cornerWidth: unit, cornerHeight: unit, transform: nil), ink)
    }

    private func shape(_ path: CGPath, _ color: UIColor) -> CAShapeLayer {
        let s = CAShapeLayer()
        s.path = path
        s.fillColor = color.cgColor
        return s
    }

    /// Shows the reader where they have landed, then gets out of the way.
    func flash(_ rects: [CGRect], theme: ReadingTheme) {
        let path = CGMutablePath()
        for r in rects.map(viewRect) { path.addRoundedRect(in: r.insetBy(dx: -2, dy: -1), cornerWidth: min(3, r.height / 3), cornerHeight: min(3, r.height / 3)) }
        flashLayer.path = path
        flashLayer.fillColor = UIColor(hex: theme == .dark ? 0x93B4DE : 0x2A4B7C, alpha: 0.22).cgColor
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.1, 0.6, 1]
        fade.duration = 2.2
        flashLayer.add(fade, forKey: "flash")
    }

    // MARK: Ink

    /// Drawings are stored against the full page at one point per unit.
    private var storedToView: CGAffineTransform {
        CGAffineTransform(translationX: -(crop.minX - media.minX), y: -(media.maxY - crop.maxY)).concatenating(CGAffineTransform(scaleX: unit, y: unit))
    }

    private var pendingDrawing: PKDrawing?

    func setInk(_ data: Data?, isDrawing: Bool, delegate: PKCanvasViewDelegate) {
        guard data != nil || isDrawing else {
            canvas?.removeFromSuperview(); canvas = nil
            return
        }
        if canvas == nil {
            let c = PKCanvasView(frame: bounds)
            c.backgroundColor = .clear
            c.isOpaque = false
            c.overrideUserInterfaceStyle = .light
            c.isScrollEnabled = false
            c.drawingPolicy = UIDevice.current.userInterfaceIdiom == .pad ? .pencilOnly : .anyInput
            #if targetEnvironment(simulator)
            c.drawingPolicy = .anyInput
            #endif
            addSubview(c)
            canvas = c
            pendingDrawing = data.flatMap { try? PKDrawing(data: $0) }
            layoutCanvas()
            c.delegate = delegate
        }
        canvas?.isUserInteractionEnabled = isDrawing
    }

    private func layoutCanvas() {
        guard let canvas, bounds.width > 1 else { return }
        let stored = pendingDrawing ?? (canvas.frame.size == bounds.size ? nil : inkForStorage)
        canvas.frame = bounds
        if let stored { canvas.drawing = stored.transformed(using: storedToView); pendingDrawing = nil }
    }

    var inkForStorage: PKDrawing? { canvas?.drawing.transformed(using: storedToView.inverted()) }
}

/// Lets VoiceOver and Voice Control reach citations, which are otherwise just ink on the page.
/// PDFView hides anything inside itself from assistive technology, so this lies over it.
final class CitationAccessibilityView: UIView {
    var visible: () -> [(mention: CitationMention, frame: CGRect)] = { [] }
    var open: (CitationMention, CGRect) -> Void = { _, _ in }
    private var cache: [Int: Element] = [:]

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    override var accessibilityElements: [Any]? {
        get {
            visible().map { mention, frame in
                let element = cache[mention.id] ?? Element(accessibilityContainer: self)
                cache[mention.id] = element
                element.accessibilityLabel = "Citation " + mention.keys.joined(separator: ", ")
                element.accessibilityTraits = .link
                element.accessibilityFrameInContainerSpace = frame
                element.activate = { [weak self] in self?.open(mention, frame) }
                return element
            }
        }
        set {}
    }

    private final class Element: UIAccessibilityElement {
        var activate: (() -> Void)?
        override func accessibilityActivate() -> Bool { activate?(); return activate != nil }
    }
}
