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

    /// 计算相对亮度（WCAG 2.1）。
    public var relativeLuminance: Double {
        func linearize(_ channel: Double) -> Double {
            let clamped = min(max(channel, 0), 1)
            return clamped <= 0.03928 ? (clamped / 12.92) : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    /// 计算与另一不透明颜色的 WCAG 2.1 对比度。
    public func contrastRatio(against other: RGBAColor) -> Double {
        let l1 = relativeLuminance
        let l2 = other.relativeLuminance
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

/// 严格对应 docs/design/design-spec.md 的 22 个界面 Token 与 16 个终端 ANSI 色。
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
    public let warningFg: RGBAColor
    public let error: RGBAColor
    public let errorFg: RGBAColor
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
        warningFg: RGBAColor,
        error: RGBAColor,
        errorFg: RGBAColor,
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
        self.warningFg = warningFg
        self.error = error
        self.errorFg = errorFg
        self.info = info
        self.termbg = termbg
        self.termfg = termfg
        self.ansi16 = ansi16
    }
}

/// 主题调色板注册表（8 套主题 × 深浅色）。
public enum ThemeCatalog {
    public static func palette(for id: ThemeID, isDark: Bool) -> ThemePalette {
        switch (id, isDark) {
        case (.oneDark, true): return oneDarkDark
        case (.oneDark, false): return oneDarkLight
        case (.nord, true): return nordDark
        case (.nord, false): return nordLight
        case (.catppuccin, true): return catppuccinDark
        case (.catppuccin, false): return catppuccinLight
        case (.warmPaper, true): return warmPaperDark
        case (.warmPaper, false): return warmPaperLight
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

    // MARK: - 经典暗灰 One

    public static let oneDarkDark = ThemePalette(
        themeID: .oneDark,
        isDark: true,
        bg: RGBAColor(hex: "#1D2026"),
        surface: RGBAColor(hex: "#21252B"),
        elev: RGBAColor(hex: "#282C34"),
        border: RGBAColor(hex: "#323842"),
        field: RGBAColor(hex: "#FFFFFF", alpha: 0.06),
        glass: RGBAColor(hex: "#23272E", alpha: 0.70),
        glassBorder: RGBAColor(hex: "#FFFFFF", alpha: 0.08),
        text: RGBAColor(hex: "#D7DAE0"),
        text2: RGBAColor(hex: "#9DA5B4"),
        muted: RGBAColor(hex: "#848C9D"),
        accent: RGBAColor(hex: "#528BFF"),
        accent2: RGBAColor(hex: "#56B6C2"),
        accentFg: RGBAColor(hex: "#0A1426"),
        sel: RGBAColor(hex: "#528BFF", alpha: 0.20),
        success: RGBAColor(hex: "#98C379"),
        warning: RGBAColor(hex: "#E5C07B"),
        warningFg: RGBAColor(hex: "#1C1608"),
        error: RGBAColor(hex: "#E06C75"),
        errorFg: RGBAColor(hex: "#1F0B0D"),
        info: RGBAColor(hex: "#61AFEF"),
        termbg: RGBAColor(hex: "#21252B"),
        termfg: RGBAColor(hex: "#C8CFD8"),
        ansi16: ansi([
            "#282C34", "#E06C75", "#98C379", "#E5C07B", "#61AFEF", "#C678DD", "#56B6C2", "#ABB2BF",
            "#5C6370", "#EE8A91", "#B1D696", "#F0D197", "#82C2F5", "#D69AE8", "#76CBD6", "#E6EBF2"
        ])
    )

    public static let oneDarkLight = ThemePalette(
        themeID: .oneDark,
        isDark: false,
        bg: RGBAColor(hex: "#EAECEF"),
        surface: RGBAColor(hex: "#F4F5F7"),
        elev: RGBAColor(hex: "#FFFFFF"),
        border: RGBAColor(hex: "#D4D8DF"),
        field: RGBAColor(hex: "#1F2328", alpha: 0.05),
        glass: RGBAColor(hex: "#F2F4F7", alpha: 0.78),
        glassBorder: RGBAColor(hex: "#1F2328", alpha: 0.10),
        text: RGBAColor(hex: "#24292F"),
        text2: RGBAColor(hex: "#57606A"),
        muted: RGBAColor(hex: "#61686F"),
        accent: RGBAColor(hex: "#2563EB"),
        accent2: RGBAColor(hex: "#0891B2"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#2563EB", alpha: 0.14),
        success: RGBAColor(hex: "#2E8B57"),
        warning: RGBAColor(hex: "#C18401"),
        warningFg: RGBAColor(hex: "#1C1300"),
        error: RGBAColor(hex: "#E45649"),
        errorFg: RGBAColor(hex: "#1E0B0A"),
        info: RGBAColor(hex: "#4078F2"),
        termbg: RGBAColor(hex: "#FAFAFA"),
        termfg: RGBAColor(hex: "#383A42"),
        ansi16: ansi([
            "#383A42", "#E45649", "#50A14F", "#C18401", "#4078F2", "#A626A4", "#0184BC", "#696C77",
            "#8E929E", "#EE6E63", "#3E8E3E", "#986801", "#2664E0", "#8F1F8E", "#016B99", "#A0A1A7"
        ])
    )

    // MARK: - 北欧灰蓝 Nord

    public static let nordDark = ThemePalette(
        themeID: .nord,
        isDark: true,
        bg: RGBAColor(hex: "#242933"),
        surface: RGBAColor(hex: "#292E39"),
        elev: RGBAColor(hex: "#323846"),
        border: RGBAColor(hex: "#3E4657"),
        field: RGBAColor(hex: "#ECEFF4", alpha: 0.06),
        glass: RGBAColor(hex: "#2E3440", alpha: 0.72),
        glassBorder: RGBAColor(hex: "#ECEFF4", alpha: 0.08),
        text: RGBAColor(hex: "#ECEFF4"),
        text2: RGBAColor(hex: "#B7C0D1"),
        muted: RGBAColor(hex: "#8B96AC"),
        accent: RGBAColor(hex: "#88C0D0"),
        accent2: RGBAColor(hex: "#81A1C1"),
        accentFg: RGBAColor(hex: "#1B222C"),
        sel: RGBAColor(hex: "#88C0D0", alpha: 0.18),
        success: RGBAColor(hex: "#A3BE8C"),
        warning: RGBAColor(hex: "#EBCB8B"),
        warningFg: RGBAColor(hex: "#1F180A"),
        error: RGBAColor(hex: "#BF616A"),
        errorFg: RGBAColor(hex: "#1A0A0C"),
        info: RGBAColor(hex: "#81A1C1"),
        termbg: RGBAColor(hex: "#2E3440"),
        termfg: RGBAColor(hex: "#D8DEE9"),
        ansi16: ansi([
            "#3B4252", "#BF616A", "#A3BE8C", "#EBCB8B", "#81A1C1", "#B48EAD", "#88C0D0", "#E5E9F0",
            "#616E88", "#D07A82", "#B6D09F", "#F2D9A2", "#96B5D4", "#C7A3C0", "#9CD2E0", "#ECEFF4"
        ])
    )

    public static let nordLight = ThemePalette(
        themeID: .nord,
        isDark: false,
        bg: RGBAColor(hex: "#E5E9F0"),
        surface: RGBAColor(hex: "#ECEFF4"),
        elev: RGBAColor(hex: "#F7F9FC"),
        border: RGBAColor(hex: "#CBD3E0"),
        field: RGBAColor(hex: "#2E3440", alpha: 0.06),
        glass: RGBAColor(hex: "#EEF2F7", alpha: 0.78),
        glassBorder: RGBAColor(hex: "#5E81AC", alpha: 0.16),
        text: RGBAColor(hex: "#2E3440"),
        text2: RGBAColor(hex: "#4C566A"),
        muted: RGBAColor(hex: "#5D677A"),
        accent: RGBAColor(hex: "#4B6C96"),
        accent2: RGBAColor(hex: "#4C7A94"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#5E81AC", alpha: 0.15),
        success: RGBAColor(hex: "#5B8A56"),
        warning: RGBAColor(hex: "#B8862B"),
        warningFg: RGBAColor(hex: "#1B1304"),
        error: RGBAColor(hex: "#B54954"),
        errorFg: RGBAColor(hex: "#FFFFFF"),
        info: RGBAColor(hex: "#5E81AC"),
        termbg: RGBAColor(hex: "#F8FAFC"),
        termfg: RGBAColor(hex: "#2E3440"),
        ansi16: ansi([
            "#3B4252", "#B54954", "#5B8A56", "#B8862B", "#5E81AC", "#8E638B", "#3F8396", "#677285",
            "#5D687D", "#CC5B66", "#4A7545", "#9C6F1E", "#4C6E96", "#7A5177", "#2E6E80", "#8B95A8"
        ])
    )

    // MARK: - 柔雾蓝紫 Catppuccin

    public static let catppuccinDark = ThemePalette(
        themeID: .catppuccin,
        isDark: true,
        bg: RGBAColor(hex: "#181825"),
        surface: RGBAColor(hex: "#1E1E2E"),
        elev: RGBAColor(hex: "#27273A"),
        border: RGBAColor(hex: "#36374D"),
        field: RGBAColor(hex: "#CDD6F4", alpha: 0.06),
        glass: RGBAColor(hex: "#1E1E2E", alpha: 0.72),
        glassBorder: RGBAColor(hex: "#CDD6F4", alpha: 0.08),
        text: RGBAColor(hex: "#CDD6F4"),
        text2: RGBAColor(hex: "#A6ADC8"),
        muted: RGBAColor(hex: "#84889A"),
        accent: RGBAColor(hex: "#89B4FA"),
        accent2: RGBAColor(hex: "#B4BEFE"),
        accentFg: RGBAColor(hex: "#11111B"),
        sel: RGBAColor(hex: "#89B4FA", alpha: 0.18),
        success: RGBAColor(hex: "#A6E3A1"),
        warning: RGBAColor(hex: "#F9E2AF"),
        warningFg: RGBAColor(hex: "#1E190B"),
        error: RGBAColor(hex: "#F38BA8"),
        errorFg: RGBAColor(hex: "#220A12"),
        info: RGBAColor(hex: "#89DCEB"),
        termbg: RGBAColor(hex: "#1E1E2E"),
        termfg: RGBAColor(hex: "#CDD6F4"),
        ansi16: ansi([
            "#45475A", "#F38BA8", "#A6E3A1", "#F9E2AF", "#89B4FA", "#F5C2E7", "#94E2D5", "#BAC2DE",
            "#6C7086", "#F7A5BC", "#BCECB8", "#FCEBC4", "#A6C8FC", "#F8D5EE", "#B0ECE2", "#DCE2F7"
        ])
    )

    public static let catppuccinLight = ThemePalette(
        themeID: .catppuccin,
        isDark: false,
        bg: RGBAColor(hex: "#E6E9EF"),
        surface: RGBAColor(hex: "#EFF1F5"),
        elev: RGBAColor(hex: "#FAFBFD"),
        border: RGBAColor(hex: "#CCD0DA"),
        field: RGBAColor(hex: "#4C4F69", alpha: 0.06),
        glass: RGBAColor(hex: "#EFF1F5", alpha: 0.78),
        glassBorder: RGBAColor(hex: "#1E66F5", alpha: 0.14),
        text: RGBAColor(hex: "#4C4F69"),
        text2: RGBAColor(hex: "#56596E"),
        muted: RGBAColor(hex: "#646673"),
        accent: RGBAColor(hex: "#1A5CE0"),
        accent2: RGBAColor(hex: "#7287FD"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#1E66F5", alpha: 0.14),
        success: RGBAColor(hex: "#40A02B"),
        warning: RGBAColor(hex: "#DF8E1D"),
        warningFg: RGBAColor(hex: "#211402"),
        error: RGBAColor(hex: "#D20F39"),
        errorFg: RGBAColor(hex: "#FFFFFF"),
        info: RGBAColor(hex: "#04A5E5"),
        termbg: RGBAColor(hex: "#F7F8FB"),
        termfg: RGBAColor(hex: "#3A3D54"),
        ansi16: ansi([
            "#4C4F69", "#D20F39", "#40A02B", "#DF8E1D", "#1E66F5", "#EA76CB", "#179299", "#6C6F85",
            "#6C6F85", "#E64553", "#2F8A1E", "#C47812", "#1652CC", "#D05BB2", "#107A80", "#8C8FA1"
        ])
    )

    // MARK: - 护眼暖灰 Gruvbox

    public static let warmPaperDark = ThemePalette(
        themeID: .warmPaper,
        isDark: true,
        bg: RGBAColor(hex: "#242424"),
        surface: RGBAColor(hex: "#282828"),
        elev: RGBAColor(hex: "#32302F"),
        border: RGBAColor(hex: "#443F3B"),
        field: RGBAColor(hex: "#EBDBB2", alpha: 0.06),
        glass: RGBAColor(hex: "#2D2B2A", alpha: 0.72),
        glassBorder: RGBAColor(hex: "#EBDBB2", alpha: 0.08),
        text: RGBAColor(hex: "#EBDBB2"),
        text2: RGBAColor(hex: "#BDAE93"),
        muted: RGBAColor(hex: "#978F86"),
        accent: RGBAColor(hex: "#83A598"),
        accent2: RGBAColor(hex: "#B8BB26"),
        accentFg: RGBAColor(hex: "#1D2021"),
        sel: RGBAColor(hex: "#83A598", alpha: 0.20),
        success: RGBAColor(hex: "#B8BB26"),
        warning: RGBAColor(hex: "#FABD2F"),
        warningFg: RGBAColor(hex: "#1F1602"),
        error: RGBAColor(hex: "#FB4934"),
        errorFg: RGBAColor(hex: "#1F0704"),
        info: RGBAColor(hex: "#83A598"),
        termbg: RGBAColor(hex: "#282828"),
        termfg: RGBAColor(hex: "#EBDBB2"),
        ansi16: ansi([
            "#3C3836", "#CC241D", "#98971A", "#D79921", "#458588", "#B16286", "#689D6A", "#A89984",
            "#7C6F64", "#FB4934", "#B8BB26", "#FABD2F", "#83A598", "#D3869B", "#8EC07C", "#EBDBB2"
        ])
    )

    public static let warmPaperLight = ThemePalette(
        themeID: .warmPaper,
        isDark: false,
        bg: RGBAColor(hex: "#ECE6D6"),
        surface: RGBAColor(hex: "#F4EFE2"),
        elev: RGBAColor(hex: "#FAF7F0"),
        border: RGBAColor(hex: "#D5CBB6"),
        field: RGBAColor(hex: "#3C3836", alpha: 0.06),
        glass: RGBAColor(hex: "#F4EFE2", alpha: 0.78),
        glassBorder: RGBAColor(hex: "#504945", alpha: 0.14),
        text: RGBAColor(hex: "#2E2A27"),
        text2: RGBAColor(hex: "#5C544B"),
        muted: RGBAColor(hex: "#6D645A"),
        accent: RGBAColor(hex: "#356E71"),
        accent2: RGBAColor(hex: "#689D6A"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#3D7A7D", alpha: 0.15),
        success: RGBAColor(hex: "#6C7A17"),
        warning: RGBAColor(hex: "#B57614"),
        warningFg: RGBAColor(hex: "#1C1202"),
        error: RGBAColor(hex: "#B8251C"),
        errorFg: RGBAColor(hex: "#FFFFFF"),
        info: RGBAColor(hex: "#3D7A7D"),
        termbg: RGBAColor(hex: "#F9F6EC"),
        termfg: RGBAColor(hex: "#3C3836"),
        ansi16: ansi([
            "#3C3836", "#B8251C", "#6C7A17", "#B57614", "#3D7A7D", "#8F3F71", "#427B58", "#665C54",
            "#7C6F64", "#D13429", "#79740E", "#C9851A", "#2F6366", "#A85086", "#356648", "#928374"
        ])
    )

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
        muted: RGBAColor(hex: "#75848E"),
        accent: RGBAColor(hex: "#2DD4BF"),
        accent2: RGBAColor(hex: "#38BDF8"),
        accentFg: RGBAColor(hex: "#03201C"),
        sel: RGBAColor(hex: "#2DD4BF", alpha: 0.14),
        success: RGBAColor(hex: "#34D399"),
        warning: RGBAColor(hex: "#FBBF24"),
        warningFg: RGBAColor(hex: "#211602"),
        error: RGBAColor(hex: "#F87171"),
        errorFg: RGBAColor(hex: "#210909"),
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
        muted: RGBAColor(hex: "#596D76"),
        accent: RGBAColor(hex: "#0B7F75"),
        accent2: RGBAColor(hex: "#0284C7"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#0D9488", alpha: 0.16),
        success: RGBAColor(hex: "#059669"),
        warning: RGBAColor(hex: "#D97706"),
        warningFg: RGBAColor(hex: "#1F1000"),
        error: RGBAColor(hex: "#DC2626"),
        errorFg: RGBAColor(hex: "#FFFFFF"),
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
        muted: RGBAColor(hex: "#807C95"),
        accent: RGBAColor(hex: "#A78BFA"),
        accent2: RGBAColor(hex: "#6366F1"),
        accentFg: RGBAColor(hex: "#140E26"),
        sel: RGBAColor(hex: "#A78BFA", alpha: 0.16),
        success: RGBAColor(hex: "#4ADE80"),
        warning: RGBAColor(hex: "#FACC15"),
        warningFg: RGBAColor(hex: "#211A00"),
        error: RGBAColor(hex: "#FB7185"),
        errorFg: RGBAColor(hex: "#22080D"),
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
        muted: RGBAColor(hex: "#6A6287"),
        accent: RGBAColor(hex: "#7C3AED"),
        accent2: RGBAColor(hex: "#4F46E5"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#7C3AED", alpha: 0.16),
        success: RGBAColor(hex: "#16A34A"),
        warning: RGBAColor(hex: "#CA8A04"),
        warningFg: RGBAColor(hex: "#1F1500"),
        error: RGBAColor(hex: "#E11D48"),
        errorFg: RGBAColor(hex: "#FFFFFF"),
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
        muted: RGBAColor(hex: "#887F78"),
        accent: RGBAColor(hex: "#F59E0B"),
        accent2: RGBAColor(hex: "#F97316"),
        accentFg: RGBAColor(hex: "#261400"),
        sel: RGBAColor(hex: "#F59E0B", alpha: 0.14),
        success: RGBAColor(hex: "#A3C76D"),
        warning: RGBAColor(hex: "#F5B841"),
        warningFg: RGBAColor(hex: "#211602"),
        error: RGBAColor(hex: "#EF6B5B"),
        errorFg: RGBAColor(hex: "#210B08"),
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
        muted: RGBAColor(hex: "#756655"),
        accent: RGBAColor(hex: "#B45309"),
        accent2: RGBAColor(hex: "#EA580C"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#D97706", alpha: 0.16),
        success: RGBAColor(hex: "#4D7C0F"),
        warning: RGBAColor(hex: "#B45309"),
        warningFg: RGBAColor(hex: "#FFFFFF"),
        error: RGBAColor(hex: "#C2410C"),
        errorFg: RGBAColor(hex: "#FFFFFF"),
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
        muted: RGBAColor(hex: "#7D7D7D"),
        accent: RGBAColor(hex: "#FAFAFA"),
        accent2: RGBAColor(hex: "#A1A1AA"),
        accentFg: RGBAColor(hex: "#0A0A0A"),
        sel: RGBAColor(hex: "#FFFFFF", alpha: 0.16),
        success: RGBAColor(hex: "#A3E635"),
        warning: RGBAColor(hex: "#FBBF24"),
        warningFg: RGBAColor(hex: "#211602"),
        error: RGBAColor(hex: "#F87171"),
        errorFg: RGBAColor(hex: "#210909"),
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
        muted: RGBAColor(hex: "#5F6670"),
        accent: RGBAColor(hex: "#18181B"),
        accent2: RGBAColor(hex: "#4B5563"),
        accentFg: RGBAColor(hex: "#FFFFFF"),
        sel: RGBAColor(hex: "#18181B", alpha: 0.12),
        success: RGBAColor(hex: "#4D7C0F"),
        warning: RGBAColor(hex: "#B45309"),
        warningFg: RGBAColor(hex: "#FFFFFF"),
        error: RGBAColor(hex: "#DC2626"),
        errorFg: RGBAColor(hex: "#FFFFFF"),
        info: RGBAColor(hex: "#2563EB"),
        termbg: RGBAColor(hex: "#F9FAFB"),
        termfg: RGBAColor(hex: "#111827"),
        ansi16: ansi([
            "#171717", "#DC2626", "#4D7C0F", "#A16207", "#2563EB", "#9333EA", "#0E7490", "#737373",
            "#404040", "#EF4444", "#65A30D", "#CA8A04", "#3B82F6", "#A855F7", "#0891B2", "#A3A3A3"
        ])
    )
}
