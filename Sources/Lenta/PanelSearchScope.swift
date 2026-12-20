import SwiftUI
import LentaCore

struct PanelSearchScope: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let choice = model.sectionSearchChoice {
            HStack(spacing: 2) {
                option(L10n.tr("Везде"), local: false)
                option(choice.name, local: true)
            }
            .padding(2)
            .background(.secondary.opacity(0.09), in: Capsule())
            .accessibilityElement(children: .contain)
        } else {
            Text(L10n.tr("Все устройства"))
        }
    }

    private func option(_ title: String, local: Bool) -> some View {
        let active = local == (model.sectionSearch != nil)
        return Button {
            model.searchCurrentSection(local)
        } label: {
            Text(verbatim: title)
                .font(.caption.weight(active ? .semibold : .regular))
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 8).frame(height: 20)
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .background(active ? Color.accentColor.opacity(0.17) : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain)
            .help(title)
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier(local ? "lenta.search.section" : "lenta.search.everywhere")
    }
}
