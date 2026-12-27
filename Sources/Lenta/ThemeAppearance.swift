import LentaCore
import SwiftUI

/// The style travels with the library. Light, dark and increased contrast
/// always come from the Mac displaying it.
struct ThemeAppearance {
    let theme: LentaTheme
    let scheme: ColorScheme
    let contrast: ColorSchemeContrast

    var increased: Bool { contrast == .increased }
    var usesMaterial: Bool { !increased && (theme == .system || theme == .goldenGate) }

    private func color(_ light: UInt32, _ dark: UInt32) -> Color {
        let rgb = scheme == .dark ? dark : light
        return Color(.sRGB, red: Double(rgb >> 16) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    var accent: Color {
        switch theme {
        case .system: return .accentColor
        case .goldenGate: return increased ? color(0x003784, 0xC7E4FF) : color(0x005DCE, 0x78BAFF)
        case .eleven: return increased ? color(0x003854, 0xCBF2FF) : color(0x00678F, 0x60CDFF)
        case .cinnamonBun: return increased ? color(0x602209, 0xFFDECD) : color(0x914625, 0xFFB693)
        }
    }

    var canvas: Color {
        if increased { return Color(nsColor: .windowBackgroundColor) }
        switch theme {
        case .system: return Color(nsColor: .windowBackgroundColor)
        case .goldenGate: return color(0xEFF5FF, 0x171E2A)
        case .eleven: return color(0xF3F3F3, 0x202020)
        case .cinnamonBun: return color(0xFFF4EC, 0x211A17)
        }
    }

    var surface: Color {
        if increased { return Color(nsColor: .controlBackgroundColor) }
        switch theme {
        case .system: return Color(nsColor: .controlBackgroundColor).opacity(0.88)
        case .goldenGate: return color(0xFFFFFF, 0x263346).opacity(0.93)
        case .eleven: return color(0xFFFFFF, 0x2D2D2D)
        case .cinnamonBun: return color(0xF8E3D7, 0x3B2D26)
        }
    }

    var border: Color { Color.primary.opacity(increased ? 0.65 : theme == .system ? 0.06 : 0.14) }
}

extension LentaTheme {
    var cardRadius: CGFloat {
        switch self {
        case .system: return 16
        case .goldenGate: return 18
        case .eleven: return 8
        case .cinnamonBun: return 24
        }
    }

    var controlRadius: CGFloat {
        switch self {
        case .system, .goldenGate: return 8
        case .eleven: return 4
        case .cinnamonBun: return 20
        }
    }

    func typeface(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        switch self {
        case .system, .goldenGate: return .system(size: size, weight: weight)
        case .eleven: return .custom("Avenir Next", size: size).weight(weight)
        case .cinnamonBun: return .system(size: size, weight: weight, design: .rounded)
        }
    }

    var catalogLabel: String {
        switch self {
        case .system: return L10n.tr("Как в системе")
        case .goldenGate: return "Golden Gate"
        case .eleven: return "Eleven"
        case .cinnamonBun: return "Cinnamon Bun"
        }
    }
}

struct ThemePreferences: View {
    @Binding var theme: LentaTheme
    @State private var choosing = false

    var body: some View {
        Button { choosing = true } label: {
            HStack(spacing: 8) {
                Text(theme.catalogLabel).lineLimit(1).frame(minWidth: 115, alignment: .leading)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
            }
        }
        .accessibilityLabel(L10n.tr("Тема"))
        .accessibilityValue(theme.catalogLabel)
        .accessibilityIdentifier("lenta.appearance.theme")
        .popover(isPresented: $choosing) {
            ThemeGallery(selection: theme) { choice in
                choosing = false
                if theme != choice { theme = choice }
            }.onExitCommand { choosing = false }
        }
    }
}

/// Each sample uses the same palette, typeface and corners as a real card.
/// No preview writes a preference or reads the clipboard.
struct ThemeGallery: View {
    let selection: LentaTheme
    let choose: (LentaTheme) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered: LentaTheme?

    var body: some View {
        LazyVGrid(columns: [.init(.fixed(146)), .init(.fixed(146))], spacing: 10) {
            ForEach(LentaTheme.allCases) { option in
                let style = ThemeAppearance(theme: option, scheme: scheme, contrast: contrast)
                let selected = option == selection
                Button { choose(option) } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("Aa").font(option.typeface(21, weight: .semibold))
                            Spacer()
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 15)).foregroundStyle(style.accent)
                        }
                        Text(option.catalogLabel)
                            .font(option.typeface(12, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12).frame(width: 142, height: 82)
                    .background(style.surface, in: RoundedRectangle(cornerRadius: option.cardRadius))
                    .overlay(RoundedRectangle(cornerRadius: option.cardRadius)
                        .strokeBorder(selected || hovered == option ? style.accent : style.border, lineWidth: selected ? 2 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = option } else if hovered == option { hovered = nil }
                }
                .accessibilityLabel(option.catalogLabel)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }.frame(width: 302).padding(12)
    }
}
