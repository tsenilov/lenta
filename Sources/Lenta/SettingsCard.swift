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

/// One unobtrusive help target per group. Hover previews a short excerpt,
/// click or keyboard activation opens the complete explanation.
struct SettingsHelp: View {
    let title: String
    let message: String
    @State private var visible = false
    @State private var hovered = false

    static func preview(_ message: String) -> String {
        let paragraph = message.prefix(while: { !$0.isNewline })
        guard paragraph.count > 140 else { return String(paragraph) }
        let prefix = paragraph.prefix(136)
        if let stop = prefix.firstIndex(where: { "。！？।".contains($0) }) {
            return String(prefix[...stop])
        }
        if let stop = prefix.range(of: ". ") { return String(prefix[...stop.lowerBound]) }
        let end = prefix.lastIndex(where: \.isWhitespace) ?? prefix.endIndex
        let excerpt = prefix.distance(from: prefix.startIndex, to: end) < 70 ? prefix : prefix[..<end]
        return String(excerpt) + "…"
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
        .accessibilityLabel(L10n.tr("Справка") + " · " + title)
        .accessibilityHint(Self.preview(message))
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

private struct SettingsHeadingKey: EnvironmentKey {
    static let defaultValue = ""
}

private extension EnvironmentValues {
    var settingsHeading: String {
        get { self[SettingsHeadingKey.self] }
        set { self[SettingsHeadingKey.self] = newValue }
    }
}

struct SettingsRowsKey: PreferenceKey {
    static let defaultValue = Set<SettingsDestination.Row>()
    static func reduce(value: inout Set<SettingsDestination.Row>, nextValue: () -> Set<SettingsDestination.Row>) {
        value.formUnion(nextValue())
    }
}

private struct SettingsRow: ViewModifier {
    let label: String
    @Environment(\.settingsHeading) private var heading
    @Environment(\.settingsHighlight) private var highlight
    @Environment(\.settingsTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @AccessibilityFocusState private var found

    func body(content: Content) -> some View {
        let row = SettingsDestination.Row(heading: heading, label: label)
        let selected = highlight?.rowID == row
        content
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: theme.controlRadius)
                        .strokeBorder(ThemeAppearance(theme: theme, scheme: scheme, contrast: contrast).accent, lineWidth: 1.5)
                        .padding(.horizontal, -6).padding(.vertical, -3)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .accessibilityFocused($found)
            .onChange(of: selected, initial: true) { if selected { found = true } }
            .preference(key: SettingsRowsKey.self, value: [row])
            .id(row)
    }
}

extension View {
    func settingsRow(_ label: String) -> some View { modifier(SettingsRow(label: label)) }
}

struct SettingsCard<Content: View>: View {
    @Environment(\.settingsHeading) private var parentHeading
    @Environment(\.settingsHighlight) private var highlight
    @AccessibilityFocusState private var found
    @Environment(\.settingsTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private let title: String
    private let searchHeading: String?
    private let icon: String
    private let help: String?
    private let content: Content

    init(_ title: String, icon: String, help: String? = nil, searchHeading: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.searchHeading = searchHeading
        self.icon = icon
        self.help = help
        self.content = content()
    }

    init(_ title: String, icon: String, help: [String], @ViewBuilder content: () -> Content) {
        self.init(title, icon: icon, help: help.joined(separator: "\n\n"), content: content)
    }

    var body: some View {
        let style = ThemeAppearance(theme: theme, scheme: scheme, contrast: contrast)
        let heading = searchHeading ?? title
        let nested = !parentHeading.isEmpty
        let selected = highlight?.heading == heading && highlight?.row == nil
        let shape = RoundedRectangle(cornerRadius: theme.cardRadius * 0.75, style: .continuous)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                if !nested {
                    Image(systemName: icon).foregroundStyle(style.accent).frame(width: 16).accessibilityHidden(true)
                }
                Text(title).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($found)
                    .onChange(of: highlight, initial: true) {
                        if selected { found = true }
                    }
                Spacer(minLength: 0)
                if let help { SettingsHelp(title: title, message: help) }
            }
            .font(theme.typeface(nested ? 12 : 13, weight: .semibold))
            .foregroundStyle(nested ? Color.secondary : Color.primary)
            .frame(minHeight: nested && help == nil ? 0 : 22)
            .padding(.leading, nested ? 0 : 3).padding(.trailing, nested ? 0 : 9)
            VStack(alignment: .leading, spacing: 8) { content }
                .environment(\.settingsHeading, heading)
                .font(theme.typeface(13, weight: .regular))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, nested ? 0 : 14).padding(.vertical, nested ? 0 : 11)
                .background(nested ? Color.clear : style.surface, in: shape)
                .overlay(shape.strokeBorder(selected ? style.accent : (nested ? Color.clear : style.border),
                                            lineWidth: selected ? 2 : 1).allowsHitTesting(false))
        }
        .toggleStyle(.switch)
        .id(heading)
    }
}

struct SettingsSwitch: View {
    let title: String
    @Binding var isOn: Bool
    var hint: String = ""
    var context: String?

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).accessibilityLabel(context.map { $0 + " · " + title } ?? title).accessibilityHint(hint)
        .help(SettingsHelp.preview(hint))
        .settingsRow(title)
    }
}
