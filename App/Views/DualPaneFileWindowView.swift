import HarmonyTermCore
import SwiftUI
import UniformTypeIdentifiers

/// 样式 B：独立双栏 SFTP 文件管理窗口（左本地、右远端，复用同一 FileManagerModel 与 ControlMaster 会话）。
struct DualPaneFileWindowView: View {
    let sessionID: UUID
    let appState: AppState
    let themeManager: ThemeManager

    @State private var isRemoteDropTargeted = false
    @State private var isPresentingMkdir = false
    @State private var renamingEntry: SFTPDirectoryEntry?
    @State private var chmodEntry: SFTPDirectoryEntry?
    @State private var entriesPendingDelete: [SFTPDirectoryEntry] = []
    @State private var pendingUploadURLs: [URL]?
    @State private var localUnlockMode: UnlockSheetMode?
    @State private var tooltipController = FloatingTooltipController()
    @State private var localColumnState = FileListColumnState()
    @State private var remoteColumnState = FileListColumnState()

    var body: some View {
        let p = themeManager.palette

        ZStack {
            Group {
                if let model = appState.existingFileManager(for: sessionID) {
                    contentView(model: model, palette: p)
                        .task(id: "\(model.sessionID.uuidString)-\(appState.isVaultUnlocked)-\(appState.isScreenLocked)") {
                            if !appState.isScreenLocked,
                               (!appState.isVaultInitialized || appState.isVaultUnlocked) {
                                await model.connectIfNeeded()
                            }
                        }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "externaldrive.badge.xmark")
                            .font(.system(size: 32))
                            .foregroundStyle(p.muted.swiftUIColor)
                        Text("找不到对应的 SSH 会话")
                            .font(themeManager.uiFont(sizeOffset: 2, weight: .semibold))
                            .foregroundStyle(p.text.swiftUIColor)
                        Text("请先在主窗口打开对应 SSH 连接，再弹出文件管理窗口。")
                            .font(themeManager.uiFont(sizeOffset: -1))
                            .foregroundStyle(p.text2.swiftUIColor)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(p.bg.swiftUIColor)
                }
            }
            .disabled(appState.isScreenLocked)
            .allowsHitTesting(!appState.isScreenLocked)

            if appState.isScreenLocked {
                LockScreenOverlayView(appState: appState, themeManager: themeManager) {
                    localUnlockMode = .recover
                }
            }
        }
        .floatingTooltipHost(controller: tooltipController, palette: p)
        .onAppear {
            appState.registerDualPaneWindow(sessionID: sessionID)
        }
        .onDisappear {
            appState.unregisterDualPaneWindow(sessionID: sessionID)
        }
        .onChange(of: appState.isScreenLocked) { _, locked in
            if locked {
                isPresentingMkdir = false
                renamingEntry = nil
                chmodEntry = nil
                entriesPendingDelete = []
                pendingUploadURLs = nil
                if localUnlockMode != .recover {
                    localUnlockMode = nil
                }
            }
        }
        .sheet(item: $localUnlockMode) { mode in
            MasterPasswordSheetView(mode: mode, appState: appState, themeManager: themeManager)
        }
    }

    @ViewBuilder
    private func contentView(model: FileManagerModel, palette p: ThemePalette) -> some View {
        VStack(spacing: 10) {
            topToolbar(model: model, palette: p)

            GeometryReader { panesGeo in
                let fixedCenter: CGFloat = 72 + 8 + 8
                let usableWidth = max(480, panesGeo.size.width - fixedCenter)
                let minPane: CGFloat = 240
                let minRatio = min(0.45, minPane / usableWidth)
                let ratio = min(max(minRatio, appState.dualPaneSplitRatio), 1 - minRatio)
                let leftWidth = usableWidth * ratio
                let rightWidth = usableWidth - leftWidth

                HStack(spacing: 0) {
                    localPane(model: model, palette: p)
                        .frame(width: leftWidth)
                        .frame(maxHeight: .infinity)

                    SplitDragHandle(
                        axis: .horizontal,
                        palette: p,
                        onDragStart: { leftWidth },
                        onDragChange: { start, delta in
                            appState.updateDualPaneSplitRatio((start + delta) / usableWidth)
                        },
                        onReset: {
                            appState.resetDualPaneSplitRatio()
                        }
                    )

                    transferCenterRail(model: model, palette: p)

                    Spacer()
                        .frame(width: 8)

                    remotePane(model: model, palette: p)
                        .frame(width: rightWidth)
                        .frame(maxHeight: .infinity)
                }
            }

            if !model.transferItems.isEmpty || model.activeConflictItem != nil {
                TransferQueueDrawerView(model: model, themeManager: themeManager, compact: false)
            }

            statusBar(model: model, palette: p)
        }
        .padding(12)
        .background(p.bg.swiftUIColor)
        .sheet(isPresented: Binding(
            get: { !appState.isScreenLocked && isPresentingMkdir },
            set: { isPresentingMkdir = $0 }
        )) {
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
        .sheet(item: Binding(
            get: { appState.isScreenLocked ? nil : renamingEntry },
            set: { renamingEntry = $0 }
        )) { entry in
            RemoteNamePromptSheet(
                title: "重命名远端项目",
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
        .sheet(item: Binding(
            get: { appState.isScreenLocked ? nil : chmodEntry },
            set: { chmodEntry = $0 }
        )) { entry in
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
                get: { !appState.isScreenLocked && !entriesPendingDelete.isEmpty },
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
            Text(deleteConfirmationMessage(model: model))
        }
        .alert(
            "确认上传到远端目录？",
            isPresented: Binding(
                get: { !appState.isScreenLocked && !(pendingUploadURLs ?? []).isEmpty },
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
            Text(uploadConfirmationMessage(for: urls, model: model))
        }
    }

    private var deleteConfirmationTitle: String {
        if entriesPendingDelete.count == 1, let first = entriesPendingDelete.first {
            return "确认删除「\(first.name)」？"
        }
        return "确认删除选中的 \(entriesPendingDelete.count) 个远端项目？"
    }

    private func deleteConfirmationMessage(model: FileManagerModel) -> String {
        let names = FileManagerModel.summarizeItemNames(entriesPendingDelete.map(\.name))
        var lines = [
            "将删除：\(names)",
            "所在目录：\(model.remoteCurrentPath)",
            "目录将递归删除（符号链接仅移除链接本身）。此操作不可撤销。",
        ]
        if entriesPendingDelete.contains(where: { FileManagerModel.isSensitiveRemotePath($0.path) })
            || FileManagerModel.isSensitiveRemotePath(model.remoteCurrentPath) {
            lines.append("警告：目标涉及系统敏感目录，请务必再次确认。")
        }
        return lines.joined(separator: "\n")
    }

    private func uploadConfirmationMessage(for urls: [URL], model: FileManagerModel) -> String {
        let names = FileManagerModel.summarizeItemNames(urls.map(\.lastPathComponent))
        var lines = [
            "待上传：\(names)（共 \(urls.count) 项）",
            "目标远端目录：\(model.remoteCurrentPath)",
        ]
        let existingNames = Set(model.remoteEntries.map(\.name))
        let conflicts = urls.map(\.lastPathComponent).filter { existingNames.contains($0) }
        if !conflicts.isEmpty {
            lines.append("提示：远端已存在同名项目（\(FileManagerModel.summarizeItemNames(conflicts))），将按当前冲突策略「\(model.conflictPolicy.displayName)」处理。")
        }
        if FileManagerModel.isSensitiveRemotePath(model.remoteCurrentPath) {
            lines.append("注意：目标位于系统敏感目录，请确认写入权限与影响。")
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func topToolbar(model: FileManagerModel, palette p: ThemePalette) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(model.isConnected ? p.success.swiftUIColor : p.warning.swiftUIColor)
                .frame(width: 8, height: 8)

            Text("双栏文件管理 · \(model.sessionTitle)")
                .font(themeManager.uiFont(sizeOffset: 2, weight: .semibold))
                .foregroundStyle(p.text.swiftUIColor)

            if model.isRemoteLoading {
                ProgressView()
                    .controlSize(.small)
            }

            Spacer()

            Toggle("跟随终端目录", isOn: Binding(
                get: { model.followTerminalDirectory },
                set: { model.followTerminalDirectory = $0 }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(themeManager.uiFont(sizeOffset: -1))
            .foregroundStyle(p.text2.swiftUIColor)

            Button {
                model.refreshLocal()
                Task { await model.refreshRemote() }
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .pointingHandCursor()
        }
    }

    @ViewBuilder
    private func localPane(model: FileManagerModel, palette p: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "laptopcomputer")
                    .foregroundStyle(p.info.swiftUIColor)
                Text("本地文件")
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)

                Spacer()

                Button {
                    model.navigateLocalUp()
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .pointingHandCursor()
                .disabled(model.localCurrentURL.path == "/")
                .quickTooltip("返回上级本地目录")

                Button {
                    let fm = FileManager.default
                    let downloads = fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
                    model.navigateLocal(to: fm.fileExists(atPath: downloads.path) ? downloads : fm.homeDirectoryForCurrentUser)
                } label: {
                    Image(systemName: "house")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .pointingHandCursor()
                .quickTooltip("前往下载目录")

                Button {
                    localColumnState.forceShowAllColumns.toggle()
                } label: {
                    Image(systemName: localColumnState.forceShowAllColumns ? "tablecells.fill" : "tablecells")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .pointingHandCursor()
                .quickTooltip(localColumnState.forceShowAllColumns ? "恢复按宽度自动隐藏列" : "展开全部文件信息列")
            }

            DirectoryPathBarView(
                currentPath: model.localCurrentURL.path,
                placeholder: "输入本地目录路径后回车（支持 ~ 与相对路径）",
                breadcrumbs: SFTPPath.breadcrumbs(for: model.localCurrentURL.path),
                themeManager: themeManager,
                onNavigate: { path in
                    model.navigateLocal(toPath: path)
                },
                onCopyPath: { path in
                    FileManagerModel.copyToPasteboard(path)
                }
            )

            if let localErr = model.localErrorMessage {
                Text(localErr)
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.error.swiftUIColor)
                    .lineLimit(2)
            }

            filterBar(
                text: Binding(
                    get: { model.localFilterText },
                    set: { model.localFilterText = $0 }
                ),
                placeholder: "过滤本地文件...",
                sortField: Binding(
                    get: { model.localSortField },
                    set: { model.localSortField = $0 }
                ),
                sortAscending: Binding(
                    get: { model.localSortAscending },
                    set: { model.localSortAscending = $0 }
                ),
                palette: p
            )

            GeometryReader { listGeo in
                let availableWidth = max(210, listGeo.size.width)
                let visible = localColumnState.visibleColumns(for: availableWidth)
                let rowWidth = localColumnState.rowContentWidth(availableWidth: availableWidth, visible: visible)
                let nameWidth = localColumnState.nameColumnWidth(rowWidth: rowWidth, visible: visible)

                ScrollView(.horizontal, showsIndicators: rowWidth > availableWidth + 1) {
                    VStack(spacing: 0) {
                        FileColumnHeaderBar(
                            columnState: $localColumnState,
                            sortField: Binding(
                                get: { model.localSortField },
                                set: { model.localSortField = $0 }
                            ),
                            sortAscending: Binding(
                                get: { model.localSortAscending },
                                set: { model.localSortAscending = $0 }
                            ),
                            nameWidth: nameWidth,
                            visible: visible,
                            themeManager: themeManager
                        )

                        ScrollView(.vertical) {
                            LazyVStack(spacing: 2) {
                                if model.localCurrentURL.path != "/" {
                                    Button {
                                        model.navigateLocalUp()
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

                                ForEach(model.filteredLocalEntries) { entry in
                                    localEntryRow(
                                        entry: entry,
                                        model: model,
                                        nameWidth: nameWidth,
                                        visible: visible,
                                        palette: p
                                    )
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contextMenu {
                            Button("复制当前目录路径") {
                                FileManagerModel.copyToPasteboard(model.localCurrentURL.path)
                            }
                            Button("刷新") {
                                model.refreshLocal()
                            }
                        }
                    }
                    .frame(width: rowWidth, height: listGeo.size.height)
                }
            }
            .background(p.bg.swiftUIColor.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(10)
        .background(p.surface.swiftUIColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(p.border.swiftUIColor, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func localEntryRow(
        entry: LocalFileEntry,
        model: FileManagerModel,
        nameWidth: CGFloat,
        visible: FileVisibleColumns,
        palette p: ThemePalette
    ) -> some View {
        let selected = model.selectedLocalURLs.contains(entry.url)
        let hasMetadata = visible.showSize || visible.showPermissions || visible.showOwner || visible.showModified

        HStack(spacing: 8) {
            Image(systemName: entry.isDirectory ? "folder.fill" : (entry.isSymlink ? "link" : "doc.text"))
                .font(.system(size: 12))
                .foregroundStyle(entry.isDirectory ? p.accent2.swiftUIColor : p.text2.swiftUIColor)
                .frame(width: 16)

            Text(entry.name)
                .font(themeManager.uiFont(sizeOffset: -1))
                .foregroundStyle(p.text.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: nameWidth, alignment: .leading)

            if hasMetadata {
                FileRowMetadataView(
                    isDirectory: entry.isDirectory,
                    sizeText: FileManagerModel.formatByteCount(entry.fileSize),
                    permissionsText: entry.permissionsOctal,
                    ownerText: entry.ownerGroupDisplay,
                    modifiedText: FileManagerModel.formatDate(entry.modifiedAt),
                    columnState: localColumnState,
                    visible: visible,
                    themeManager: themeManager
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .interactiveRowHover(
            isSelected: selected,
            selectedFill: p.sel.swiftUIColor,
            hoverFill: p.elev.swiftUIColor.opacity(0.7),
            cornerRadius: 6
        )
        .help("\(entry.name)\n路径：\(entry.url.path)\n大小：\(entry.isDirectory ? "目录" : FileManagerModel.formatByteCount(entry.fileSize))\n权限：\(entry.permissionsOctal)\n所属用户：\(entry.ownerGroupDisplay)\n修改时间：\(FileManagerModel.formatDate(entry.modifiedAt))")
        .onTapGesture(count: 2) {
            if entry.isDirectory {
                model.navigateLocal(to: entry.url)
            }
        }
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                if selected {
                    model.selectedLocalURLs.remove(entry.url)
                } else {
                    model.selectedLocalURLs.insert(entry.url)
                }
            } else {
                model.selectedLocalURLs = [entry.url]
            }
        }
        .contextMenu {
            let batchURLs: [URL] = {
                if selected && model.selectedLocalURLs.count > 1 {
                    return model.filteredLocalEntries
                        .filter { model.selectedLocalURLs.contains($0.url) }
                        .map(\.url)
                }
                return [entry.url]
            }()

            if entry.isDirectory {
                Button("进入目录") {
                    model.navigateLocal(to: entry.url)
                }
            }
            Button(batchURLs.count > 1 ? "上传选中的 \(batchURLs.count) 项到远端..." : "上传到右侧当前目录...") {
                pendingUploadURLs = batchURLs
            }
            .disabled(!model.isConnected)
            Divider()
            Button(entry.isDirectory ? "复制目录路径" : "复制文件路径") {
                FileManagerModel.copyToPasteboard(entry.url.path)
            }
            Button("复制当前所在目录") {
                FileManagerModel.copyToPasteboard(model.localCurrentURL.path)
            }
            Button("在 Finder 中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
        }
    }

    @ViewBuilder
    private func transferCenterRail(model: FileManagerModel, palette p: ThemePalette) -> some View {
        VStack(spacing: 12) {
            Spacer()

            Button {
                let urls = Array(model.selectedLocalURLs)
                guard !urls.isEmpty else { return }
                pendingUploadURLs = urls
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.system(size: 18))
                    Text("上传")
                        .font(themeManager.uiFont(sizeOffset: -2))
                }
                .frame(width: 44, height: 42)
            }
            .buttonStyle(HTPrimaryButtonStyle(palette: p, compact: true))
            .disabled(model.selectedLocalURLs.isEmpty || !model.isConnected)
            .accessibilityLabel("上传左侧选中项目到当前远端目录")
            .quickTooltip("上传左侧选中项目到当前远端目录")

            Button {
                let selectedEntries = model.filteredRemoteEntries.filter { model.selectedRemotePaths.contains($0.path) }
                guard !selectedEntries.isEmpty else { return }
                Task { await model.downloadEntries(selectedEntries, to: model.localCurrentURL) }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "arrow.left.circle.fill")
                        .font(.system(size: 18))
                    Text("下载")
                        .font(themeManager.uiFont(sizeOffset: -2))
                }
                .frame(width: 44, height: 42)
            }
            .buttonStyle(HTPrimaryButtonStyle(palette: p, compact: true))
            .disabled(model.selectedRemotePaths.isEmpty || !model.isConnected)
            .accessibilityLabel("下载右侧选中项目到当前本地目录")
            .quickTooltip("下载右侧选中项目到当前本地目录")

            Spacer()
        }
        .frame(width: 72)
    }

    @ViewBuilder
    private func remotePane(model: FileManagerModel, palette p: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "server.rack")
                    .foregroundStyle(p.accent.swiftUIColor)
                Text("远端文件")
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)

                Spacer()

                Button {
                    Task { await model.navigateRemoteUp() }
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .pointingHandCursor()
                .disabled(model.remoteCurrentPath == "/")
                .quickTooltip("返回上级远端目录")

                Button {
                    isPresentingMkdir = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .pointingHandCursor()
                .quickTooltip("新建远端目录")

                Button {
                    remoteColumnState.forceShowAllColumns.toggle()
                } label: {
                    Image(systemName: remoteColumnState.forceShowAllColumns ? "tablecells.fill" : "tablecells")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .pointingHandCursor()
                .quickTooltip(remoteColumnState.forceShowAllColumns ? "恢复按宽度自动隐藏列" : "展开全部文件信息列")
            }

            DirectoryPathBarView(
                currentPath: model.remoteCurrentPath,
                placeholder: "输入远端目录路径后回车（支持 ~ 与相对路径）",
                breadcrumbs: SFTPPath.breadcrumbs(for: model.remoteCurrentPath),
                themeManager: themeManager,
                onNavigate: { path in
                    Task { await model.navigateRemote(to: path) }
                },
                onCopyPath: { path in
                    FileManagerModel.copyToPasteboard(path)
                }
            )

            if appState.isVaultInitialized && !appState.isVaultUnlocked && !appState.isScreenLocked {
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(p.warning.swiftUIColor)
                    Text("全局密码锁尚未解锁，解锁后将自动连接远端 SFTP")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.text.swiftUIColor)
                    Spacer()
                    Button("解锁软件...") {
                        localUnlockMode = .unlock
                    }
                    .buttonStyle(HTPrimaryButtonStyle(palette: p, compact: true))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(p.elev.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(p.warning.swiftUIColor.opacity(0.45), lineWidth: 1)
                )
            }

            if let err = model.remoteErrorMessage {
                Text(err)
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.error.swiftUIColor)
                    .lineLimit(2)
            }

            filterBar(
                text: Binding(
                    get: { model.remoteFilterText },
                    set: { model.remoteFilterText = $0 }
                ),
                placeholder: "过滤远端文件...",
                sortField: Binding(
                    get: { model.remoteSortField },
                    set: { model.remoteSortField = $0 }
                ),
                sortAscending: Binding(
                    get: { model.remoteSortAscending },
                    set: { model.remoteSortAscending = $0 }
                ),
                palette: p
            )

            GeometryReader { listGeo in
                let availableWidth = max(210, listGeo.size.width)
                let visible = remoteColumnState.visibleColumns(for: availableWidth)
                let rowWidth = remoteColumnState.rowContentWidth(availableWidth: availableWidth, visible: visible)
                let nameWidth = remoteColumnState.nameColumnWidth(rowWidth: rowWidth, visible: visible)

                ScrollView(.horizontal, showsIndicators: rowWidth > availableWidth + 1) {
                    VStack(spacing: 0) {
                        FileColumnHeaderBar(
                            columnState: $remoteColumnState,
                            sortField: Binding(
                                get: { model.remoteSortField },
                                set: { model.remoteSortField = $0 }
                            ),
                            sortAscending: Binding(
                                get: { model.remoteSortAscending },
                                set: { model.remoteSortAscending = $0 }
                            ),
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
                                    remoteEntryRow(
                                        entry: entry,
                                        model: model,
                                        nameWidth: nameWidth,
                                        visible: visible,
                                        palette: p
                                    )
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
            .background(p.bg.swiftUIColor.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(10)
        .background(p.surface.swiftUIColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isRemoteDropTargeted ? p.accent.swiftUIColor : p.border.swiftUIColor, lineWidth: isRemoteDropTargeted ? 2 : 1)
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $isRemoteDropTargeted) { providers in
            guard !appState.isScreenLocked else { return false }
            Task {
                let urls = await DropURLDecoder.extractFileURLs(from: providers)
                if !appState.isScreenLocked, !urls.isEmpty {
                    pendingUploadURLs = urls
                }
            }
            return true
        }
    }

    @ViewBuilder
    private func remoteEntryRow(
        entry: SFTPDirectoryEntry,
        model: FileManagerModel,
        nameWidth: CGFloat,
        visible: FileVisibleColumns,
        palette p: ThemePalette
    ) -> some View {
        let selected = model.selectedRemotePaths.contains(entry.path)
        let hasMetadata = visible.showSize || visible.showPermissions || visible.showOwner || visible.showModified
        let permissionsText = visible.useSymbolicPermissions
            ? entry.attributes.permissionsSymbolicString
            : entry.attributes.permissionsOctalString

        HStack(spacing: 8) {
            Image(systemName: entry.isSymlink ? "link" : (entry.isDirectory ? "folder.fill" : "doc.text"))
                .font(.system(size: 12))
                .foregroundStyle(entry.isSymlink ? p.info.swiftUIColor : (entry.isDirectory ? p.accent2.swiftUIColor : p.text2.swiftUIColor))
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
                    columnState: remoteColumnState,
                    visible: visible,
                    themeManager: themeManager
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .interactiveRowHover(
            isSelected: selected,
            selectedFill: p.sel.swiftUIColor,
            hoverFill: p.elev.swiftUIColor.opacity(0.7),
            cornerRadius: 6
        )
        .help("\(entry.name)\n路径：\(entry.path)\n大小：\(entry.isDirectory ? "目录" : FileManagerModel.formatByteCount(entry.fileSize))\n权限：\(entry.attributes.permissionsSymbolicString) (\(entry.attributes.permissionsOctalString))\n所属用户：\(entry.ownerGroupDisplay)\n修改时间：\(FileManagerModel.formatDate(entry.attributes.modificationDate))")
        .onTapGesture(count: 2) {
            if entry.isDirectory {
                Task { await model.navigateRemote(to: entry.path) }
            } else {
                appState.openRemoteFileInEditor(sessionID: model.sessionID, remotePath: entry.path)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        .onTapGesture {
            if NSEvent.modifierFlags.contains(.command) {
                if selected {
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
                if selected && model.selectedRemotePaths.count > 1 {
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
                    appState.openRemoteFileInEditor(sessionID: model.sessionID, remotePath: entry.path)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            Button(batchTargets.count > 1 ? "下载选中的 \(batchTargets.count) 项到本地" : "下载到左侧当前目录") {
                Task { await model.downloadEntries(batchTargets, to: model.localCurrentURL) }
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

    @ViewBuilder
    private func filterBar(
        text: Binding<String>,
        placeholder: String,
        sortField: Binding<FileSortField>,
        sortAscending: Binding<Bool>,
        palette p: ThemePalette
    ) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(p.muted.swiftUIColor)
                TextField(placeholder, text: text)
                    .textFieldStyle(.plain)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.text.swiftUIColor)
                if !text.wrappedValue.isEmpty {
                    Button {
                        text.wrappedValue = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(p.muted.swiftUIColor)
                            .padding(2)
                    }
                    .buttonStyle(.plain)
                    .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 999)
                    .accessibilityLabel("清除过滤")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Menu {
                ForEach(FileSortField.allCases, id: \.self) { field in
                    Button {
                        if sortField.wrappedValue == field {
                            sortAscending.wrappedValue.toggle()
                        } else {
                            sortField.wrappedValue = field
                            sortAscending.wrappedValue = true
                        }
                    } label: {
                        if sortField.wrappedValue == field {
                            Label(field.displayName, systemImage: sortAscending.wrappedValue ? "arrow.up" : "arrow.down")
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
            .accessibilityLabel("排序方式")
            .help("排序方式")
        }
    }

    @ViewBuilder
    private func statusBar(model: FileManagerModel, palette p: ThemePalette) -> some View {
        HStack(spacing: 14) {
            Text("本地 \(model.filteredLocalEntries.count) 项（已选 \(model.selectedLocalURLs.count)）")
                .font(themeManager.uiFont(sizeOffset: -2))
                .foregroundStyle(p.text2.swiftUIColor)

            Text("远端 \(model.filteredRemoteEntries.count) 项（已选 \(model.selectedRemotePaths.count)）")
                .font(themeManager.uiFont(sizeOffset: -2))
                .foregroundStyle(p.text2.swiftUIColor)

            Spacer()

            if let vfs = model.statVFS, vfs.totalBytes > 0 {
                Text("远端磁盘可用：\(FileManagerModel.formatByteCount(vfs.availableBytes)) / \(FileManagerModel.formatByteCount(vfs.totalBytes))")
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.accent.swiftUIColor)
            }
        }
        .padding(.horizontal, 6)
    }
}
