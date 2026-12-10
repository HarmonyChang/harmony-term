import AppKit
import HarmonyTermCore
import Observation
import SwiftUI

enum FloatingTooltipSpace {
    static let name = "harmonyTermWindowTooltipSpace"
}

/// 窗口级轻量悬浮提示控制器：悬停图标时在短延迟后于控件附近弹出说明气泡。
@Observable
@MainActor
final class FloatingTooltipController {
    private(set) var text: String?
    private(set) var anchorFrame: CGRect = .zero
    private(set) var edge: VerticalEdge = .bottom

    @ObservationIgnored private var activeOwnerID: UUID?
    @ObservationIgnored private var showTask: Task<Void, Never>?

    func show(_ text: String, ownerID: UUID, anchor: CGRect, edge: VerticalEdge = .bottom) {
        guard !text.isEmpty else { return }
        showTask?.cancel()
        activeOwnerID = ownerID
        showTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled, self.activeOwnerID == ownerID else { return }
            self.text = text
            self.anchorFrame = anchor
            self.edge = edge
        }
    }

    func updateIfActive(_ text: String, ownerID: UUID, anchor: CGRect, edge: VerticalEdge = .bottom) {
        guard activeOwnerID == ownerID else { return }
        if self.text != nil {
            self.text = text
            self.anchorFrame = anchor
            self.edge = edge
        } else if showTask != nil {
            show(text, ownerID: ownerID, anchor: anchor, edge: edge)
        }
    }

    func hide(ownerID: UUID) {
        guard activeOwnerID == ownerID else { return }
        showTask?.cancel()
        showTask = nil
        activeOwnerID = nil
        text = nil
    }

    func hideAll() {
        showTask?.cancel()
        showTask = nil
        activeOwnerID = nil
        text = nil
    }
}

extension EnvironmentValues {
    @Entry var floatingTooltipController: FloatingTooltipController? = nil
}

private struct QuickTooltipModifier: ViewModifier {
    let text: String
    let edge: VerticalEdge

    @Environment(\.floatingTooltipController) private var controller
    @State private var ownerID = UUID()
    @State private var anchorFrame: CGRect = .zero
    @State private var isHovered = false

    func body(content: Content) -> some View {
        labelledContent(content)
            .background {
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .named(FloatingTooltipSpace.name))
                    Color.clear
                        .onAppear {
                            anchorFrame = frame
                        }
                        .onChange(of: frame) { _, newFrame in
                            anchorFrame = newFrame
                            if isHovered {
                                controller?.updateIfActive(text, ownerID: ownerID, anchor: newFrame, edge: edge)
                            }
                        }
                }
            }
            .onChange(of: text) { _, newText in
                if isHovered {
                    controller?.updateIfActive(newText, ownerID: ownerID, anchor: anchorFrame, edge: edge)
                }
            }
            .onHover { hovering in
                isHovered = hovering
                if hovering {
                    controller?.show(text, ownerID: ownerID, anchor: anchorFrame, edge: edge)
                } else {
                    controller?.hide(ownerID: ownerID)
                }
            }
            .onDisappear {
                isHovered = false
                controller?.hide(ownerID: ownerID)
            }
    }

    @ViewBuilder
    private func labelledContent(_ content: Content) -> some View {
        if controller == nil {
            content.help(text)
        } else {
            content.accessibilityLabel(text)
        }
    }
}

private struct FloatingTooltipHostModifier: ViewModifier {
    let controller: FloatingTooltipController
    let palette: ThemePalette

    @State private var containerSize: CGSize = .zero
    @State private var pillSize: CGSize = CGSize(width: 120, height: 26)

    func body(content: Content) -> some View {
        content
            .environment(\.floatingTooltipController, controller)
            .coordinateSpace(name: FloatingTooltipSpace.name)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                containerSize = newSize
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
                controller.hideAll()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                controller.hideAll()
            }
            .overlay(alignment: .topLeading) {
                if let text = controller.text, containerSize.width > 0 {
                    let halfW = pillSize.width / 2
                    let minX = min(containerSize.width / 2, 10 + halfW)
                    let maxX = max(minX, containerSize.width - 10 - halfW)
                    let clampedCenterX = min(max(controller.anchorFrame.midX, minX), maxX)
                    let gap: CGFloat = 6
                    let preferBottom = controller.edge == .bottom
                    let fitsBottom = controller.anchorFrame.maxY + gap + pillSize.height + 8 <= containerSize.height
                    let fitsTop = controller.anchorFrame.minY - gap - pillSize.height >= 8
                    let centerY: CGFloat = {
                        if preferBottom {
                            if fitsBottom || !fitsTop {
                                return controller.anchorFrame.maxY + gap + pillSize.height / 2
                            }
                            return controller.anchorFrame.minY - gap - pillSize.height / 2
                        } else {
                            if fitsTop || !fitsBottom {
                                return controller.anchorFrame.minY - gap - pillSize.height / 2
                            }
                            return controller.anchorFrame.maxY + gap + pillSize.height / 2
                        }
                    }()

                    Text(text)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.text.swiftUIColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(palette.elev.swiftUIColor)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(palette.border.swiftUIColor, lineWidth: 1)
                        )
                        .shadow(color: palette.bg.swiftUIColor.opacity(0.32), radius: 8, y: 3)
                        .fixedSize()
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                            pillSize = newSize
                        }
                        .position(x: clampedCenterX, y: centerY)
                        .allowsHitTesting(false)
                        .transition(.opacity.animation(.easeOut(duration: 0.1)))
                }
            }
    }
}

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

    /// 为工具栏图标等控件同时提供系统提示与快速悬浮文字气泡。
    func quickTooltip(_ text: String, edge: VerticalEdge = .bottom) -> some View {
        modifier(QuickTooltipModifier(text: text, edge: edge))
    }

    /// 在窗口顶层容器挂载快速悬浮提示浮层宿主。
    func floatingTooltipHost(controller: FloatingTooltipController, palette: ThemePalette) -> some View {
        modifier(FloatingTooltipHostModifier(controller: controller, palette: palette))
    }
}
