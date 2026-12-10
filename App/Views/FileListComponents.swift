import HarmonyTermCore
import SwiftUI

/// 可输入目录跳转并支持右键复制路径的地址栏与面包屑组件。
struct DirectoryPathBarView: View {
    let currentPath: String
    let placeholder: String
    let breadcrumbs: [(name: String, path: String)]
    let themeManager: ThemeManager
    let onNavigate: (String) -> Void
    let onCopyPath: (String) -> Void

    @State private var pathDraft: String = ""

    var body: some View {
        let p = themeManager.palette
        let trimmedDraft = pathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPendingEdit = !trimmedDraft.isEmpty && trimmedDraft != currentPath

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 11))
                    .foregroundStyle(p.muted.swiftUIColor)

                TextField(placeholder, text: $pathDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.text.swiftUIColor)
                    .onSubmit {
                        submitDraft()
                    }
                    .onExitCommand {
                        pathDraft = currentPath
                    }

                if hasPendingEdit {
                    Button {
                        submitDraft()
                    } label: {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(p.accent.swiftUIColor)
                            .padding(2)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 999)
                    .quickTooltip("前往输入目录 (回车)")
                }

                Button {
                    onCopyPath(currentPath)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(p.text2.swiftUIColor)
                        .padding(3)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 5)
                .quickTooltip("复制当前目录路径")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(p.border.swiftUIColor.opacity(0.65), lineWidth: 1)
            )
            .contextMenu {
                Button("复制当前目录路径") {
                    onCopyPath(currentPath)
                }
            }

            if !breadcrumbs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { index, crumb in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(p.muted.swiftUIColor)
                            }
                            Button(crumb.name) {
                                onNavigate(crumb.path)
                            }
                            .buttonStyle(.plain)
                            .font(themeManager.uiFont(sizeOffset: -1, weight: crumb.path == currentPath ? .semibold : .regular))
                            .foregroundStyle(crumb.path == currentPath ? p.accent.swiftUIColor : p.text2.swiftUIColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 5)
                            .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .contextMenu {
                                Button("复制该目录路径") {
                                    onCopyPath(crumb.path)
                                }
                                Button("复制当前目录路径") {
                                    onCopyPath(currentPath)
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            pathDraft = currentPath
        }
        .onChange(of: currentPath) { _, newValue in
            pathDraft = newValue
        }
    }

    private func submitDraft() {
        let trimmed = pathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            pathDraft = currentPath
            return
        }
        onNavigate(trimmed)
    }
}

/// 根据面板宽度或用户显式展开开关决定的文件列可见集合。
struct FileVisibleColumns: Equatable {
    let showSize: Bool
    let showPermissions: Bool
    let showOwner: Bool
    let showModified: Bool
    let useSymbolicPermissions: Bool

    static func resolve(for width: CGFloat, forceAll: Bool, permissionsWidth: CGFloat) -> FileVisibleColumns {
        let symbolic = permissionsWidth >= 78
        if forceAll {
            return FileVisibleColumns(
                showSize: true,
                showPermissions: true,
                showOwner: true,
                showModified: true,
                useSymbolicPermissions: symbolic
            )
        }
        if width < 300 {
            return FileVisibleColumns(
                showSize: false,
                showPermissions: false,
                showOwner: false,
                showModified: false,
                useSymbolicPermissions: false
            )
        }
        if width < 400 {
            return FileVisibleColumns(
                showSize: true,
                showPermissions: false,
                showOwner: false,
                showModified: false,
                useSymbolicPermissions: false
            )
        }
        if width < 520 {
            return FileVisibleColumns(
                showSize: true,
                showPermissions: true,
                showOwner: false,
                showModified: false,
                useSymbolicPermissions: symbolic
            )
        }
        if width < 630 {
            return FileVisibleColumns(
                showSize: true,
                showPermissions: true,
                showOwner: false,
                showModified: true,
                useSymbolicPermissions: symbolic
            )
        }
        return FileVisibleColumns(
            showSize: true,
            showPermissions: true,
            showOwner: true,
            showModified: true,
            useSymbolicPermissions: symbolic
        )
    }
}

/// 文件列表列宽状态（支持拖动单列宽与一键展开全部列）。
struct FileListColumnState {
    var sizeWidth: CGFloat = 68
    var permissionsWidth: CGFloat = 86
    var ownerWidth: CGFloat = 96
    var modifiedWidth: CGFloat = 118
    var forceShowAllColumns: Bool = false

    func visibleColumns(for availableWidth: CGFloat) -> FileVisibleColumns {
        FileVisibleColumns.resolve(
            for: availableWidth,
            forceAll: forceShowAllColumns,
            permissionsWidth: permissionsWidth
        )
    }

    func metadataSectionWidth(for visible: FileVisibleColumns) -> CGFloat {
        var total: CGFloat = 0
        if visible.showSize {
            total += sizeWidth + 8
        }
        if visible.showPermissions {
            total += permissionsWidth + 8
        }
        if visible.showOwner {
            total += ownerWidth + 8
        }
        if visible.showModified {
            total += modifiedWidth + 8
        }
        return total
    }

    func rowContentWidth(availableWidth: CGFloat, visible: FileVisibleColumns) -> CGFloat {
        let fixedLeading: CGFloat = 16 + 16 + 8 // 左右 padding (8+8) + 图标 (16) + 间距 (8)
        let minNameWidth: CGFloat = 140
        let required = fixedLeading + minNameWidth + metadataSectionWidth(for: visible)
        return max(availableWidth, required)
    }

    func nameColumnWidth(rowWidth: CGFloat, visible: FileVisibleColumns) -> CGFloat {
        let fixedLeading: CGFloat = 16 + 16 + 8
        return max(140, rowWidth - fixedLeading - metadataSectionWidth(for: visible))
    }

    mutating func clampSize(_ value: CGFloat) {
        sizeWidth = min(max(52, value), 120)
    }

    mutating func clampPermissions(_ value: CGFloat) {
        permissionsWidth = min(max(54, value), 130)
    }

    mutating func clampOwner(_ value: CGFloat) {
        ownerWidth = min(max(70, value), 190)
    }

    mutating func clampModified(_ value: CGFloat) {
        modifiedWidth = min(max(100, value), 175)
    }
}

/// 文件列表吸顶表头：支持点击字段排序及拖动调整各元信息列宽。
struct FileColumnHeaderBar: View {
    @Binding var columnState: FileListColumnState
    @Binding var sortField: FileSortField
    @Binding var sortAscending: Bool
    let nameWidth: CGFloat
    let visible: FileVisibleColumns
    let themeManager: ThemeManager

    var body: some View {
        let p = themeManager.palette

        HStack(spacing: 0) {
            Spacer().frame(width: 24) // 与行内 16pt 图标 + 8pt 间距对齐

            Button {
                toggleSort(.name)
            } label: {
                HStack(spacing: 4) {
                    Text("名称")
                    if sortField == .name {
                        Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: nameWidth, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .pointingHandCursor()

            if visible.showSize {
                ColumnResizeDivider(palette: p) {
                    columnState.sizeWidth
                } onDragChange: { start, delta in
                    columnState.clampSize(start - delta)
                } onReset: {
                    columnState.sizeWidth = 68
                }

                Button {
                    toggleSort(.size)
                } label: {
                    HStack(spacing: 4) {
                        Spacer(minLength: 0)
                        Text("大小")
                        if sortField == .size {
                            Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                        }
                    }
                    .frame(width: columnState.sizeWidth, alignment: .trailing)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .pointingHandCursor()
            }

            if visible.showPermissions {
                ColumnResizeDivider(palette: p) {
                    columnState.permissionsWidth
                } onDragChange: { start, delta in
                    columnState.clampPermissions(start - delta)
                } onReset: {
                    columnState.permissionsWidth = 86
                }

                Text("权限")
                    .frame(width: columnState.permissionsWidth, alignment: .leading)
            }

            if visible.showOwner {
                ColumnResizeDivider(palette: p) {
                    columnState.ownerWidth
                } onDragChange: { start, delta in
                    columnState.clampOwner(start - delta)
                } onReset: {
                    columnState.ownerWidth = 96
                }

                Text("所属用户")
                    .frame(width: columnState.ownerWidth, alignment: .leading)
            }

            if visible.showModified {
                ColumnResizeDivider(palette: p) {
                    columnState.modifiedWidth
                } onDragChange: { start, delta in
                    columnState.clampModified(start - delta)
                } onReset: {
                    columnState.modifiedWidth = 118
                }

                Button {
                    toggleSort(.modified)
                } label: {
                    HStack(spacing: 4) {
                        Text("修改时间")
                        if sortField == .modified {
                            Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: columnState.modifiedWidth, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .pointingHandCursor()
            }
        }
        .font(themeManager.uiFont(sizeOffset: -2, weight: .semibold))
        .foregroundStyle(p.muted.swiftUIColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(p.elev.swiftUIColor.opacity(0.65))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(p.border.swiftUIColor.opacity(0.65))
                .frame(height: 1)
        }
    }

    private func toggleSort(_ field: FileSortField) {
        if sortField == field {
            sortAscending.toggle()
        } else {
            sortField = field
            sortAscending = true
        }
    }
}

/// 列表行右侧对齐渲染的大小、权限、所属用户、修改时间列。
struct FileRowMetadataView: View {
    let isDirectory: Bool
    let sizeText: String
    let permissionsText: String
    let ownerText: String
    let modifiedText: String
    let columnState: FileListColumnState
    let visible: FileVisibleColumns
    let themeManager: ThemeManager

    var body: some View {
        let p = themeManager.palette

        HStack(spacing: 8) {
            if visible.showSize {
                Text(isDirectory ? "--" : sizeText)
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .monospacedDigit()
                    .foregroundStyle(p.text2.swiftUIColor)
                    .lineLimit(1)
                    .frame(width: columnState.sizeWidth, alignment: .trailing)
            }

            if visible.showPermissions {
                Text(permissionsText)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .lineLimit(1)
                    .frame(width: columnState.permissionsWidth, alignment: .leading)
            }

            if visible.showOwner {
                Text(ownerText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.text2.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: columnState.ownerWidth, alignment: .leading)
            }

            if visible.showModified {
                Text(modifiedText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .lineLimit(1)
                    .frame(width: columnState.modifiedWidth, alignment: .leading)
            }
        }
    }
}

private struct ColumnResizeDivider: View {
    let palette: ThemePalette
    let onDragStart: () -> CGFloat
    let onDragChange: (_ startValue: CGFloat, _ delta: CGFloat) -> Void
    let onReset: () -> Void

    @State private var isHovered = false
    @State private var isDragging = false
    @State private var startValue: CGFloat?

    var body: some View {
        let active = isHovered || isDragging

        ZStack {
            Color.clear
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(active ? palette.accent.swiftUIColor : palette.border.swiftUIColor.opacity(0.65))
                .frame(width: active ? 2 : 1, height: 12)
        }
        .frame(width: 8, height: 16)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .pointerStyle(.columnResize)
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if startValue == nil {
                        startValue = onDragStart()
                        isDragging = true
                    }
                    guard let start = startValue else { return }
                    onDragChange(start, value.translation.width)
                }
                .onEnded { _ in
                    startValue = nil
                    isDragging = false
                }
        )
        .onTapGesture(count: 2, perform: onReset)
        .help("拖动调整列宽（双击恢复默认）")
    }
}
