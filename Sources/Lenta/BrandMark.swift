import AppKit
import SwiftUI

enum LentaBrand {
    static let image: NSImage = {
        let url: URL?
        if Bundle.main.bundleURL.pathExtension == "app" {
            // A distributed .app must use only its own resources. SwiftPM's module
            // accessor can otherwise fall back to the build machine's absolute path.
            url = Bundle.main.url(forResource: "LentaRibbon", withExtension: "png")
        } else {
            url = Bundle.module.url(forResource: "LentaRibbon", withExtension: "png")
        }
        guard let url, let image = NSImage(contentsOf: url) else {
            preconditionFailure("Lenta ribbon resource is missing")
        }
        return image
    }()
    static var menuImage: NSImage {
        let mark = NSImage(size: NSSize(width: 18, height: 18))
        mark.lockFocus()
        image.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18), from: .zero, operation: .sourceOver, fraction: 1)
        mark.unlockFocus(); return mark
    }
}

struct BrandMark: View {
    var size: CGFloat = 22
    var body: some View {
        NativeBrandMark().frame(width: size, height: size).accessibilityHidden(true)
    }
}

private struct NativeBrandMark: NSViewRepresentable {
    func makeNSView(context: Context) -> BrandImageView {
        let view = BrandImageView(); view.image = LentaBrand.image
        view.imageScaling = .scaleProportionallyUpOrDown; return view
    }
    func updateNSView(_ view: BrandImageView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: BrandImageView, context: Context) -> CGSize? { CGSize(width: proposal.width ?? 22, height: proposal.height ?? 22) }
}

final class BrandImageView: NSImageView {}
