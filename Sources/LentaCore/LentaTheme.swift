/// Stable cross-platform identifiers. Each client owns the rendering details.
public enum LentaTheme: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case goldenGate = "golden-gate"
    case eleven = "eleven"
    case cinnamonBun = "cinnamon-bun"

    public var id: String { rawValue }
}
