import HarmonyTermCore
import SwiftUI

/// 设计规范统一圆角尺度（与 docs/design/design-spec.md 对齐）。
enum HTRadius {
    static let window: CGFloat = 18
    static let sidebar: CGFloat = 14
    static let panel: CGFloat = 12
    static let control: CGFloat = 8
    static let badge: CGFloat = 6
}

/// 实心强调按钮语义角色：确保每套主题深浅色下均使用显式对比度前景色。
enum HTPrimaryButtonRole {
    case accent
    case warning
    case error
}

/// 统一主操作实心按钮样式：替代 `.borderedProminent`，消除系统蓝混入与白字低对比问题。
struct HTPrimaryButtonStyle: ButtonStyle {
    let palette: ThemePalette
    var role: HTPrimaryButtonRole = .accent
    var compact: Bool = false
    var fullWidth: Bool = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HTPrimaryButtonBody(
            configuration: configuration,
            palette: palette,
            role: role,
            compact: compact,
            fullWidth: fullWidth,
            isEnabled: isEnabled
        )
    }
}

private struct HTPrimaryButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let palette: ThemePalette
    let role: HTPrimaryButtonRole
    let compact: Bool
    let fullWidth: Bool
    let isEnabled: Bool

    @State private var isHovered = false

    private var fillColor: Color {
        switch role {
        case .accent:
            return palette.accent.swiftUIColor
        case .warning:
            return palette.warning.swiftUIColor
        case .error:
            return palette.error.swiftUIColor
        }
    }

    private var foregroundColor: Color {
        switch role {
        case .accent:
            return palette.accentFg.swiftUIColor
        case .warning:
            return palette.warningFg.swiftUIColor
        case .error:
            return palette.errorFg.swiftUIColor
        }
    }

    var body: some View {
        let radius = compact ? HTRadius.badge : HTRadius.control
        configuration.label
            .fontWeight(.medium)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 4 : 6)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(fillColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(foregroundColor.opacity(configuration.isPressed ? 0.16 : (isHovered ? 0.08 : 0)))
                    )
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.92 : 1.0) : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onHover { hovering in
                isHovered = hovering && isEnabled
            }
            .pointingHandCursor(isEnabled)
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

/// 统一图标按钮（26×26，12.5pt 图标），强制绑定无障碍标签与悬浮提示。
struct ToolbarIconButton: View {
    let systemImage: String
    let label: String
    let palette: ThemePalette
    var isActive: Bool = false
    var activeColor: Color? = nil
    var tooltipEdge: VerticalEdge = .bottom
    var action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let tintColor = activeColor ?? palette.accent.swiftUIColor
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(
                    isActive
                        ? tintColor
                        : (isEnabled ? palette.text2.swiftUIColor : palette.muted.swiftUIColor.opacity(0.6))
                )
                .frame(width: 26, height: 26)
                .background(
                    isActive ? tintColor.opacity(0.14) : Color.clear,
                    in: RoundedRectangle(cornerRadius: HTRadius.badge, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .interactiveHover(fill: palette.elev.swiftUIColor, cornerRadius: HTRadius.badge)
        .accessibilityLabel(label)
        .quickTooltip(label, edge: tooltipEdge)
    }
}

/// 统一图标菜单按钮（26×26，12.5pt 图标），与 ToolbarIconButton 视觉尺寸保持一致。
struct ToolbarIconMenu<Content: View>: View {
    let systemImage: String
    let label: String
    let palette: ThemePalette
    var isActive: Bool = false
    var activeColor: Color? = nil
    var tooltipEdge: VerticalEdge = .bottom
    @ViewBuilder let content: () -> Content

    var body: some View {
        let tintColor = activeColor ?? palette.accent.swiftUIColor
        Menu {
            content()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(isActive ? tintColor : palette.text2.swiftUIColor)
                .frame(width: 26, height: 26)
                .background(
                    isActive ? tintColor.opacity(0.14) : Color.clear,
                    in: RoundedRectangle(cornerRadius: HTRadius.badge, style: .continuous)
                )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 26, height: 26)
        .interactiveHover(fill: palette.elev.swiftUIColor, cornerRadius: HTRadius.badge)
        .accessibilityLabel(label)
        .quickTooltip(label, edge: tooltipEdge)
    }
}

/// 形状 + 颜色双重编码的连接状态指示器（兼顾色弱用户与琥珀主题辨识度）。
struct ConnectionStatusIcon: View {
    let state: ConnectionState?
    let palette: ThemePalette
    var size: CGFloat = 9

    var body: some View {
        switch state {
        case .connected:
            Image(systemName: "circle.fill")
                .font(.system(size: size * 0.85, weight: .semibold))
                .foregroundStyle(palette.success.swiftUIColor)
                .frame(width: size + 3, height: size + 3)
                .accessibilityLabel("已连接")
        case .connecting:
            Image(systemName: "circle.dotted")
                .font(.system(size: size + 1, weight: .semibold))
                .foregroundStyle(palette.info.swiftUIColor)
                .frame(width: size + 3, height: size + 3)
                .accessibilityLabel("连接中")
        case .reconnecting:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: size + 0.5, weight: .semibold))
                .foregroundStyle(palette.warning.swiftUIColor)
                .frame(width: size + 3, height: size + 3)
                .accessibilityLabel("重连中")
        case .disconnected:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: size + 1, weight: .medium))
                .foregroundStyle(palette.error.swiftUIColor)
                .frame(width: size + 3, height: size + 3)
                .accessibilityLabel("已断开")
        case nil:
            Image(systemName: "circle")
                .font(.system(size: size * 0.85, weight: .regular))
                .foregroundStyle(palette.muted.swiftUIColor)
                .frame(width: size + 3, height: size + 3)
                .accessibilityLabel("未连接")
        }
    }
}

/// 适配系统“降低透明度”辅助功能的玻璃容器修饰器，避免在 `.glassEffect` 下重复叠涂半透明背景。
private struct AdaptiveGlassSurfaceModifier: ViewModifier {
    let palette: ThemePalette
    let cornerRadius: CGFloat
    let useCapsule: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if useCapsule {
            if reduceTransparency {
                content
                    .background(palette.surface.swiftUIColor, in: Capsule())
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(palette.border.swiftUIColor, lineWidth: 1))
            } else {
                content
                    .glassEffect(.regular, in: Capsule())
                    .overlay(Capsule().stroke(palette.glassBorder.swiftUIColor, lineWidth: 0.75))
            }
        } else {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            if reduceTransparency {
                content
                    .background(palette.surface.swiftUIColor, in: shape)
                    .clipShape(shape)
                    .overlay(shape.stroke(palette.border.swiftUIColor, lineWidth: 1))
            } else {
                content
                    .glassEffect(.regular, in: shape)
                    .overlay(shape.stroke(palette.glassBorder.swiftUIColor, lineWidth: 0.75))
            }
        }
    }
}

extension View {
    func adaptiveGlassSurface(palette: ThemePalette, cornerRadius: CGFloat) -> some View {
        modifier(AdaptiveGlassSurfaceModifier(palette: palette, cornerRadius: cornerRadius, useCapsule: false))
    }

    func adaptiveGlassCapsule(palette: ThemePalette) -> some View {
        modifier(AdaptiveGlassSurfaceModifier(palette: palette, cornerRadius: 0, useCapsule: true))
    }
}
