import AppKit
import SwiftUI
import LentaCore

struct ErrorBanner: View {
    let message: String
    let pasteboard: NSPasteboard
    let dismiss: () -> Void
    @State private var showingDetails = false
    @State private var copyFailed = false

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                .accessibilityLabel(L10n.tr("Ошибка"))
            Text(verbatim: message).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Button(L10n.tr("Подробнее")) {
                copyFailed = false
                showingDetails = true
            }.fixedSize()
            Button(L10n.tr("Закрыть"), action: dismiss).buttonStyle(.plain).fixedSize()
        }
        .font(.caption).controlSize(.small)
        .sheet(isPresented: $showingDetails) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.tr("Ошибка")).font(.headline)
                ScrollView {
                    Text(verbatim: message).textSelection(.enabled).lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.id(message)
                if copyFailed {
                    Text(L10n.tr("Не удалось записать содержимое в буфер обмена.")).foregroundStyle(.red)
                }
                HStack {
                    Button(L10n.tr("Скопировать")) { copyFailed = !Self.copy(message, to: pasteboard) }
                    Spacer()
                    Button(L10n.tr("Закрыть")) { showingDetails = false }.keyboardShortcut(.cancelAction)
                }
            }.padding(20).frame(width: 460, height: 280)
        }
    }

    static func copy(_ message: String, to pasteboard: NSPasteboard) -> Bool {
        // Publish the marker with the text so diagnostics stay out of history.
        let item = NSPasteboardItem()
        guard item.setString(message, forType: .string),
              item.setString("1", forType: .init("org.lenta.internal")) else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}
