import LentaCore
import SwiftUI

private struct SettingsThemeKey: EnvironmentKey {
    static let defaultValue = LentaTheme.system
}

extension EnvironmentValues {
    var settingsTheme: LentaTheme {
        get { self[SettingsThemeKey.self] }
        set { self[SettingsThemeKey.self] = newValue }
    }
}

/// One unobtrusive help target per group. Hover previews the first paragraph,
/// click or keyboard activation opens the complete explanation.
struct SettingsHelp: View {
    let title: String
    let message: String
    @State private var visible = false
    @State private var hovered = false

    static func preview(_ message: String) -> String {
        String(message.prefix(while: { !$0.isNewline }))
    }

    var body: some View {
        Button { visible.toggle() } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(visible || hovered ? Color.accentColor : Color.secondary)
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(title)
        .accessibilityHint(L10n.tr("Справка") + ". " + message)
        .help(Self.preview(message))
        .popover(isPresented: $visible) {
            SettingsHelpContent(title: title, message: message) { visible = false }
        }
    }
}

struct SettingsHelpContent: View {
    let title: String
    let message: String
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: close) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
                    .accessibilityLabel(L10n.tr("Закрыть")).help(L10n.tr("Закрыть"))
            }
            Text(message).font(.callout).lineSpacing(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(width: 320, alignment: .leading)
    }
}

struct SettingsCard<Content: View>: View {
    @Environment(\.settingsHighlight) private var highlight
    @AccessibilityFocusState private var found
    @Environment(\.settingsTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private let title: String
    private let icon: String
    private let help: String?
    private let content: Content

    init(_ title: String, icon: String, help: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.help = help
        self.content = content()
    }

    init(_ title: String, icon: String, help: [String], @ViewBuilder content: () -> Content) {
        self.init(title, icon: icon, help: help.joined(separator: "\n\n"), content: content)
    }

    var body: some View {
        let style = ThemeAppearance(theme: theme, scheme: scheme, contrast: contrast)
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius * 0.75, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(style.accent).frame(width: 16).accessibilityHidden(true)
                Text(title).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($found)
                    .onChange(of: highlight, initial: true) {
                        if highlight == title { found = true }
                    }
                Spacer(minLength: 0)
                if let help { SettingsHelp(title: title, message: help) }
            }
            .font(theme.typeface(13, weight: .semibold)).frame(minHeight: 22)
            .padding(.horizontal, 3)
            VStack(alignment: .leading, spacing: 8) { content }
                .font(theme.typeface(13, weight: .regular))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(style.surface, in: shape)
                .overlay(shape.strokeBorder(highlight == title ? style.accent : style.border,
                                            lineWidth: highlight == title ? 2 : 1).allowsHitTesting(false))
        }
        .toggleStyle(.switch)
        .id(title)
    }
}

struct SettingsSwitch: View {
    let title: String
    @Binding var isOn: Bool
    var hint: String = ""

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).accessibilityLabel(title).accessibilityHint(hint)
        .help(hint.isEmpty ? title : hint)
    }
}
