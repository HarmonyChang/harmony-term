import HarmonyTermCore
import SwiftUI

/// 左侧浮动玻璃会话侧栏。
struct SidebarView: View {
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    @Environment(\.openSettings) private var openSettings
    @State private var selectedSessionID: UUID?

    var body: some View {
        let p = themeManager.palette

        VStack(spacing: 0) {
            // 搜索框
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(p.muted.swiftUIColor)

                TextField("搜索会话", text: $appState.searchText)
                    .textFieldStyle(.plain)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.text.swiftUIColor)

                if !appState.searchText.isEmpty {
                    Button {
                        appState.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(p.muted.swiftUIColor)
                            .padding(2)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 999)
                } else {
                    Button {
                        appState.isPresentingCommandPalette = true
                    } label: {
                        Text("⌘K")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(p.muted.swiftUIColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .stroke(p.border.swiftUIColor, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 4)
                    .help("打开命令面板 (⌘K)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 10)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // 会话列表
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if appState.groupedSessions.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "terminal")
                                .font(.system(size: 24))
                                .foregroundStyle(p.muted.swiftUIColor)
                            Text(appState.sessions.isEmpty ? "暂无保存的会话" : "无匹配会话")
                                .font(themeManager.uiFont(sizeOffset: -1))
                                .foregroundStyle(p.muted.swiftUIColor)
                            if appState.sessions.isEmpty {
                                Button("新建会话") {
                                    appState.isPresentingNewSessionSheet = true
                                }
                                .buttonStyle(.plain)
                                .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                                .foregroundStyle(p.accent.swiftUIColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    } else {
                        ForEach(appState.groupedSessions) { group in
                            let isCollapsed = appState.isGroupCollapsed(group.name)

                            SidebarGroupHeader(
                                groupName: group.name,
                                count: group.sessions.count,
                                isCollapsed: isCollapsed,
                                isSearching: appState.isSearchingSessions,
                                canExpandAll: !appState.collapsedGroupNames.isEmpty,
                                themeManager: themeManager,
                                onToggle: {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        appState.toggleGroupCollapsed(group.name)
                                    }
                                },
                                onExpandAll: {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        appState.expandAllGroups()
                                    }
                                },
                                onCollapseAll: {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        appState.collapseAllGroups()
                                    }
                                }
                            )

                            if !isCollapsed {
                                ForEach(group.sessions) { session in
                                    SidebarSessionRow(
                                        session: session,
                                        isSelected: selectedSessionID == session.id,
                                        isActive: appState.activeTab?.session.id == session.id,
                                        connectionState: appState.isSessionConnected(session.id),
                                        themeManager: themeManager,
                                        onSelect: { selectedSessionID = session.id },
                                        onConnect: { appState.openSession(session) },
                                        onEdit: { appState.editingSession = session },
                                        onToggleFavorite: { appState.toggleFavorite(id: session.id) },
                                        onDuplicate: { appState.duplicateSession(session) },
                                        onDelete: { appState.deleteSession(id: session.id) }
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 10)
            }

            // 底部操作栏
            HStack(spacing: 6) {
                Button {
                    appState.isPresentingNewSessionSheet = true
                } label: {
                    Label("新建会话", systemImage: "plus")
                        .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                        .foregroundStyle(p.text.swiftUIColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)

                Spacer()

                Button {
                    if appState.isVaultUnlocked {
                        appState.lockApp()
                    } else {
                        appState.presentUnlockOrSetup()
                    }
                } label: {
                    Image(systemName: appState.isVaultUnlocked ? "lock.open" : "lock")
                        .font(.system(size: 13))
                        .foregroundStyle(appState.isVaultUnlocked ? p.success.swiftUIColor : p.muted.swiftUIColor)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
                .quickTooltip(appState.isVaultUnlocked ? "锁定软件 (⌘⇧L)" : (appState.isVaultInitialized ? "解锁软件" : "开启软件全局密码锁"), edge: .top)

                Button {
                    appState.isPresentingImportSheet = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 13))
                        .foregroundStyle(p.text2.swiftUIColor)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
                .quickTooltip("导入会话 (⌘I)", edge: .top)

                Button {
                    openSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13))
                        .foregroundStyle(p.text2.swiftUIColor)
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
                .quickTooltip("设置 (⌘,)", edge: .top)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(p.glassBorder.swiftUIColor)
                    .frame(height: 1)
            }
        }
        .background(p.glass.swiftUIColor)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(p.glassBorder.swiftUIColor, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct SidebarSessionRow: View {
    let session: Session
    let isSelected: Bool
    let isActive: Bool
    let connectionState: ConnectionState?
    let themeManager: ThemeManager
    let onSelect: () -> Void
    let onConnect: () -> Void
    let onEdit: () -> Void
    let onToggleFavorite: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        let p = themeManager.palette

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor(palette: p))
                    .frame(width: 7, height: 7)

                Text(session.name)
                    .font(themeManager.uiFont(weight: (isSelected || isActive) ? .semibold : .medium))
                    .foregroundStyle((isSelected || isActive) ? p.text.swiftUIColor : p.text2.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)

                if session.needsCompletion {
                    Spacer(minLength: 4)
                    Text("待补全")
                        .font(themeManager.uiFont(sizeOffset: -3, weight: .medium))
                        .foregroundStyle(p.warning.swiftUIColor)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(p.warning.swiftUIColor.opacity(0.15), in: Capsule())
                }
            }

            Text(subtitleText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(p.muted.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.leading, 15)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? p.sel.swiftUIColor : (isActive ? p.sel.swiftUIColor.opacity(0.6) : (isHovered ? p.field.swiftUIColor : .clear)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isSelected ? p.accent.swiftUIColor.opacity(0.45) : .clear, lineWidth: 1)
        )
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .help("\(session.name)\n\(session.displayAddress)\n双击连接（右键可编辑或管理）")
        .onHover { isHovered = $0 }
        .pointingHandCursor()
        .onTapGesture(count: 2) {
            onSelect()
            onConnect()
        }
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                onSelect()
            }
        )
        .contextMenu {
            Button("连接", action: onConnect)
            Button("编辑...", action: onEdit)
            Button(session.isFavorite ? "取消收藏" : "加入收藏", action: onToggleFavorite)
            Button("复制会话", action: onDuplicate)
            Divider()
            Button("删除", role: .destructive, action: onDelete)
        }
    }

    private var subtitleText: String {
        switch session.protocolType {
        case .ssh:
            let trimmedHost = session.host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHost.isEmpty else { return "未配置主机" }
            let trimmedUser = session.username.trimmingCharacters(in: .whitespacesAndNewlines)
            let userHost = trimmedUser.isEmpty ? trimmedHost : "\(trimmedUser)@\(trimmedHost)"
            return session.port == 22 ? userHost : "\(userHost):\(session.port)"
        case .localShell:
            let dir = session.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return dir.isEmpty ? session.displayAddress : "\(session.displayAddress) · \(dir)"
        }
    }

    private func dotColor(palette p: ThemePalette) -> Color {
        guard let connectionState else {
            return session.needsCompletion ? p.warning.swiftUIColor : p.muted.swiftUIColor.opacity(0.55)
        }
        switch connectionState {
        case .connected:
            return p.success.swiftUIColor
        case .connecting, .reconnecting:
            return p.warning.swiftUIColor
        case .disconnected:
            return p.error.swiftUIColor
        }
    }
}

private struct SidebarGroupHeader: View {
    let groupName: String
    let count: Int
    let isCollapsed: Bool
    let isSearching: Bool
    let canExpandAll: Bool
    let themeManager: ThemeManager
    let onToggle: () -> Void
    let onExpandAll: () -> Void
    let onCollapseAll: () -> Void

    var body: some View {
        let p = themeManager.palette

        Button(action: onToggle) {
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .frame(width: 14, height: 14)

                Text(groupName)
                    .font(themeManager.uiFont(sizeOffset: -2, weight: .semibold))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text("\(count)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(p.field.swiftUIColor.opacity(0.8), in: Capsule())
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 6, enabled: !isSearching)
        .disabled(isSearching)
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .help(isSearching ? "搜索筛选期间自动展开全部分组" : (isCollapsed ? "点击展开分组（共 \(count) 个会话）" : "点击折叠分组"))
        .contextMenu {
            Button(isCollapsed ? "展开此分组" : "折叠此分组", action: onToggle)
                .disabled(isSearching)
            Divider()
            Button("展开所有分组", action: onExpandAll)
                .disabled(isSearching || !canExpandAll)
            Button("折叠所有分组", action: onCollapseAll)
                .disabled(isSearching)
        }
    }
}
