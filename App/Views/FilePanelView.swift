import HarmonyTermCore
import SwiftUI
import UniformTypeIdentifiers

enum FilePanelDockEdge: String, CaseIterable, Sendable {
    case trailing
    case bottom
}

/// 样式 A：主窗口停靠式远端文件面板（支持右侧 / 底部停靠、OSC 7 跟随、拖拽上传、弹出样式 B 双栏窗口）。
struct FilePanelView: View {
    @Bindable var model: FileManagerModel
    let themeManager: ThemeManager
    @Binding var dockEdge: FilePanelDockEdge
    let onOpenFile: (SFTPDirectoryEntry) -> Void
    let onOpenDualPane: () -> Void
    let onClose: () -> Void

    @State private var isDropTargeted = false
    @State private var isPresentingMkdir = false
    @State private var renamingEntry: SFTPDirectoryEntry?
    @State private var chmodEntry: SFTPDirectoryEntry?
    @State private var entriesPendingDelete: [SFTPDirectoryEntry] = []
    @State private var pendingUploadURLs: [URL]?
    @State private var columnState = FileListColumnState()

    var body: some View {
        let p = themeManager.palette

        VStack(spacing: 8) {
            headerBar(palette: p)

            breadcrumbsAndFilterBar(palette: p)

            if let err = model.remoteErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(p.error.swiftUIColor)
                    Text(err)
                        .font(themeManager.uiFont(sizeOffset: -2))
                        .foregroundStyle(p.error.swiftUIColor)
                        .lineLimit(2)
                    Spacer()
                    Button("重连") {
                        Task { await model.reconnect() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .pointingHandCursor()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(p.elev.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            remoteListView(palette: p)

            if !model.transferItems.isEmpty || model.activeConflictItem != nil {
                TransferQueueDrawerView(model: model, themeManager: themeManager, compact: true)
            }
        }
        .padding(10)
        .background(p.surface.swiftUIColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isDropTargeted ? p.accent.swiftUIColor : p.border.swiftUIColor, lineWidth: isDropTargeted ? 2 : 1)
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            Task {
                let urls = await DropURLDecoder.extractFileURLs(from: providers)
                if !urls.isEmpty {
                    pendingUploadURLs = urls
                }
            }
            return true
        }
        .task(id: model.sessionID) {
            await model.connectIfNeeded()
        }
        .sheet(isPresented: $isPresentingMkdir) {
            RemoteNamePromptSheet(
                title: "新建远端文件夹",
                message: "将在 \(model.remoteCurrentPath) 下创建目录：",
                confirmLabel: "创建",
                inputText: "",
                themeManager: themeManager
            ) { name in
                Task { await model.createRemoteDirectory(name: name) }
            }
        }
        .sheet(item: $renamingEntry) { entry in
            RemoteNamePromptSheet(
                title: "重命名",
                message: "输入 \(entry.name) 的新名称：",
                confirmLabel: "确定",
                inputText: entry.name,
                themeManager: themeManager,
                confirmationProvider: { newName in
                    RemoteNamePromptSheet.ConfirmationSpec.remoteRename(
                        entry: entry,
                        newName: newName,
                        existingEntries: model.remoteEntries
                    )
                }
            ) { newName in
                if newName != entry.name {
                    Task { await model.renameRemote(entry: entry, newName: newName) }
                }
            }
        }
        .sheet(item: $chmodEntry) { entry in
            RemoteChmodSheet(
                entry: entry,
                octalMode: entry.attributes.permissionsOctalString,
                themeManager: themeManager
            ) { mode in
                Task { await model.setPermissions(octalString: mode, for: entry) }
            }
        }
        .confirmationDialog(
            deleteConfirmationTitle,
            isPresented: Binding(
                get: { !entriesPendingDelete.isEmpty },
                set: { if !$0 { entriesPendingDelete = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button("确认删除", role: .destructive) {
                let targets = entriesPendingDelete
                entriesPendingDelete = []
                Task { await model.deleteRemote(entries: targets) }
            }
            Button("取消", role: .cancel) {
                entriesPendingDelete = []
            }
        } message: {
            Text(deleteConfirmationMessage)
        }
        .alert(
            "确认上传到远端目录？",
            isPresented: Binding(
                get: { !(pendingUploadURLs ?? []).isEmpty },
                set: { if !$0 { pendingUploadURLs = nil } }
            ),
            presenting: pendingUploadURLs
        ) { urls in
            Button("取消", role: .cancel) {
                pendingUploadURLs = nil
            }
            Button("确认上传") {
                pendingUploadURLs = nil
                Task { await model.uploadURLs(urls) }
            }
        } message: { urls in
            Text(uploadConfirmationMessage(for: urls))
        }
    }

    private var deleteConfirmationTitle: String {
        if entriesPendingDelete.count == 1, let first = entriesPendingDelete.first {
            return "确认删除「\(first.name)」？"
        }
        return "确认删除选中的 \(entriesPendingDelete.count) 个项目？"
    }

    private var deleteConfirmationMessage: String {
        let names = FileManagerModel.summarizeItemNames(entriesPendingDelete.map(\.name))
        var lines = [
            "将删除：\(names)",
            "所在目录：\(model.remoteCurrentPath)",
            "目录将递归删除（符号链接仅移除链接本身，不会误删外部目录内容）。此操作不可撤销。",
        ]
        if entriesPendingDelete.contains(where: { FileManagerModel.isSensitiveRemotePath($0.path) })
            || FileManagerModel.isSensitiveRemotePath(model.remoteCurrentPath) {
            lines.append("警告：目标涉及系统敏感目录，请务必再次确认。")
        }
        return lines.joined(separator: "\n")
    }

    private func uploadConfirmationMessage(for urls: [URL]) -> String {
        let names = FileManagerModel.summarizeItemNames(urls.map(\.lastPathComponent))
        var lines = [
            "待上传：\(names)（共 \(urls.count) 项）",
            "目标远端目录：\(model.remoteCurrentPath)",
        ]
        let existingNames = Set(model.remoteEntries.map(\.name))
        let conflicts = urls.map(\.lastPathComponent).filter { existingNames.contains($0) }
        if !conflicts.isEmpty {
            lines.append("提示：目标目录已存在同名项目（\(FileManagerModel.summarizeItemNames(conflicts))），将按当前冲突策略「\(model.conflictPolicy.displayName)」处理。")
        }
        if FileManagerModel.isSensitiveRemotePath(model.remoteCurrentPath) {
            lines.append("注意：目标位于系统敏感目录，请确认写入权限与影响。")
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func headerBar(palette p: ThemePalette) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(model.isConnected ? p.success.swiftUIColor : p.warning.swiftUIColor)
                .frame(width: 7, height: 7)

            Text("文件 · \(model.sessionTitle)")
                .font(themeManager.uiFont(weight: .semibold))
                .foregroundStyle(p.text.swiftUIColor)
                .lineLimit(1)

            if model.isRemoteLoading {
                ProgressView()
                    .controlSize(.mini)
            }

            Spacer()

            Button {
                model.followTerminalDirectory.toggle()
            } label: {
                Image(systemName: model.followTerminalDirectory ? "link.circle.fill" : "link.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(model.followTerminalDirectory ? p.accent.swiftUIColor : p.muted.swiftUIColor)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
            .quickTooltip("跟随终端当前目录（OSC 7）")

            Button {
                let urls = FilePickerHelper.pickUploadURLs()
                guard !urls.isEmpty else { return }
                pendingUploadURLs = urls
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 12))
                    .foregroundStyle(p.text2.swiftUIColor)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
            .quickTooltip("上传本地文件或文件夹...")

            Button {
                isPresentingMkdir = true
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 12))
                    .foregroundStyle(p.text2.swiftUIColor)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
            .quickTooltip("新建远端目录")

            Button {
                Task { await model.refreshRemote() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .foregroundStyle(p.text2.swiftUIColor)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
            .quickTooltip("刷新远端目录")

            Button {
                columnState.forceShowAllColumns.toggle()
            } label: {
                Image(systemName: columnState.forceShowAllColumns ? "tablecells.fill" : "tablecells")
                    .font(.system(size: 12))
                    .foregroundStyle(columnState.forceShowAllColumns ? p.accent.swiftUIColor : p.text2.swiftUIColor)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
            .quickTooltip(columnState.forceShowAllColumns ? "恢复按宽度自动隐藏列" : "展开全部文件信息列")

            Button {
                dockEdge = dockEdge == .trailing ? .bottom : .trailing
            } label: {
                Image(systemName: dockEdge == .trailing ? "rectangle.bottomhalf.inset.filled" : "rectangle.righthalf.inset.filled")
                    .font(.system(size: 12))
                    .foregroundStyle(p.text2.swiftUIColor)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
            .quickTooltip(dockEdge == .trailing ? "切换到底部停靠" : "切换到右侧停靠")

            Button {
                onOpenDualPane()
            } label: {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 12))
                    .foregroundStyle(p.accent.swiftUIColor)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
            .quickTooltip("弹出独立双栏文件窗口")

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
            .quickTooltip("关闭文件面板 (⌘⇧F)")
        }
    }

    @ViewBuilder
    private func breadcrumbsAndFilterBar(palette p: ThemePalette) -> some View {
        VStack(spacing: 6) {
            DirectoryPathBarView(
                currentPath: model.remoteCurrentPath,
                placeholder: "输入远端目录路径后回车（支持 ~ 与相对路径）",
                breadcrumbs: SFTPPath.breadcrumbs(for: model.remoteCurrentPath),
                themeManager: themeManager,
                onNavigate: { target in
                    Task { await model.navigateRemote(to: target) }
                },
                onCopyPath: { path in
                    FileManagerModel.copyToPasteboard(path)
                }
            )

            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(p.muted.swiftUIColor)
                    TextField("过滤远端文件名...", text: $model.remoteFilterText)
                        .textFieldStyle(.plain)
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.text.swiftUIColor)
                    if !model.remoteFilterText.isEmpty {
                        Button {
                            model.remoteFilterText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(p.muted.swiftUIColor)
                                .padding(2)
                        }
                        .buttonStyle(.plain)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 999)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                Menu {
                    ForEach(FileSortField.allCases, id: \.self) { field in
                        Button {
                            if model.remoteSortField == field {
                                model.remoteSortAscending.toggle()
                            } else {
                                model.remoteSortField = field
                                model.remoteSortAscending = true
                            }
                        } label: {
                            if model.remoteSortField == field {
                                Label(field.displayName, systemImage: model.remoteSortAscending ? "arrow.up" : "arrow.down")
                            } else {
                                Text(field.displayName)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 11))
                        .foregroundStyle(p.text2.swiftUIColor)
                        .padding(6)
                        .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .pointingHandCursor()
                .help("排序方式")
            }
        }
    }

    @ViewBuilder
    private func remoteListView(palette p: ThemePalette) -> some View {
        GeometryReader { listGeo in
            let availableWidth = max(210, listGeo.size.width)
            let visible = columnState.visibleColumns(for: availableWidth)
            let rowWidth = columnState.rowContentWidth(availableWidth: availableWidth, visible: visible)
            let nameWidth = columnState.nameColumnWidth(rowWidth: rowWidth, visible: visible)

            ScrollView(.horizontal, showsIndicators: rowWidth > availableWidth + 1) {
                VStack(spacing: 0) {
                    FileColumnHeaderBar(
                        columnState: $columnState,
                        sortField: $model.remoteSortField,
                        sortAscending: $model.remoteSortAscending,
                        nameWidth: nameWidth,
                        visible: visible,
                        themeManager: themeManager
                    )

                    ScrollView(.vertical) {
                        LazyVStack(spacing: 2) {
                            if model.remoteCurrentPath != "/" {
                                Button {
                                    Task { await model.navigateRemoteUp() }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "arrow.turn.up.left")
                                            .font(.system(size: 12))
                                            .foregroundStyle(p.accent2.swiftUIColor)
                                            .frame(width: 16)
                                        Text("..")
                                            .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                                            .foregroundStyle(p.text2.swiftUIColor)
                                        Spacer()
                                        Text("返回上级")
                                            .font(themeManager.uiFont(sizeOffset: -2))
                                            .foregroundStyle(p.muted.swiftUIColor)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .interactiveHover(fill: p.elev.swiftUIColor.opacity(0.75), cornerRadius: 6)
                            }

                            ForEach(model.filteredRemoteEntries) { entry in
                                remoteRow(entry: entry, nameWidth: nameWidth, visible: visible, palette: p)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contextMenu {
                        Button("复制当前目录路径") {
                            FileManagerModel.copyToPasteboard(model.remoteCurrentPath)
                        }
                        Button("新建远端目录...") {
                            isPresentingMkdir = true
                        }
                        Button("刷新") {
                            Task { await model.refreshRemote() }
                        }
                    }
                }
                .frame(width: rowWidth, height: listGeo.size.height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(p.bg.swiftUIColor.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func remoteRow(
        entry: SFTPDirectoryEntry,
        nameWidth: CGFloat,
        visible: FileVisibleColumns,
        palette p: ThemePalette
    ) -> some View {
        let isSelected = model.selectedRemotePaths.contains(entry.path)
        let hasMetadata = visible.showSize || visible.showPermissions || visible.showOwner || visible.showModified
        let permissionsText = visible.useSymbolicPermissions
            ? entry.attributes.permissionsSymbolicString
            : entry.attributes.permissionsOctalString

        HStack(spacing: 8) {
            Image(systemName: iconName(for: entry))
                .font(.system(size: 12))
                .foregroundStyle(iconColor(for: entry, palette: p))
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.text.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let target = entry.symlinkTarget {
                    Text("→ \(target)")
                        .font(themeManager.uiFont(sizeOffset: -2))
                        .foregroundStyle(p.info.swiftUIColor)
                        .lineLimit(1)
                }
            }
            .frame(width: nameWidth, alignment: .leading)

            if hasMetadata {
                FileRowMetadataView(
                    isDirectory: entry.isDirectory,
                    sizeText: FileManagerModel.formatByteCount(entry.fileSize),
                    permissionsText: permissionsText,
                    ownerText: entry.ownerGroupDisplay,
                    modifiedText: FileManagerModel.formatDate(entry.attributes.modificationDate),
                    columnState: columnState,
                    visible: visible,
                    themeManager: themeManager
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .interactiveRowHover(
            isSelected: isSelected,
            selectedFill: p.sel.swiftUIColor,
            hoverFill: p.elev.swiftUIColor.opacity(0.7),
            cornerRadius: 6
        )
        .help("\(entry.name)\n路径：\(entry.path)\n大小：\(entry.isDirectory ? "目录" : FileManagerModel.formatByteCount(entry.fileSize))\n权限：\(entry.attributes.permissionsSymbolicString) (\(entry.attributes.permissionsOctalString))\n所属用户：\(entry.ownerGroupDisplay)\n修改时间：\(FileManagerModel.formatDate(entry.attributes.modificationDate))")
        .onTapGesture(count: 2) {
            if entry.isDirectory {
                Task { await model.navigateRemote(to: entry.path) }
            } else {
                onOpenFile(entry)
            }
        }
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                if isSelected {
                    model.selectedRemotePaths.remove(entry.path)
                } else {
                    model.selectedRemotePaths.insert(entry.path)
                }
            } else {
                model.selectedRemotePaths = [entry.path]
            }
        }
        .contextMenu {
            let batchTargets: [SFTPDirectoryEntry] = {
                if isSelected && model.selectedRemotePaths.count > 1 {
                    return model.filteredRemoteEntries.filter { model.selectedRemotePaths.contains($0.path) }
                }
                return [entry]
            }()

            if entry.isDirectory {
                Button("进入目录") {
                    Task { await model.navigateRemote(to: entry.path) }
                }
            } else {
                Button("在内置编辑器打开") {
                    onOpenFile(entry)
                }
            }
            Button(batchTargets.count > 1 ? "下载选中的 \(batchTargets.count) 项到本地..." : "下载到本地...") {
                guard let dest = FilePickerHelper.pickDownloadDirectory(initialURL: model.localCurrentURL) else { return }
                Task { await model.downloadEntries(batchTargets, to: dest) }
            }
            Divider()
            Button("重命名...") {
                renamingEntry = entry
            }
            Button("修改权限 (chmod)...") {
                chmodEntry = entry
            }
            Button(entry.isDirectory ? "复制目录路径" : "复制文件路径") {
                FileManagerModel.copyToPasteboard(entry.path)
            }
            Button("复制当前所在目录") {
                FileManagerModel.copyToPasteboard(model.remoteCurrentPath)
            }
            Divider()
            Button(batchTargets.count > 1 ? "删除选中的 \(batchTargets.count) 项..." : "删除...", role: .destructive) {
                entriesPendingDelete = batchTargets
            }
        }
    }

    private func iconName(for entry: SFTPDirectoryEntry) -> String {
        if entry.isSymlink {
            return entry.isDirectory ? "folder.badge.gearshape" : "link"
        }
        return entry.isDirectory ? "folder.fill" : "doc.text"
    }

    private func iconColor(for entry: SFTPDirectoryEntry, palette p: ThemePalette) -> Color {
        if entry.isSymlink {
            return p.info.swiftUIColor
        }
        return entry.isDirectory ? p.accent2.swiftUIColor : p.text2.swiftUIColor
    }
}
