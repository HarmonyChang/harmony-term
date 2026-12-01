import SwiftUI

/// 为可点击控件在启用状态下提供手型指针反馈。
struct InteractivePointerModifier: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    let enabled: Bool

    func body(content: Content) -> some View {
        content
            .pointerStyle(isEnabled && enabled ? .link : .default)
    }
}

/// 为无边框或纯图标控件提供柔和的主题色悬停底色与手型指针反馈。
struct InteractiveHoverModifier: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    let fill: Color
    let cornerRadius: CGFloat
    let enabled: Bool

    func body(content: Content) -> some View {
        let active = isEnabled && enabled
        content
            .background(
                active && isHovered ? fill : Color.clear,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
            .pointerStyle(active ? .link : .default)
    }
}

/// 为可选中行提供选中态与悬停态主题色背景以及手型指针反馈。
struct InteractiveRowHoverModifier: ViewModifier {
    @State private var isHovered = false

    let isSelected: Bool
    let selectedFill: Color
    let hoverFill: Color
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(
                isSelected ? selectedFill : (isHovered ? hoverFill : Color.clear),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
            .pointerStyle(.link)
    }
}

extension View {
    /// 当视图处于可用态且 `enabled` 为真时显示手型光标，否则保持默认箭头。
    ///
    /// 若同一控件同时使用 `.disabled(...)`，需将本修饰器置于 `.disabled(...)` 之前以正确读取 `isEnabled`。
    func pointingHandCursor(_ enabled: Bool = true) -> some View {
        modifier(InteractivePointerModifier(enabled: enabled))
    }

    /// 为平面按钮、图标按钮或胶囊关闭按钮添加悬停底色与手型光标。
    ///
    /// 若同一控件同时使用 `.disabled(...)`，需将本修饰器置于 `.disabled(...)` 之前以正确读取 `isEnabled`。
    func interactiveHover(
        fill: Color,
        cornerRadius: CGFloat = 6,
        enabled: Bool = true
    ) -> some View {
        modifier(InteractiveHoverModifier(fill: fill, cornerRadius: cornerRadius, enabled: enabled))
    }

    /// 为列表行或文件行添加选中背景、悬停背景与手型光标。
    func interactiveRowHover(
        isSelected: Bool,
        selectedFill: Color,
        hoverFill: Color,
        cornerRadius: CGFloat = 6
    ) -> some View {
        modifier(
            InteractiveRowHoverModifier(
                isSelected: isSelected,
                selectedFill: selectedFill,
                hoverFill: hoverFill,
                cornerRadius: cornerRadius
            )
        )
    }
}
