import PDFKit
import Synchronization
import UIKit

/// Draws a page in the reading theme. It recolours the drawing itself rather than filtering a bitmap,
/// so type stays vector-sharp at any zoom.
nonisolated final class ThemedPage: PDFPage {
    /// Pages are drawn on PDFKit's own threads.
    private static let current = Mutex(ReadingTheme.light)
    static var theme: ReadingTheme {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }

    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        let theme = Self.theme
        // Whatever tile is being drawn. PDFKit moves a cropped page's origin, so its bounds would miss a strip.
        let rect = context.boundingBoxOfClipPath
        context.saveGState()
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        context.restoreGState()

        context.saveGState()
        super.draw(with: box, to: context)
        context.restoreGState()

        context.saveGState()
        if theme == .dark {
            // Invert, then compress black…white into background…text so nothing glares.
            context.setBlendMode(.difference)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
            // Inverting also flips hues. Lay the page's own colours back over the inverted lightness.
            context.saveGState()
            context.setBlendMode(.color)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setBlendMode(.normal)
            context.fill(rect)
            super.draw(with: box, to: context)
            context.endTransparencyLayer()
            context.restoreGState()
            let (b, t) = (theme.background.rgb, theme.text.rgb)
            context.setBlendMode(.multiply)
            context.setFillColor(red: t.0 - b.0, green: t.1 - b.1, blue: t.2 - b.2, alpha: 1)
            context.fill(rect)
            context.setBlendMode(.plusLighter)
            context.setFillColor(red: b.0, green: b.1, blue: b.2, alpha: 1)
            context.fill(rect)
        } else {
            context.setBlendMode(.multiply)
            context.setFillColor(theme.background.cgColor)
            context.fill(rect)
        }
        context.restoreGState()
    }

    /// The untouched page, for sending a figure or equation to a vision model.
    func image(of rect: CGRect, scale: CGFloat = 2.5) -> UIImage? {
        guard let page = pageRef, rect.width > 4, rect.height > 4 else { return nil }
        let scale = min(scale, 1600 / max(rect.width, rect.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: rect.width * scale, height: rect.height * scale)
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(origin: .zero, size: size))
            let c = renderer.cgContext
            c.translateBy(x: 0, y: size.height)
            c.scaleBy(x: scale, y: -scale)
            c.translateBy(x: -rect.minX, y: -rect.minY)
            c.drawPDFPage(page)
        }
    }
}

nonisolated private extension UIColor {
    var rgb: (CGFloat, CGFloat, CGFloat) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        return (r, g, b)
    }
}
