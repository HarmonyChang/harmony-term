import HarmonyTermCore
import SwiftUI

/// 主窗口布局：左侧浮动玻璃侧栏 + 顶部胶囊标签栏 + 终端区域 + 状态栏。
struct MainWindowView: View {
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let p = themeManager.palette

        ZStack {
            HStack(spacing: 8) {
                SidebarView(appState: appState, themeManager: themeManager)
                    .padding(.vertical, 8)
                    .padding(.leading, 8)

                VStack(spacing: 0) {
                    tabToolbar(palette: p)

                    if let errorMsg = appState.lastErrorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(p.error.swiftUIColor)
                            Text(errorMsg)
                                .font(themeManager.uiFont(sizeOffset: -1))
                                .foregroundStyle(p.text.swiftUIColor)
                                .lineLimit(2)
                            Spacer()
                            Button {
                                appState.lastErrorMessage = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(p.muted.swiftUIColor)
                                    .padding(4)
                            }
                            .buttonStyle(.plain)
                            .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 5)
                            .help("关闭错误提示")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(p.elev.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(p.error.swiftUIColor.opacity(0.45), lineWidth: 1)
                        )
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                    }

                    workspaceStage(palette: p)
                        .padding(.horizontal, 8)

                    statusBar(palette: p)
                }
            }

            if appState.isPresentingCommandPalette && !appState.isScreenLocked {
                CommandPaletteView(appState: appState, themeManager: themeManager)
            }

            if appState.isScreenLocked {
                LockScreenOverlayView(appState: appState, themeManager: themeManager)
            }
        }
        .background(p.bg.swiftUIColor.ignoresSafeArea())
        .onAppear {
            themeManager.attachToApplicationIfNeeded()
        }
        .sheet(isPresented: $appState.isPresentingNewSessionSheet) {
            SessionEditorSheet(
                existingSession: nil,
                defaultKeepAlive: themeManager.settings.defaultKeepAlive,
                appState: appState,
                themeManager: themeManager
            ) { created, creds, modifyCreds in
                appState.saveSession(created, credentials: creds, shouldModifyCredentials: modifyCreds)
            }
        }
        .sheet(item: $appState.editingSession) { session in
            SessionEditorSheet(
                existingSession: session,
                defaultKeepAlive: themeManager.settings.defaultKeepAlive,
                appState: appState,
                themeManager: themeManager
            ) { updated, creds, modifyCreds in
                appState.saveSession(updated, credentials: creds, shouldModifyCredentials: modifyCreds)
            }
        }
        .sheet(item: $appState.portForwardingSession) { session in
            PortForwardingSheetView(session: session, appState: appState, themeManager: themeManager)
        }
        .sheet(isPresented: $appState.isPresentingAboutSheet) {
            AboutUpdateView(themeManager: themeManager, appState: appState, showCloseButton: true)
        }
        .alert(
            "连接配置已修改",
            isPresented: Binding(
                get: { appState.pendingSessionReconnectPrompt != nil },
                set: { if !$0 { appState.pendingSessionReconnectPrompt = nil } }
            ),
            presenting: appState.pendingSessionReconnectPrompt
        ) { session in
            Button("断开并立即重连") {
                appState.reconnectSessionAfterEdit(session)
            }
            Button("保持当前连接", role: .cancel) {
                appState.pendingSessionReconnectPrompt = nil
                appState.requestFocusActiveTerminal()
            }
        } message: { session in
            Text("「\(session.name)」的连接参数或认证配置已更新，是否断开当前已打开的连接并用新配置重连？")
        }
        .onChange(of: appState.isPresentingCommandPalette) { _, isPresented in
            if !isPresented {
                appState.requestFocusActiveTerminal()
            }
        }
        .onChange(of: appState.isScreenLocked) { _, locked in
            if !locked {
                appState.requestFocusActiveTerminal()
            }
        }
        .sheet(isPresented: $appState.isPresentingImportSheet) {
            ImportSessionsSheet(
                existingSessions: appState.sessions,
                themeManager: themeManager
            ) { imported in
                appState.importSessions(imported)
            }
        }
        .sheet(item: $appState.unlockSheetMode) { mode in
            MasterPasswordSheetView(mode: mode, appState: appState, themeManager: themeManager)
        }
        .sheet(item: activePromptBinding) { item in
            AuthPromptSheet(prompt: item.prompt, themeManager: themeManager) { answer in
                appState.answerActivePrompt(answer, promptID: item.id)
            }
            .id(item.id)
        }
        .confirmationDialog(
            "是否保存对「\(appState.editorTabPendingClose?.fileName ?? "")」的更改？",
            isPresented: Binding(
                get: { appState.editorTabPendingClose != nil },
                set: { if !$0 { appState.editorTabPendingClose = nil } }
            ),
            titleVisibility: .visible,
            presenting: appState.editorTabPendingClose
        ) { tab in
            Button("保存并关闭") {
                Task {
                    if await tab.save() {
                        appState.forceCloseEditorTab(id: tab.id)
                    }
                }
            }
            Button("放弃更改", role: .destructive) {
                appState.forceCloseEditorTab(id: tab.id)
            }
            Button("取消", role: .cancel) {
                appState.editorTabPendingClose = nil
            }
        } message: { _ in
            Text("如果不保存，自上次保存以来的修改将会丢失。")
        }
        .alert(
            "确认关闭「\(appState.terminalTabPendingClose?.title ?? "")」？",
            isPresented: Binding(
                get: { appState.terminalTabPendingClose != nil },
                set: { if !$0 { appState.terminalTabPendingClose = nil } }
            ),
            presenting: appState.terminalTabPendingClose
        ) { tab in
            Button("关闭标签", role: .destructive) {
                appState.terminalTabPendingClose = nil
                appState.closeTab(id: tab.id)
            }
            Button("取消", role: .cancel) {
                appState.terminalTabPendingClose = nil
                appState.requestFocusActiveTerminal()
            }
        } message: { tab in
            Text(terminalCloseConfirmationMessage(for: tab))
        }
        .sheet(item: $appState.terminalTabPendingRename) { tab in
            TerminalTabRenameSheet(
                tab: tab,
                themeManager: themeManager,
                onConfirm: { newTitle in
                    appState.renameTerminalTab(id: tab.id, customTitle: newTitle)
                },
                onCancel: {
                    appState.requestFocusActiveTerminal()
                }
            )
        }
    }

    private func terminalCloseConfirmationMessage(for tab: TerminalTabModel) -> String {
        let base = tab.session.protocolType == .ssh ? "将终止该 SSH 标签连接。" : "将终止该本地终端进程。"
        if tab.splitPane != nil {
            return "\(base)当前包含分屏窗格，也会一并关闭。"
        }
        return base
    }

    private var activePromptBinding: Binding<AppState.PendingPromptItem?> {
        Binding(
            get: { appState.isScreenLocked ? nil : appState.activeInteractivePrompt },
            set: { newValue in
                if newValue == nil,
                   !appState.isScreenLocked,
                   let active = appState.activeInteractivePrompt {
                    appState.answerActivePrompt(AskpassInteractiveAnswer(approved: false), promptID: active.id)
                }
            }
        )
    }

    @ViewBuilder
    private func tabToolbar(palette p: ThemePalette) -> some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(appState.tabs) { tab in
                        TabCapsuleItem(
                            tab: tab,
                            isActive: tab.id == appState.activeTabID && appState.activeEditorTabID == nil,
                            themeManager: themeManager,
                            onSelect: { appState.selectTerminalTab(id: tab.id) },
                            onRename: { appState.terminalTabPendingRename = tab },
                            onResetTitle: { appState.renameTerminalTab(id: tab.id, customTitle: nil) },
                            onClose: { appState.requestCloseTerminalTab(id: tab.id) }
                        )
                    }

                    ForEach(appState.editorTabs) { editorTab in
                        EditorTabCapsuleItem(
                            tab: editorTab,
                            isActive: editorTab.id == appState.activeEditorTabID,
                            themeManager: themeManager,
                            onSelect: { appState.selectEditorTab(id: editorTab.id) },
                            onClose: { appState.requestCloseEditorTab(id: editorTab.id) }
                        )
                    }

                    Button {
                        appState.openQuickLocalShell()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(p.text2.swiftUIColor)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                    .help("新建本地终端 (⌘T)")
                }
            }

            Spacer(minLength: 8)

            let sshSessionID: UUID? = appState.activeEditorTab?.sessionID
                ?? (appState.activeTab?.session.protocolType == .ssh ? appState.activeTab?.session.id : nil)

            if appState.activeEditorTab != nil || appState.activeTab != nil {
                HStack(spacing: 2) {
                    if let activeEditor = appState.activeEditorTab {
                        Button {
                            Task { await activeEditor.save() }
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 12))
                                .foregroundStyle(activeEditor.isDirty ? p.accent.swiftUIColor : p.text2.swiftUIColor)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                        .disabled(!activeEditor.isDirty || activeEditor.isSaving)
                        .help("保存到服务器 (⌘S)")

                        Button {
                            appState.showFindInActiveTerminal()
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 12))
                                .foregroundStyle(p.text2.swiftUIColor)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                        .help("在编辑器中查找 (⌘F)")
                    } else if let activeTab = appState.activeTab {
                        Button {
                            appState.reconnectTab(id: activeTab.id)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12))
                                .foregroundStyle(p.text2.swiftUIColor)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                        .help("重新连接")

                        Button {
                            appState.clearActiveTerminal()
                        } label: {
                            Image(systemName: "clear")
                                .font(.system(size: 12))
                                .foregroundStyle(p.text2.swiftUIColor)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                        .help("清屏")

                        Button {
                            appState.showFindInActiveTerminal()
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 12))
                                .foregroundStyle(p.text2.swiftUIColor)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                        .help("终端内查找 (⌘F)")

                        Menu {
                            Button("左右分屏 (⌘D)") {
                                appState.splitActiveTab(axis: .horizontal)
                            }
                            Button("上下分屏 (⌘⇧D)") {
                                appState.splitActiveTab(axis: .vertical)
                            }
                            if activeTab.splitPane != nil {
                                Divider()
                                Button("关闭分屏 (⌘⇧W)") {
                                    appState.closeActiveSplitPane()
                                }
                            }
                        } label: {
                            Image(systemName: activeTab.splitPane == nil ? "rectangle.split.2x1" : "rectangle.split.2x1.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(activeTab.splitPane == nil ? p.text2.swiftUIColor : p.accent.swiftUIColor)
                                .frame(width: 28, height: 28)
                        }
                        .menuStyle(.borderlessButton)
                        .focusable(false)
                        .fixedSize()
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                        .help("终端分屏")

                        Button {
                            appState.isPresentingQuickCommands.toggle()
                        } label: {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(p.text2.swiftUIColor)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                        .help("快捷命令")
                        .popover(isPresented: $appState.isPresentingQuickCommands, arrowEdge: .bottom) {
                            QuickCommandsPopoverView(appState: appState, themeManager: themeManager)
                        }

                        Button {
                            appState.toggleLogOnActivePane()
                        } label: {
                            Image(systemName: activeTab.focusedPane.isLogging ? "record.circle.fill" : "record.circle")
                                .font(.system(size: 12))
                                .foregroundStyle(activeTab.focusedPane.isLogging ? p.error.swiftUIColor : p.text2.swiftUIColor)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                        .help(activeTab.focusedPane.isLogging ? "停止会话日志" : "开始会话日志")

                        if activeTab.session.protocolType == .ssh {
                            Button {
                                appState.portForwardingSession = activeTab.session
                            } label: {
                                Image(systemName: "network")
                                    .font(.system(size: 12))
                                    .foregroundStyle(
                                        appState.portForwardRules(for: activeTab.session.id).contains(where: { appState.activeForwardIDs.contains($0.id) })
                                            ? p.success.swiftUIColor
                                            : p.text2.swiftUIColor
                                    )
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                            .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                            .help("端口转发管理")
                        }
                    }

                    if let sshSessionID {
                        Button {
                            appState.toggleFilePanel()
                        } label: {
                            Image(systemName: appState.isFilePanelVisible ? "folder.fill" : "folder")
                                .font(.system(size: 12))
                                .foregroundStyle(appState.isFilePanelVisible ? p.accent.swiftUIColor : p.text2.swiftUIColor)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                        .help("显示 / 隐藏远端文件面板 (⌘⇧F)")

                        Button {
                            if appState.requestAccessToRemoteFileManager() {
                                openWindow(id: "file-manager", value: sshSessionID)
                            }
                        } label: {
                            Image(systemName: "macwindow.on.rectangle")
                                .font(.system(size: 12))
                                .foregroundStyle(p.text2.swiftUIColor)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 14)
                        .help("弹出独立双栏文件窗口")
                    }
                }
                .padding(2)
                .background(p.glass.swiftUIColor, in: Capsule())
                .glassEffect(.regular, in: Capsule())
                .overlay(Capsule().stroke(p.glassBorder.swiftUIColor, lineWidth: 1))
            }
        }
        .frame(height: 46)
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private func workspaceStage(palette p: ThemePalette) -> some View {
        if appState.isFilePanelVisible, let fileManager = appState.activeRemoteFileManager {
            switch appState.filePanelDockEdge {
            case .trailing:
                HStack(spacing: 8) {
                    primaryStage(palette: p)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    dockedFilePanel(fileManager: fileManager)
                        .frame(minWidth: 290, idealWidth: 340, maxWidth: 420)
                }
            case .bottom:
                VStack(spacing: 8) {
                    primaryStage(palette: p)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    dockedFilePanel(fileManager: fileManager)
                        .frame(minHeight: 200, idealHeight: 250, maxHeight: 320)
                }
            }
        } else {
            primaryStage(palette: p)
        }
    }

    @ViewBuilder
    private func primaryStage(palette p: ThemePalette) -> some View {
        if let activeEditor = appState.activeEditorTab {
            RemoteEditorView(tab: activeEditor, themeManager: themeManager)
                .id(activeEditor.id)
        } else {
            terminalStage(palette: p)
        }
    }

    @ViewBuilder
    private func dockedFilePanel(fileManager: FileManagerModel) -> some View {
        FilePanelView(
            model: fileManager,
            themeManager: themeManager,
            dockEdge: $appState.filePanelDockEdge,
            onOpenFile: { entry in
                appState.openRemoteFileInEditor(sessionID: fileManager.sessionID, remotePath: entry.path)
            },
            onOpenDualPane: {
                if appState.requestAccessToRemoteFileManager() {
                    openWindow(id: "file-manager", value: fileManager.sessionID)
                }
            },
            onClose: {
                appState.isFilePanelVisible = false
            }
        )
    }

    @ViewBuilder
    private func terminalStage(palette p: ThemePalette) -> some View {
        if let activeTab = appState.activeTab {
            if let splitPane = activeTab.splitPane {
                Group {
                    switch activeTab.splitAxis {
                    case .horizontal:
                        HStack(spacing: 6) {
                            singleTerminalPane(
                                pane: activeTab,
                                isFocused: !activeTab.isSecondaryPaneFocused,
                                showFocusRing: true,
                                allowCloseSplit: false,
                                onFocus: { activeTab.isSecondaryPaneFocused = false },
                                onCloseSplit: {},
                                palette: p
                            )
                            singleTerminalPane(
                                pane: splitPane,
                                isFocused: activeTab.isSecondaryPaneFocused,
                                showFocusRing: true,
                                allowCloseSplit: true,
                                onFocus: { activeTab.isSecondaryPaneFocused = true },
                                onCloseSplit: { activeTab.closeSplitPane() },
                                palette: p
                            )
                        }
                    case .vertical:
                        VStack(spacing: 6) {
                            singleTerminalPane(
                                pane: activeTab,
                                isFocused: !activeTab.isSecondaryPaneFocused,
                                showFocusRing: true,
                                allowCloseSplit: false,
                                onFocus: { activeTab.isSecondaryPaneFocused = false },
                                onCloseSplit: {},
                                palette: p
                            )
                            singleTerminalPane(
                                pane: splitPane,
                                isFocused: activeTab.isSecondaryPaneFocused,
                                showFocusRing: true,
                                allowCloseSplit: true,
                                onFocus: { activeTab.isSecondaryPaneFocused = true },
                                onCloseSplit: { activeTab.closeSplitPane() },
                                palette: p
                            )
                        }
                    }
                }
            } else {
                singleTerminalPane(
                    pane: activeTab,
                    isFocused: true,
                    showFocusRing: false,
                    allowCloseSplit: false,
                    onFocus: {},
                    onCloseSplit: {},
                    palette: p
                )
            }
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(p.termbg.swiftUIColor)

                VStack(spacing: 16) {
                    Image(systemName: "terminal")
                        .font(.system(size: 36))
                        .foregroundStyle(p.accent.swiftUIColor)

                    Text("HarmonyTerm")
                        .font(themeManager.uiFont(sizeOffset: 9, weight: .semibold))
                        .foregroundStyle(p.text.swiftUIColor)

                    Text("双击左侧会话连接，或打开本地终端开始工作")
                        .font(themeManager.uiFont())
                        .foregroundStyle(p.text2.swiftUIColor)

                    HStack(spacing: 12) {
                        Button("新建本地终端 (⌘T)") {
                            appState.openQuickLocalShell()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(p.accent.swiftUIColor)
                        .pointingHandCursor()

                        Button("新建 SSH 会话 (⌘N)") {
                            appState.isPresentingNewSessionSheet = true
                        }
                        .buttonStyle(.bordered)
                        .pointingHandCursor()

                        Button("导入 WindTerm / SSH Config") {
                            appState.isPresentingImportSheet = true
                        }
                        .buttonStyle(.bordered)
                        .pointingHandCursor()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(p.border.swiftUIColor, lineWidth: 1)
            )
        }
    }

    @ViewBuilder
    private func singleTerminalPane(
        pane: TerminalTabModel,
        isFocused: Bool,
        showFocusRing: Bool,
        allowCloseSplit: Bool,
        onFocus: @escaping () -> Void,
        onCloseSplit: @escaping () -> Void,
        palette p: ThemePalette
    ) -> some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(p.termbg.swiftUIColor)

            TerminalContainerView(
                tab: pane,
                themeManager: themeManager,
                focusOnMount: isFocused,
                focusNonce: appState.terminalFocusNonce,
                onInteract: onFocus
            )
            .padding(10)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            if allowCloseSplit {
                HStack {
                    Spacer()
                    Button(action: onCloseSplit) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(p.muted.swiftUIColor)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                    .interactiveHover(fill: p.elev.swiftUIColor.opacity(0.9), cornerRadius: 999)
                    .help("关闭分屏 (⌘⇧W)")
                }
                .padding(.trailing, 4)
                .padding(.top, 2)
            }

            if case let .reconnecting(attempt, maxAttempts, remainingSeconds) = pane.connectionState {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .foregroundStyle(p.warning.swiftUIColor)
                    Text(
                        remainingSeconds > 0
                            ? "将在 \(remainingSeconds) 秒后尝试第 \(attempt)/\(maxAttempts) 次自动重连..."
                            : "正在尝试第 \(attempt)/\(maxAttempts) 次自动重连..."
                    )
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .monospacedDigit()
                    .foregroundStyle(p.text.swiftUIColor)
                    Spacer()
                    Button("取消") {
                        pane.cancelAutoReconnect()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .pointingHandCursor()
                    Button("立即重连") {
                        appState.reconnectPane(pane)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .pointingHandCursor()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(p.elev.swiftUIColor.opacity(0.95), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(p.border.swiftUIColor, lineWidth: 1))
                .padding(12)
            } else if case let .disconnected(_, message) = pane.connectionState {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(p.warning.swiftUIColor)
                    Text(message ?? "连接已断开")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.text.swiftUIColor)
                    Spacer()
                    Button("重新连接") {
                        appState.reconnectPane(pane)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .pointingHandCursor()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(p.elev.swiftUIColor.opacity(0.95), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(p.border.swiftUIColor, lineWidth: 1))
                .padding(12)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    showFocusRing && isFocused ? p.accent.swiftUIColor.opacity(0.65) : p.border.swiftUIColor,
                    lineWidth: showFocusRing && isFocused ? 1.5 : 1
                )
        )
    }

    @ViewBuilder
    private func statusBar(palette p: ThemePalette) -> some View {
        HStack(spacing: 14) {
            if let editor = appState.activeEditorTab {
                Text(editor.remotePath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.text2.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Text(editor.language.displayName)
                    .foregroundStyle(p.text2.swiftUIColor)

                Text(editor.encodingDisplayLabel)
                    .foregroundStyle(p.muted.swiftUIColor)

                Text(editor.lineEnding.displayName)
                    .foregroundStyle(p.muted.swiftUIColor)

                Text("Ln \(editor.cursorLine), Col \(editor.cursorColumn)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.muted.swiftUIColor)

                Text(editor.permissionsSummary)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.muted.swiftUIColor)
            } else if let tab = appState.activeTab {
                let pane = tab.focusedPane
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusColor(pane.connectionState, palette: p))
                        .frame(width: 6, height: 6)
                    Text(pane.connectionState.label)
                        .foregroundStyle(statusColor(pane.connectionState, palette: p))
                }

                Text(tab.title)
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                    .foregroundStyle(p.text.swiftUIColor)
                    .lineLimit(1)

                Text(tab.session.displayAddress)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.text2.swiftUIColor)

                Text(tab.keepAliveSummary)
                    .foregroundStyle(p.muted.swiftUIColor)

                if let shellTitle = pane.dynamicShellTitle, !shellTitle.isEmpty, shellTitle != tab.title {
                    Text(shellTitle)
                        .foregroundStyle(p.muted.swiftUIColor)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if pane.isLogging, let logURL = pane.activeLogFileURL {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([logURL])
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(p.error.swiftUIColor)
                                .frame(width: 6, height: 6)
                            Text("REC 日志录制中")
                                .foregroundStyle(p.error.swiftUIColor)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(p.error.swiftUIColor.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                    .help("在 Finder 中显示日志文件：\(logURL.lastPathComponent)")
                }

                Spacer()

                Text("UTF-8")
                    .foregroundStyle(p.muted.swiftUIColor)

                Text("\(pane.cols)×\(pane.rows)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.muted.swiftUIColor)
            } else {
                Text("就绪 · 共 \(appState.sessions.count) 个会话")
                    .foregroundStyle(p.muted.swiftUIColor)
                Spacer()
                Text("UTF-8")
                    .foregroundStyle(p.muted.swiftUIColor)
            }
        }
        .font(themeManager.uiFont(sizeOffset: -2))
        .frame(height: 30)
        .padding(.horizontal, 14)
    }

    private func statusColor(_ state: ConnectionState, palette p: ThemePalette) -> Color {
        switch state {
        case .connected: return p.success.swiftUIColor
        case .connecting, .reconnecting: return p.warning.swiftUIColor
        case .disconnected: return p.error.swiftUIColor
        }
    }
}

private struct TabCapsuleItem: View {
    let tab: TerminalTabModel
    let isActive: Bool
    let themeManager: ThemeManager
    let onSelect: () -> Void
    let onRename: () -> Void
    let onResetTitle: () -> Void
    let onClose: () -> Void

    @State private var isHovered = false

    var body: some View {
        let p = themeManager.palette

        HStack(spacing: 6) {
            HStack(spacing: 7) {
                Circle()
                    .fill(tabDotColor(palette: p))
                    .frame(width: 6, height: 6)

                Text(tab.title)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(isActive ? p.text.swiftUIColor : p.text2.swiftUIColor)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                onSelect()
                onRename()
            }
            .simultaneousGesture(
                TapGesture(count: 1).onEnded {
                    onSelect()
                }
            )

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .padding(3)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .interactiveHover(fill: p.sel.swiftUIColor, cornerRadius: 999)
            .opacity(isActive || isHovered ? 1 : 0.45)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(isActive ? p.elev.swiftUIColor : (isHovered ? p.field.swiftUIColor : .clear))
        )
        .overlay(
            Capsule()
                .stroke(isActive ? p.glassBorder.swiftUIColor : .clear, lineWidth: 1)
        )
        .contentShape(Capsule())
        .help(helpText)
        .onHover { isHovered = $0 }
        .pointingHandCursor()
        .contextMenu {
            Button("重命名标签...", action: onRename)
            if tab.hasCustomTitle {
                Button("恢复默认名称", action: onResetTitle)
            }
            Divider()
            Button("关闭标签", role: .destructive, action: onClose)
        }
    }

    private var helpText: String {
        if tab.hasCustomTitle {
            return "\(tab.title)（默认：\(tab.defaultTitle)）· \(tab.session.displayAddress)\n双击或右键可重命名标签"
        }
        return "\(tab.title) · \(tab.session.displayAddress)\n双击或右键可重命名标签"
    }

    private func tabDotColor(palette p: ThemePalette) -> Color {
        switch tab.connectionState {
        case .connected: return p.success.swiftUIColor
        case .connecting, .reconnecting: return p.warning.swiftUIColor
        case .disconnected: return p.error.swiftUIColor
        }
    }
}

private struct TerminalTabRenameSheet: View {
    let tab: TerminalTabModel
    let themeManager: ThemeManager
    let onConfirm: (String?) -> Void
    let onCancel: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draftTitle: String
    @FocusState private var isFieldFocused: Bool

    init(
        tab: TerminalTabModel,
        themeManager: ThemeManager,
        onConfirm: @escaping (String?) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.tab = tab
        self.themeManager = themeManager
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _draftTitle = State(initialValue: tab.customTitle ?? tab.title)
    }

    var body: some View {
        let p = themeManager.palette

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("重命名标签")
                    .font(themeManager.uiFont(sizeOffset: 3, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)
                Text("默认名称：\(tab.defaultTitle) · \(tab.session.displayAddress)")
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            TextField("留空则恢复默认名称", text: $draftTitle)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit {
                    submit()
                }

            HStack {
                if tab.hasCustomTitle {
                    Button("恢复默认") {
                        onConfirm(nil)
                        dismiss()
                    }
                    .pointingHandCursor()
                }

                Spacer()

                Button("取消") {
                    onCancel()
                    dismiss()
                }
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)

                Button("确定") {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .tint(p.accent.swiftUIColor)
                .pointingHandCursor()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 380)
        .background(p.surface.swiftUIColor)
        .onAppear {
            DispatchQueue.main.async {
                isFieldFocused = true
            }
        }
    }

    private func submit() {
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        onConfirm(trimmed.isEmpty ? nil : trimmed)
        dismiss()
    }
}

private struct EditorTabCapsuleItem: View {
    let tab: EditorTabModel
    let isActive: Bool
    let themeManager: ThemeManager
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovered = false

    var body: some View {
        let p = themeManager.palette

        HStack(spacing: 7) {
            Image(systemName: "doc.text")
                .font(.system(size: 10))
                .foregroundStyle(isActive ? p.accent.swiftUIColor : p.muted.swiftUIColor)

            Text(tab.fileName)
                .font(themeManager.uiFont(sizeOffset: -1))
                .foregroundStyle(isActive ? p.text.swiftUIColor : p.text2.swiftUIColor)
                .lineLimit(1)

            if tab.isDirty {
                Circle()
                    .fill(p.warning.swiftUIColor)
                    .frame(width: 6, height: 6)
                    .help("有未保存的更改")
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .padding(3)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .interactiveHover(fill: p.sel.swiftUIColor, cornerRadius: 999)
            .opacity(isActive || isHovered || tab.isDirty ? 1 : 0.45)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(isActive ? p.elev.swiftUIColor : (isHovered ? p.field.swiftUIColor : .clear))
        )
        .overlay(
            Capsule()
                .stroke(isActive ? p.glassBorder.swiftUIColor : .clear, lineWidth: 1)
        )
        .contentShape(Capsule())
        .onHover { isHovered = $0 }
        .pointingHandCursor()
        .onTapGesture(perform: onSelect)
    }
}
