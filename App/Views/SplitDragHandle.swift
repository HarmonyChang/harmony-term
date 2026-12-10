import HarmonyTermCore
import SwiftUI

enum SplitDragAxis {
    /// 左右分隔条，拖动调整水平宽度比例。
    case horizontal
    /// 上下分隔条，拖动调整垂直高度比例。
    case vertical
}

/// 可拖动分栏手柄，支持悬停高亮、列/行调整指针以及双击恢复默认尺寸。
struct SplitDragHandle: View {
    let axis: SplitDragAxis
    let palette: ThemePalette
    let onDragStart: () -> CGFloat
    let onDragChange: (_ startValue: CGFloat, _ delta: CGFloat) -> Void
    var onReset: (() -> Void)? = nil

    @State private var isHovered = false
    @State private var isDragging = false
    @State private var dragStartValue: CGFloat?

    var body: some View {
        let active = isHovered || isDragging

        ZStack {
            Color.clear

            Capsule()
                .fill(active ? palette.accent.swiftUIColor : palette.border.swiftUIColor.opacity(0.75))
                .frame(
                    width: axis == .horizontal ? (active ? 4 : 3) : (active ? 44 : 34),
                    height: axis == .horizontal ? (active ? 44 : 34) : (active ? 4 : 3)
                )
        }
        .frame(
            width: axis == .horizontal ? 8 : nil,
            height: axis == .vertical ? 8 : nil
        )
        .frame(
            maxWidth: axis == .vertical ? .infinity : nil,
            maxHeight: axis == .horizontal ? .infinity : nil
        )
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.12), value: active)
        .onHover { isHovered = $0 }
        .pointerStyle(axis == .horizontal ? .columnResize : .rowResize)
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartValue == nil {
                        dragStartValue = onDragStart()
                        isDragging = true
                    }
                    guard let start = dragStartValue else { return }
                    let delta = axis == .horizontal ? value.translation.width : value.translation.height
                    onDragChange(start, delta)
                }
                .onEnded { _ in
                    dragStartValue = nil
                    isDragging = false
                }
        )
        .onTapGesture(count: 2) {
            onReset?()
        }
        .help("拖动调整大小（双击恢复默认）")
    }
}
