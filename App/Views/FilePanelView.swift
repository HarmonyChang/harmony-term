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
                    await model.uploadURLs(urls)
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
                confirmLabel: "重命名",
                inputText: entry.name,
                themeManager: themeManager
            ) { newName in
                Task { await model.renameRemote(entry: entry, newName: newName) }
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
            Text("目录将递归删除（符号链接仅移除链接本身，不会误删外部目录内容）。此操作不可撤销。")
        }
    }

    private var deleteConfirmationTitle: String {
        if entriesPendingDelete.count == 1, let first = entriesPendingDelete.first {
            return "确认删除「\(first.name)」？"
        }
        return "确认删除选中的 \(entriesPendingDelete.count) 个项目？"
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
            .help("跟随终端当前目录（OSC 7）")

            Button {
                let urls = FilePickerHelper.pickUploadURLs()
                guard !urls.isEmpty else { return }
                Task { await model.uploadURLs(urls) }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 12))
                    .foregroundStyle(p.text2.swiftUIColor)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
            .help("上传文件或文件夹...")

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
            .help("新建远端目录")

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
            .help("刷新")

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
            .help(dockEdge == .trailing ? "切换到底部停靠" : "切换到右侧停靠")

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
            .help("弹出双栏独立窗口")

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
            .help("关闭文件面板 (⌘⇧F)")
        }
    }

    @ViewBuilder
    private func breadcrumbsAndFilterBar(palette p: ThemePalette) -> some View {
        VStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    let crumbs = SFTPPath.breadcrumbs(for: model.remoteCurrentPath)
                    ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9))
                                .foregroundStyle(p.muted.swiftUIColor)
                        }
                        Button(crumb.name) {
                            Task { await model.navigateRemote(to: crumb.path) }
                        }
                        .buttonStyle(.plain)
                        .font(themeManager.uiFont(sizeOffset: -1, weight: crumb.path == model.remoteCurrentPath ? .semibold : .regular))
                        .foregroundStyle(crumb.path == model.remoteCurrentPath ? p.accent.swiftUIColor : p.text2.swiftUIColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 5)
                        .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
            }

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
        ScrollView {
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
                    remoteRow(entry: entry, palette: p)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(p.bg.swiftUIColor.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func remoteRow(entry: SFTPDirectoryEntry, palette p: ThemePalette) -> some View {
        let isSelected = model.selectedRemotePaths.contains(entry.path)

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

                if let target = entry.symlinkTarget {
                    Text("→ \(target)")
                        .font(themeManager.uiFont(sizeOffset: -2))
                        .foregroundStyle(p.info.swiftUIColor)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if !entry.isDirectory {
                Text(FileManagerModel.formatByteCount(entry.fileSize))
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.text2.swiftUIColor)
            }

            Text(entry.attributes.permissionsOctalString)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(p.muted.swiftUIColor)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .interactiveRowHover(
            isSelected: isSelected,
            selectedFill: p.sel.swiftUIColor,
            hoverFill: p.elev.swiftUIColor.opacity(0.7),
            cornerRadius: 6
        )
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
            Button("复制路径") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.path, forType: .string)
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
