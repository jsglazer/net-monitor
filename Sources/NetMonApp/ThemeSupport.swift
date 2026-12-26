import DevStyleKit
import NetMonCore
import SwiftUI

// Every colour, font and size here comes from the active DevStyle profile, except the filter's cyan.

extension DSTheme {
    func color(_ health: Health) -> Color {
        switch health {
        case .up: color("success")
        case .down: color("error")
        case .disagree: color("warning")
        case .away, .unknown: color("muted")
        }
    }

    /// Marks what a filter found. DevStyle has no cyan, so this is a fixed one that shows on either background.
    var filterHighlight: Color {
        appearance == .dark ? Color(.sRGB, red: 0.13, green: 0.83, blue: 0.93) : Color(.sRGB, red: 0.03, green: 0.57, blue: 0.7)
    }

    /// The monospaced font at a share of its profile size.
    func mono(_ scale: CGFloat = 0.86) -> Font { font("mono-font", sizeToken: "mono-size", scale: scale) }

    var space: CGFloat { size("space") }
}

/// A pane's title bar; brighter while the keyboard acts on that pane.
struct PaneHeader: View {
    @Environment(\.dsTheme) private var theme
    let title: String
    var detail = ""
    var isFocused = false

    var body: some View {
        HStack(spacing: theme.space) {
            Text(title).fontWeight(.semibold).foregroundStyle(theme.color("fg"))
            Spacer(minLength: 0)
            Text(detail).foregroundStyle(theme.color("muted")).lineLimit(1).truncationMode(.middle)
        }
        .font(theme.mono())
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(theme.color("heading-bg"))
        .overlay(alignment: .leading) {
            if isFocused { theme.color("accent").frame(width: 3) }
        }
        .accessibilityAddTraits(.isHeader)
    }
}
