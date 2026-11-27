import Foundation

/// 平台无关 RGBA 颜色值（0...1）。
public struct RGBAColor: Hashable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init(hex: String, alpha: Double = 1.0) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r8 = Double((value >> 16) & 0xFF) / 255.0
        let g8 = Double((value >> 8) & 0xFF) / 255.0
        let b8 = Double(value & 0xFF) / 255.0
        self.init(r: r8, g: g8, b: b8, a: alpha)
    }

    /// 8-bit 分量（0...255），转为 UInt16 以直接适配 SwiftTerm.Color(red8:green8:blue8:)。
    public var r8: UInt16 { UInt16((min(max(r, 0), 1) * 255.0).rounded()) }
    public var g8: UInt16 { UInt16((min(max(g, 0), 1) * 255.0).rounded()) }
    public var b8: UInt16 { UInt16((min(max(b, 0), 1) * 255.0).rounded()) }

    public var hexString: String {
        String(format: "#%02X%02X%02X", r8, g8, b8)
    }
}

/// 严格对应 docs/design/design-spec.md 的 20 个界面 Token 与 16 个终端 ANSI 色。
public struct ThemePalette: Sendable, Equatable {
    public let themeID: ThemeID
    public let isDark: Bool

    public let bg: RGBAColor
    public let surface: RGBAColor
    public let elev: RGBAColor
    public let border: RGBAColor
    public let field: RGBAColor
    public let glass: RGBAColor
    public let glassBorder: RGBAColor
    public let text: RGBAColor
    public let text2: RGBAColor
    public let muted: RGBAColor
    public let accent: RGBAColor
    public let accent2: RGBAColor
    public let accentFg: RGBAColor
    public let sel: RGBAColor
    public let success: RGBAColor
    public let warning: RGBAColor
    public let error: RGBAColor
    public let info: RGBAColor
    public let termbg: RGBAColor
    public let termfg: RGBAColor
    public let ansi16: [RGBAColor]

    public init(
        themeID: ThemeID,
        isDark: Bool,
        bg: RGBAColor,
        surface: RGBAColor,
        elev: RGBAColor,
        border: RGBAColor,
        field: RGBAColor,
        glass: RGBAColor,
        glassBorder: RGBAColor,
        text: RGBAColor,
        text2: RGBAColor,
        muted: RGBAColor,
        accent: RGBAColor,
        accent2: RGBAColor,
        accentFg: RGBAColor,
        sel: RGBAColor,
        success: RGBAColor,
        warning: RGBAColor,
        error: RGBAColor,
        info: RGBAColor,
        termbg: RGBAColor,
        termfg: RGBAColor,
        ansi16: [RGBAColor]
    ) {
        self.themeID = themeID
        self.isDark = isDark
        self.bg = bg
        self.surface = surface
        self.elev = elev
        self.border = border
        self.field = field
        self.glass = glass
        self.glassBorder = glassBorder
        self.text = text
        self.text2 = text2
        self.muted = muted
        self.accent = accent
        self.accent2 = accent2
        self.accentFg = accentFg
        self.sel = sel
        self.success = success
        self.warning = warning
        self.error = error
        self.info = info
        self.termbg = termbg
        self.termfg = termfg
        self.ansi16 = ansi16
    }
}

/// 主题调色板注册表（4 套主题 × 深浅色）。
public enum ThemeCatalog {
    public static func palette(for id: ThemeID, isDark: Bool) -> ThemePalette {
        switch (id, isDark) {
        case (.aurora, true): return auroraDark
        case (.aurora, false): return auroraLight
        case (.nebula, true): return nebulaDark
        case (.nebula, false): return nebulaLight
        case (.ember, true): return emberDark
        case (.ember, false): return emberLight
        case (.graphite, true): return graphiteDark
        case (.graphite, false): return graphiteLight
        }
    }

    private static func ansi(_ hexes: [String]) -> [RGBAColor] {
        hexes.map { RGBAColor(hex: $0) }
    }

    // MARK: - 极光青 Aurora

    public static let auroraDark = ThemePalette(
        themeID: .aurora,
        isDark: true,
        bg: RGBAColor(hex: "#0B1015"),
        surface: RGBAColor(hex: "#10171D"),
        elev: RGBAColor(hex: "#18222B"),
        border: RGBAColor(hex: "#22303A"),
        field: RGBAColor(hex: "#FFFFFF", alpha: 0.05),
        glass: RGBAColor(hex: "#162028", alpha: 0.62),
        glassBorder: RGBAColor(hex: "#FFFFFF", alpha: 0.08),
        text: RGBAColor(hex: "#E6EDF3"),
        text2: RGBAColor(hex: "#A3B3BF"),
        muted: RGBAColor(hex: "#62737F"),
        accent: RGBAColor(hex: "#2DD4BF"),
        accent2: RGBAColor(hex: "#38BDF8"),
        accentFg: RGBAColor(hex: "#03201C"),
        sel: RGBAColor(hex: "#2DD4BF", alpha: 0.14),
        success: RGBAColor(hex: "#34D399"),
        warning: RGBAColor(hex: "#FBBF24"),
        error: RGBAColor(hex: "#F87171"),
        info: RGBAColor(hex: "#60A5FA"),
        termbg: RGBAColor(hex: "#0A0F13"),
        termfg: RGBAColor(hex: "#D7E2EA"),
        ansi16: ansi([
            "#1B2630", "#F87171", "#34D399", "#FBBF24", "#60A5FA", "#C084FC", "#2DD4BF", "#CBD5DC",
            "#4B5D6B", "#FCA5A5", "#6EE7B7", "#FDE68A", "#93C5FD", "#D8B4FE", "#5EEAD4", "#F1F5F9"
        ])
    )

    public static let auroraLight = ThemePalette(
        themeID: .aurora,
        isDark: false,
        bg: RGBAColor(hex: "#E4F2F5"),
        surface: RGBAColor(hex: "#F0F8FA"),
        elev: RGBAColor(hex: "#F8FCFD"),
        border: RGBAColor(hex: "#B8D7DE"),
        field: RGBAColor(hex: "#0E7490", alpha: 0.08),
        glass: RGBAColor(hex: "#E8F6F9", alpha: 0.72),
        glassBorder: RGBAColor(hex: "#0D9488", alpha: 0.18),
        text: RGBAColor(hex: "#0E1A22"),
        text2: RGBAColor(hex: "#3E5663"),
        muted: RGBAColor(hex: "#718A96"),
        accent: RGBAColor(hex: "#0D9488"),
        accent2: RGBAColor(hex: "#0284C7"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#0D9488", alpha: 0.16),
        success: RGBAColor(hex: "#059669"),
        warning: RGBAColor(hex: "#D97706"),
        error: RGBAColor(hex: "#DC2626"),
        info: RGBAColor(hex: "#0284C7"),
        termbg: RGBAColor(hex: "#F2FAFC"),
        termfg: RGBAColor(hex: "#0F2933"),
        ansi16: ansi([
            "#1C2B35", "#DC2626", "#059669", "#B45309", "#2563EB", "#9333EA", "#0D9488", "#64748B",
            "#475569", "#EF4444", "#10B981", "#D97706", "#3B82F6", "#A855F7", "#14B8A6", "#94A3B8"
        ])
    )

    // MARK: - 星夜紫 Nebula

    public static let nebulaDark = ThemePalette(
        themeID: .nebula,
        isDark: true,
        bg: RGBAColor(hex: "#0E0D14"),
        surface: RGBAColor(hex: "#13121B"),
        elev: RGBAColor(hex: "#1C1A27"),
        border: RGBAColor(hex: "#2A2738"),
        field: RGBAColor(hex: "#FFFFFF", alpha: 0.05),
        glass: RGBAColor(hex: "#1E1B2C", alpha: 0.62),
        glassBorder: RGBAColor(hex: "#FFFFFF", alpha: 0.08),
        text: RGBAColor(hex: "#ECEAF4"),
        text2: RGBAColor(hex: "#ADA8C2"),
        muted: RGBAColor(hex: "#6C6784"),
        accent: RGBAColor(hex: "#A78BFA"),
        accent2: RGBAColor(hex: "#6366F1"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#A78BFA", alpha: 0.16),
        success: RGBAColor(hex: "#4ADE80"),
        warning: RGBAColor(hex: "#FACC15"),
        error: RGBAColor(hex: "#FB7185"),
        info: RGBAColor(hex: "#818CF8"),
        termbg: RGBAColor(hex: "#0C0B11"),
        termfg: RGBAColor(hex: "#DEDAEC"),
        ansi16: ansi([
            "#211E2E", "#FB7185", "#4ADE80", "#FACC15", "#818CF8", "#E879F9", "#67E8F9", "#D4D0E2",
            "#4E4966", "#FDA4AF", "#86EFAC", "#FDE047", "#A5B4FC", "#F0ABFC", "#A5F3FC", "#F5F3FA"
        ])
    )

    public static let nebulaLight = ThemePalette(
        themeID: .nebula,
        isDark: false,
        bg: RGBAColor(hex: "#ECE7FA"),
        surface: RGBAColor(hex: "#F4F1FC"),
        elev: RGBAColor(hex: "#FAF8FF"),
        border: RGBAColor(hex: "#CCC1EC"),
        field: RGBAColor(hex: "#6D28D9", alpha: 0.08),
        glass: RGBAColor(hex: "#EFEAFB", alpha: 0.72),
        glassBorder: RGBAColor(hex: "#7C3AED", alpha: 0.18),
        text: RGBAColor(hex: "#16131F"),
        text2: RGBAColor(hex: "#4C4469"),
        muted: RGBAColor(hex: "#847AA8"),
        accent: RGBAColor(hex: "#7C3AED"),
        accent2: RGBAColor(hex: "#4F46E5"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#7C3AED", alpha: 0.16),
        success: RGBAColor(hex: "#16A34A"),
        warning: RGBAColor(hex: "#CA8A04"),
        error: RGBAColor(hex: "#E11D48"),
        info: RGBAColor(hex: "#4F46E5"),
        termbg: RGBAColor(hex: "#F7F4FE"),
        termfg: RGBAColor(hex: "#1E1638"),
        ansi16: ansi([
            "#1F1B2E", "#E11D48", "#16A34A", "#A16207", "#4F46E5", "#C026D3", "#0891B2", "#6B6585",
            "#4A4560", "#F43F5E", "#22C55E", "#CA8A04", "#6366F1", "#D946EF", "#06B6D4", "#9C97B2"
        ])
    )

    // MARK: - 琥珀 Ember

    public static let emberDark = ThemePalette(
        themeID: .ember,
        isDark: true,
        bg: RGBAColor(hex: "#121110"),
        surface: RGBAColor(hex: "#181614"),
        elev: RGBAColor(hex: "#221F1C"),
        border: RGBAColor(hex: "#302B26"),
        field: RGBAColor(hex: "#FFFFFF", alpha: 0.05),
        glass: RGBAColor(hex: "#24201C", alpha: 0.62),
        glassBorder: RGBAColor(hex: "#FFFFFF", alpha: 0.08),
        text: RGBAColor(hex: "#F2EEE8"),
        text2: RGBAColor(hex: "#B8AFA4"),
        muted: RGBAColor(hex: "#7A7068"),
        accent: RGBAColor(hex: "#F59E0B"),
        accent2: RGBAColor(hex: "#F97316"),
        accentFg: RGBAColor(hex: "#261400"),
        sel: RGBAColor(hex: "#F59E0B", alpha: 0.14),
        success: RGBAColor(hex: "#A3C76D"),
        warning: RGBAColor(hex: "#F5B841"),
        error: RGBAColor(hex: "#EF6B5B"),
        info: RGBAColor(hex: "#7FA7D9"),
        termbg: RGBAColor(hex: "#0F0E0D"),
        termfg: RGBAColor(hex: "#E8E1D7"),
        ansi16: ansi([
            "#2A2521", "#EF6B5B", "#A3C76D", "#F5B841", "#7FA7D9", "#D38FC6", "#6CC5B0", "#D9D0C4",
            "#5A5048", "#F4948A", "#BFDA8E", "#F8CF72", "#A3C2E6", "#E2B0D9", "#94D8C7", "#F7F2EA"
        ])
    )

    public static let emberLight = ThemePalette(
        themeID: .ember,
        isDark: false,
        bg: RGBAColor(hex: "#F7ECDC"),
        surface: RGBAColor(hex: "#FCF5EA"),
        elev: RGBAColor(hex: "#FFFBF4"),
        border: RGBAColor(hex: "#DFC8A6"),
        field: RGBAColor(hex: "#B45309", alpha: 0.08),
        glass: RGBAColor(hex: "#F9EFE0", alpha: 0.72),
        glassBorder: RGBAColor(hex: "#D97706", alpha: 0.18),
        text: RGBAColor(hex: "#1F1A15"),
        text2: RGBAColor(hex: "#5C4E3C"),
        muted: RGBAColor(hex: "#94816C"),
        accent: RGBAColor(hex: "#D97706"),
        accent2: RGBAColor(hex: "#EA580C"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#D97706", alpha: 0.16),
        success: RGBAColor(hex: "#4D7C0F"),
        warning: RGBAColor(hex: "#B45309"),
        error: RGBAColor(hex: "#C2410C"),
        info: RGBAColor(hex: "#1D4ED8"),
        termbg: RGBAColor(hex: "#FFF9F0"),
        termfg: RGBAColor(hex: "#2D1F12"),
        ansi16: ansi([
            "#2A2018", "#C2410C", "#4D7C0F", "#B45309", "#1D4ED8", "#A21CAF", "#0F766E", "#78716C",
            "#57534E", "#EA580C", "#65A30D", "#D97706", "#2563EB", "#C026D3", "#0D9488", "#A8A29E"
        ])
    )

    // MARK: - 石墨 Graphite

    public static let graphiteDark = ThemePalette(
        themeID: .graphite,
        isDark: true,
        bg: RGBAColor(hex: "#0A0A0A"),
        surface: RGBAColor(hex: "#111111"),
        elev: RGBAColor(hex: "#1A1A1A"),
        border: RGBAColor(hex: "#262626"),
        field: RGBAColor(hex: "#FFFFFF", alpha: 0.05),
        glass: RGBAColor(hex: "#1C1C1C", alpha: 0.62),
        glassBorder: RGBAColor(hex: "#FFFFFF", alpha: 0.08),
        text: RGBAColor(hex: "#EDEDED"),
        text2: RGBAColor(hex: "#A1A1A1"),
        muted: RGBAColor(hex: "#6B6B6B"),
        accent: RGBAColor(hex: "#FAFAFA"),
        accent2: RGBAColor(hex: "#A1A1AA"),
        accentFg: RGBAColor(hex: "#0A0A0A"),
        sel: RGBAColor(hex: "#FFFFFF", alpha: 0.08),
        success: RGBAColor(hex: "#A3E635"),
        warning: RGBAColor(hex: "#FBBF24"),
        error: RGBAColor(hex: "#F87171"),
        info: RGBAColor(hex: "#60A5FA"),
        termbg: RGBAColor(hex: "#080808"),
        termfg: RGBAColor(hex: "#E5E5E5"),
        ansi16: ansi([
            "#262626", "#F87171", "#A3E635", "#FBBF24", "#60A5FA", "#C084FC", "#22D3EE", "#D4D4D4",
            "#525252", "#FCA5A5", "#BEF264", "#FDE68A", "#93C5FD", "#D8B4FE", "#67E8F9", "#FAFAFA"
        ])
    )

    public static let graphiteLight = ThemePalette(
        themeID: .graphite,
        isDark: false,
        bg: RGBAColor(hex: "#E5E7EB"),
        surface: RGBAColor(hex: "#F1F3F5"),
        elev: RGBAColor(hex: "#FFFFFF"),
        border: RGBAColor(hex: "#C5CAD1"),
        field: RGBAColor(hex: "#111827", alpha: 0.07),
        glass: RGBAColor(hex: "#ECEEF1", alpha: 0.74),
        glassBorder: RGBAColor(hex: "#111827", alpha: 0.14),
        text: RGBAColor(hex: "#0A0A0A"),
        text2: RGBAColor(hex: "#4B5563"),
        muted: RGBAColor(hex: "#7B8491"),
        accent: RGBAColor(hex: "#18181B"),
        accent2: RGBAColor(hex: "#4B5563"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#18181B", alpha: 0.12),
        success: RGBAColor(hex: "#4D7C0F"),
        warning: RGBAColor(hex: "#B45309"),
        error: RGBAColor(hex: "#DC2626"),
        info: RGBAColor(hex: "#2563EB"),
        termbg: RGBAColor(hex: "#F9FAFB"),
        termfg: RGBAColor(hex: "#111827"),
        ansi16: ansi([
            "#171717", "#DC2626", "#4D7C0F", "#A16207", "#2563EB", "#9333EA", "#0E7490", "#737373",
            "#404040", "#EF4444", "#65A30D", "#CA8A04", "#3B82F6", "#A855F7", "#0891B2", "#A3A3A3"
        ])
    )
}
