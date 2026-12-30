import SwiftUI
import UIKit

nonisolated extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) }
    }
}

extension Color {
    /// Blue-black ink. The only accent in the app.
    static let ink = Color(uiColor: .adaptive(0x2A4B7C, 0x93B4DE))
    static let page = Color(uiColor: .adaptive(0xFDFCFA, 0x151517))
    static let rule = Color(uiColor: .adaptive(0xE4E1DB, 0x2E2E31))
}

extension Font {
    /// New York, for anything that belongs to a paper: titles, abstracts, quotations, answers.
    static func reading(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font { .system(style, design: .serif, weight: weight) }
}

/// How a page is printed. The canvas takes the same colour as the paper, so pages have no visible edges.
nonisolated enum ReadingTheme: String, CaseIterable, Identifiable, Sendable {
    case automatic, light, paper, dark
    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "Auto"
        case .light: "Light"
        case .paper: "Paper"
        case .dark: "Dark"
        }
    }

    func resolved(_ system: ColorScheme) -> ReadingTheme { self == .automatic ? (system == .dark ? .dark : .light) : self }
    var interfaceStyle: UIUserInterfaceStyle { self == .automatic ? .unspecified : (self == .dark ? .dark : .light) }

    var background: UIColor {
        switch self {
        case .automatic, .light: UIColor(hex: 0xFDFDFC)
        case .paper: UIColor(hex: 0xF5EDDC)
        case .dark: UIColor(hex: 0x17181A)
        }
    }
    var text: UIColor {
        switch self {
        case .automatic, .light: UIColor(hex: 0x111111)
        case .paper: UIColor(hex: 0x2B2418)
        case .dark: UIColor(hex: 0xD8D5CE)
        }
    }
}

extension HighlightColor {
    var title: String { rawValue.capitalized }

    func fill(_ theme: ReadingTheme) -> UIColor {
        let hex: UInt32 = switch self {
        case .amber: 0xF2C14E
        case .sage: 0x7DB87D
        case .sky: 0x6CA9DC
        case .rose: 0xE28A9B
        }
        return UIColor(hex: hex, alpha: theme == .dark ? 0.30 : 0.36)
    }

    var swatch: Color { Color(uiColor: fill(.light).withAlphaComponent(0.9)) }
}

/// A hairline in the app's rule colour.
struct Rule: View {
    var body: some View { Color.rule.frame(height: 1 / UITraitCollection.current.displayScale).accessibilityHidden(true) }
}

/// Small sans-serif label above a group of content.
struct Eyebrow: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.footnote.weight(.medium)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
}
