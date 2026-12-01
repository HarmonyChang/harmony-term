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
    @State private var localUnlockMode: UnlockSheetMode?

    var body: some View {
        let p = themeManager.palette

        ZStack {
            Group {
                if let model = appState.fileManager(for: sessionID) {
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

            if appState.isScreenLocked {
                LockScreenOverlayView(appState: appState, themeManager: themeManager)
            }
        }
        .onAppear {
            appState.registerDualPaneWindow(sessionID: sessionID)
        }
        .onDisappear {
            appState.unregisterDualPaneWindow(sessionID: sessionID)
        }
        .sheet(item: $localUnlockMode) { mode in
            MasterPasswordSheetView(mode: mode, appState: appState, themeManager: themeManager)
        }
    }

    @ViewBuilder
    private func contentView(model: FileManagerModel, palette p: ThemePalette) -> some View {
        VStack(spacing: 10) {
            topToolbar(model: model, palette: p)

            HStack(spacing: 10) {
                localPane(model: model, palette: p)

                transferCenterRail(model: model, palette: p)

                remotePane(model: model, palette: p)
            }

            if !model.transferItems.isEmpty || model.activeConflictItem != nil {
                TransferQueueDrawerView(model: model, themeManager: themeManager, compact: false)
            }

            statusBar(model: model, palette: p)
        }
        .padding(12)
        .background(p.bg.swiftUIColor)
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
                title: "重命名远端项目",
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
            "确认删除选中的 \(entriesPendingDelete.count) 个远端项目？",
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
            Text("目录将递归删除（符号链接仅移除链接本身）。此操作不可撤销。")
        }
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
            .pointingHandCursor()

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
                Text("本地：\(model.localCurrentURL.path)")
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.head)

                Spacer()

                Button {
                    model.navigateLocalUp()
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .pointingHandCursor()
                .help("返回上级本地目录")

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
                .help("前往下载目录")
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

            ScrollView {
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
                        let selected = model.selectedLocalURLs.contains(entry.url)
                        HStack(spacing: 8) {
                            Image(systemName: entry.isDirectory ? "folder.fill" : (entry.isSymlink ? "link" : "doc.text"))
                                .font(.system(size: 12))
                                .foregroundStyle(entry.isDirectory ? p.accent2.swiftUIColor : p.text2.swiftUIColor)
                                .frame(width: 16)
                            Text(entry.name)
                                .font(themeManager.uiFont(sizeOffset: -1))
                                .foregroundStyle(p.text.swiftUIColor)
                                .lineLimit(1)
                            Spacer()
                            if !entry.isDirectory {
                                Text(FileManagerModel.formatByteCount(entry.fileSize))
                                    .font(themeManager.uiFont(sizeOffset: -2))
                                    .foregroundStyle(p.text2.swiftUIColor)
                            }
                            Text(FileManagerModel.formatDate(entry.modifiedAt))
                                .font(themeManager.uiFont(sizeOffset: -2))
                                .foregroundStyle(p.muted.swiftUIColor)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .interactiveRowHover(
                            isSelected: selected,
                            selectedFill: p.sel.swiftUIColor,
                            hoverFill: p.elev.swiftUIColor.opacity(0.7),
                            cornerRadius: 6
                        )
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
                    }
                }
            }
            .background(p.bg.swiftUIColor.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(10)
        .background(p.surface.swiftUIColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(p.border.swiftUIColor, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func transferCenterRail(model: FileManagerModel, palette p: ThemePalette) -> some View {
        VStack(spacing: 12) {
            Spacer()

            Button {
                let urls = Array(model.selectedLocalURLs)
                guard !urls.isEmpty else { return }
                Task { await model.uploadURLs(urls) }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.system(size: 18))
                    Text("上传")
                        .font(themeManager.uiFont(sizeOffset: -2))
                }
                .frame(width: 52, height: 48)
            }
            .buttonStyle(.borderedProminent)
            .tint(p.accent.swiftUIColor)
            .pointingHandCursor()
            .disabled(model.selectedLocalURLs.isEmpty || !model.isConnected)
            .help("上传左侧选中项目到当前远端目录")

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
                .frame(width: 52, height: 48)
            }
            .buttonStyle(.borderedProminent)
            .tint(p.accent2.swiftUIColor)
            .pointingHandCursor()
            .disabled(model.selectedRemotePaths.isEmpty || !model.isConnected)
            .help("下载右侧选中项目到当前本地目录")

            Spacer()
        }
        .frame(width: 60)
    }

    @ViewBuilder
    private func remotePane(model: FileManagerModel, palette p: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "server.rack")
                    .foregroundStyle(p.accent.swiftUIColor)
                Text("远端：\(model.remoteCurrentPath)")
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.head)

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

                Button {
                    isPresentingMkdir = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .pointingHandCursor()
                .help("新建远端目录")
            }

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
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .pointingHandCursor()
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
                        let selected = model.selectedRemotePaths.contains(entry.path)
                        HStack(spacing: 8) {
                            Image(systemName: entry.isSymlink ? "link" : (entry.isDirectory ? "folder.fill" : "doc.text"))
                                .font(.system(size: 12))
                                .foregroundStyle(entry.isSymlink ? p.info.swiftUIColor : (entry.isDirectory ? p.accent2.swiftUIColor : p.text2.swiftUIColor))
                                .frame(width: 16)
                            Text(entry.name)
                                .font(themeManager.uiFont(sizeOffset: -1))
                                .foregroundStyle(p.text.swiftUIColor)
                                .lineLimit(1)
                            Spacer()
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
                            isSelected: selected,
                            selectedFill: p.sel.swiftUIColor,
                            hoverFill: p.elev.swiftUIColor.opacity(0.7),
                            cornerRadius: 6
                        )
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
                            if !entry.isDirectory {
                                Button("在内置编辑器打开") {
                                    appState.openRemoteFileInEditor(sessionID: model.sessionID, remotePath: entry.path)
                                    NSApp.activate(ignoringOtherApps: true)
                                }
                            }
                            Button("下载到左侧当前目录") {
                                Task { await model.downloadEntries([entry], to: model.localCurrentURL) }
                            }
                            Button("重命名...") {
                                renamingEntry = entry
                            }
                            Button("修改权限 (chmod)...") {
                                chmodEntry = entry
                            }
                            Divider()
                            Button("删除...", role: .destructive) {
                                entriesPendingDelete = [entry]
                            }
                        }
                    }
                }
            }
            .background(p.bg.swiftUIColor.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(10)
        .background(p.surface.swiftUIColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isRemoteDropTargeted ? p.accent.swiftUIColor : p.border.swiftUIColor, lineWidth: isRemoteDropTargeted ? 2 : 1)
        )
        .onDrop(of: [UTType.fileURL], isTargeted: $isRemoteDropTargeted) { providers in
            Task {
                let urls = await DropURLDecoder.extractFileURLs(from: providers)
                if !urls.isEmpty {
                    await model.uploadURLs(urls)
                }
            }
            return true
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
