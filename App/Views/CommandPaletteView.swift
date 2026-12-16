import HarmonyTermCore
import SwiftUI

/// ⌘K 命令面板：快速搜索并连接会话、执行常用操作或切换主题。
struct CommandPaletteView: View {
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @FocusState private var isSearchFocused: Bool

    private enum PaletteEntry: Identifiable {
        case session(Session)
        case action(id: String, icon: String, title: String, shortcut: String?, perform: () -> Void)

        var id: String {
            switch self {
            case let .session(s): return "session-\(s.id.uuidString)"
            case let .action(id, _, _, _, _): return "action-\(id)"
            }
        }
    }

    private var entries: [PaletteEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let matchedSessions = appState.sessions
            .filter { s in
                q.isEmpty
                    || s.name.lowercased().contains(q)
                    || s.host.lowercased().contains(q)
                    || s.group.lowercased().contains(q)
                    || s.username.lowercased().contains(q)
            }
            .map { PaletteEntry.session($0) }

        var actions: [PaletteEntry] = [
            .action(id: "new-local", icon: "terminal", title: "新建本地终端", shortcut: "⌘T") {
                appState.openQuickLocalShell()
            },
            .action(id: "new-session", icon: "plus.rectangle", title: "新建 SSH 会话...", shortcut: "⌘N") {
                appState.isPresentingNewSessionSheet = true
            },
            .action(id: "import", icon: "square.and.arrow.down", title: "导入会话（WindTerm / ~/.ssh/config）...", shortcut: "⌘I") {
                appState.isPresentingImportSheet = true
            },
            .action(id: "toggle-sidebar", icon: "sidebar.left", title: appState.isSidebarVisible ? "隐藏会话侧边栏" : "显示会话侧边栏", shortcut: "⌃⌘S") {
                appState.toggleSidebar()
            },
            .action(id: "settings", icon: "gearshape", title: "打开设置...", shortcut: "⌘,") {
                openSettings()
            },
        ]

        if appState.activeEditorTab == nil, let tab = appState.activeTab {
            actions.append(
                .action(id: "rename-tab", icon: "pencil", title: "重命名当前标签...", shortcut: nil) {
                    appState.terminalTabPendingRename = tab
                }
            )
            actions.append(
                .action(id: "split-horizontal", icon: "rectangle.split.2x1", title: "左右分屏", shortcut: "⌘D") {
                    appState.splitActiveTab(axis: .horizontal)
                }
            )
            actions.append(
                .action(id: "split-vertical", icon: "rectangle.split.1x2", title: "上下分屏", shortcut: "⌘⇧D") {
                    appState.splitActiveTab(axis: .vertical)
                }
            )
            if tab.splitPane != nil {
                actions.append(
                    .action(id: "close-split", icon: "xmark.square", title: "关闭分屏", shortcut: "⌘⇧W") {
                        appState.closeActiveSplitPane()
                    }
                )
            }
            actions.append(
                .action(
                    id: "toggle-session-log",
                    icon: "record.circle",
                    title: tab.focusedPane.isLogging ? "停止会话日志录制" : "开始会话日志录制",
                    shortcut: nil
                ) {
                    appState.toggleLogOnActivePane()
                }
            )
            if tab.focusedPane.connectionState == .connected {
                actions.append(
                    .action(
                        id: "compact-prompt-trim-2",
                        icon: "folder.badge.minus",
                        title: "精简当前终端提示符目录（保留 2 级）",
                        shortcut: nil
                    ) {
                        appState.applyCompactPromptToActivePane(depth: 2)
                    }
                )
                actions.append(
                    .action(
                        id: "compact-prompt-reset",
                        icon: "folder",
                        title: "恢复当前终端完整目录提示符",
                        shortcut: nil
                    ) {
                        appState.applyCompactPromptToActivePane(depth: 0)
                    }
                )
            }

            if tab.session.protocolType == .ssh {
                actions.append(
                    .action(id: "port-forward", icon: "network", title: "端口转发管理...", shortcut: nil) {
                        appState.portForwardingSession = tab.session
                    }
                )
            }

            for qc in appState.quickCommands {
                actions.append(
                    .action(id: "qc-\(qc.id.uuidString)", icon: "bolt.fill", title: "发送快捷命令：\(qc.title)", shortcut: nil) {
                        appState.sendQuickCommand(qc)
                    }
                )
            }
        }

        let sshSessionID: UUID? = appState.activeEditorTab?.sessionID
            ?? (appState.activeTab?.session.protocolType == .ssh ? appState.activeTab?.session.id : nil)
        if let sshSessionID {
            actions.append(
                .action(id: "toggle-files", icon: "folder", title: "切换远端文件面板", shortcut: "⌘⇧F") {
                    appState.toggleFilePanel()
                }
            )
            actions.append(
                .action(id: "open-dual-pane", icon: "macwindow.on.rectangle", title: "打开双栏 SFTP 文件窗口", shortcut: nil) {
                    if appState.requestAccessToRemoteFileManager() {
                        _ = appState.ensureFileManager(for: sshSessionID)
                        openWindow(id: "file-manager", value: sshSessionID)
                    }
                }
            )
        }

        for theme in ThemeID.allCases {
            actions.append(
                .action(id: "theme-\(theme.rawValue)", icon: "paintpalette", title: "切换主题：\(theme.displayName)", shortcut: nil) {
                    themeManager.settings.theme = theme
                }
            )
        }

        let matchedActions = actions.filter { entry in
            guard case let .action(_, _, title, _, _) = entry else { return false }
            return q.isEmpty || title.lowercased().contains(q)
        }

        return matchedSessions + matchedActions
    }

    var body: some View {
        let p = themeManager.palette
        let allEntries = entries

        ZStack {
            p.bg.swiftUIColor.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture {
                    appState.isPresentingCommandPalette = false
                }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundStyle(p.muted.swiftUIColor)

                    TextField("搜索会话或命令...", text: $query)
                        .textFieldStyle(.plain)
                        .font(themeManager.uiFont(sizeOffset: 2))
                        .foregroundStyle(p.text.swiftUIColor)
                        .focused($isSearchFocused)
                        .onSubmit {
                            executeSelected(from: allEntries)
                        }

                    Text("esc")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(p.muted.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(p.border.swiftUIColor, lineWidth: 1)
                        )
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                Rectangle()
                    .fill(p.glassBorder.swiftUIColor)
                    .frame(height: 1)

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if allEntries.isEmpty {
                                Text("没有匹配结果")
                                    .font(themeManager.uiFont())
                                    .foregroundStyle(p.muted.swiftUIColor)
                                    .padding(20)
                                    .frame(maxWidth: .infinity)
                            } else {
                                let sessionEntries = allEntries.enumerated().filter {
                                    if case .session = $0.element { return true }
                                    return false
                                }
                                let actionEntries = allEntries.enumerated().filter {
                                    if case .action = $0.element { return true }
                                    return false
                                }

                                if !sessionEntries.isEmpty {
                                    sectionHeader("会话", palette: p)
                                    ForEach(sessionEntries, id: \.element.id) { idx, entry in
                                        rowView(entry: entry, isSelected: idx == selectedIndex, palette: p)
                                            .id(idx)
                                            .onHover { hovering in
                                                if hovering {
                                                    selectedIndex = idx
                                                }
                                            }
                                            .pointingHandCursor()
                                            .onTapGesture {
                                                selectedIndex = idx
                                                executeSelected(from: allEntries)
                                            }
                                    }
                                }

                                if !actionEntries.isEmpty {
                                    sectionHeader("操作", palette: p)
                                    ForEach(actionEntries, id: \.element.id) { idx, entry in
                                        rowView(entry: entry, isSelected: idx == selectedIndex, palette: p)
                                            .id(idx)
                                            .onHover { hovering in
                                                if hovering {
                                                    selectedIndex = idx
                                                }
                                            }
                                            .pointingHandCursor()
                                            .onTapGesture {
                                                selectedIndex = idx
                                                executeSelected(from: allEntries)
                                            }
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 340)
                    .onChange(of: selectedIndex) { _, newIdx in
                        proxy.scrollTo(newIdx, anchor: .center)
                    }
                }
            }
            .frame(width: 560)
            .adaptiveGlassSurface(palette: p, cornerRadius: 16)
            .shadow(color: p.bg.swiftUIColor.opacity(0.55), radius: 28, y: 12)
            .padding(.top, 70)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear {
            selectedIndex = 0
            isSearchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            guard !allEntries.isEmpty else { return .handled }
            selectedIndex = (selectedIndex - 1 + allEntries.count) % allEntries.count
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !allEntries.isEmpty else { return .handled }
            selectedIndex = (selectedIndex + 1) % allEntries.count
            return .handled
        }
        .onKeyPress(.escape) {
            appState.isPresentingCommandPalette = false
            return .handled
        }
    }

    @ViewBuilder
    private func sectionHeader(_ title: String, palette p: ThemePalette) -> some View {
        Text(title)
            .font(themeManager.uiFont(sizeOffset: -2, weight: .semibold))
            .foregroundStyle(p.muted.swiftUIColor)
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 3)
    }

    @ViewBuilder
    private func rowView(entry: PaletteEntry, isSelected: Bool, palette p: ThemePalette) -> some View {
        HStack(spacing: 10) {
            switch entry {
            case let .session(session):
                Circle()
                    .fill(appState.isSessionConnected(session.id)?.isAlive == true ? p.success.swiftUIColor : p.muted.swiftUIColor.opacity(0.6))
                    .frame(width: 7, height: 7)

                Text(session.name)
                    .font(themeManager.uiFont())
                    .foregroundStyle(isSelected ? p.text.swiftUIColor : p.text2.swiftUIColor)

                Spacer()

                let grp = session.group.isEmpty ? "未分组" : session.group
                Text("\(grp) · \(session.displayAddress)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.muted.swiftUIColor)

                if isSelected {
                    Text("↵")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(p.muted.swiftUIColor)
                }

            case let .action(_, icon, title, shortcut, _):
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(p.accent.swiftUIColor)
                    .frame(width: 14)

                Text(title)
                    .font(themeManager.uiFont())
                    .foregroundStyle(isSelected ? p.text.swiftUIColor : p.text2.swiftUIColor)

                Spacer()

                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(p.muted.swiftUIColor)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(isSelected ? p.sel.swiftUIColor : .clear)
        .contentShape(Rectangle())
    }

    private func executeSelected(from allEntries: [PaletteEntry]) {
        guard allEntries.indices.contains(selectedIndex) else { return }
        let chosen = allEntries[selectedIndex]
        appState.isPresentingCommandPalette = false
        switch chosen {
        case let .session(s):
            appState.openSession(s)
        case let .action(_, _, _, _, perform):
            perform()
        }
    }
}
