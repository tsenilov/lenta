import SwiftUI

enum CollectionColor {
    static func color(_ index: Int) -> Color {
        let palette: [Color] = [.purple, .teal, .orange, .pink, .blue, .green, .indigo, .red, .brown, .cyan, .mint, .yellow]
        if index < palette.count { return palette[max(0, index)] }
        return Color(hue: (Double(index) * 0.61803398875).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.8)
    }
}
