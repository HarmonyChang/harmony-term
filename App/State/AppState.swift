import AppKit
import HarmonyTermCore

/// 应用级状态管理：会话、标签页、凭据保险库、锁屏监控、askpass 认证桥与防 App Nap。
@Observable
@MainActor
final class AppState {
    struct PendingPromptItem: Identifiable {
        let id: UUID
        let prompt: AskpassInteractivePrompt
        let completion: @Sendable (AskpassInteractiveAnswer) -> Void
    }

    struct PendingMultilinePaste: Identifiable {
        let id = UUID()
        let pane: TerminalTabModel
        let text: String

        var lineCount: Int {
            text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
                .count
        }
    }

    struct QuitCheckSummary {
        let liveControlSocketCount: Int
        let dirtyEditorCount: Int
        let activeTransferCount: Int

        var requiresConfirmation: Bool {
            liveControlSocketCount > 0 || dirtyEditorCount > 0 || activeTransferCount > 0
        }
    }

    private struct PendingCredentialSave {
        let generation: Int
        let token: String
        let sessionID: UUID
        let kind: AskpassPromptKind
        let secret: String
    }

    private static let collapsedGroupsDefaultsKey = "harmonyterm.sidebar.collapsedGroups.v1"
    private static let sidebarVisibleDefaultsKey = "harmonyterm.layout.sidebarVisible.v1"
    private static let recentSessionIDsDefaultsKey = "harmonyterm.sessions.recentIDs.v1"
    private static let sidebarWidthDefaultsKey = "harmonyterm.layout.sidebarWidth.v1"
    private static let filePanelTrailingWidthDefaultsKey = "harmonyterm.layout.filePanelTrailingWidth.v1"
    private static let filePanelBottomHeightDefaultsKey = "harmonyterm.layout.filePanelBottomHeight.v1"
    private static let dualPaneSplitRatioDefaultsKey = "harmonyterm.layout.dualPaneSplitRatio.v1"

    static let defaultSidebarWidth: CGFloat = 268
    static let defaultFilePanelTrailingWidth: CGFloat = 360
    static let defaultFilePanelBottomHeight: CGFloat = 250
    static let defaultDualPaneSplitRatio: CGFloat = 0.5

    let sessionStore: SessionStore
    let portForwardStore: PortForwardStore
    let quickCommandStore: QuickCommandStore
    let controlMasterRegistry: ControlMasterRegistry
    let themeManager: ThemeManager
    let credentialVault: CredentialVault
    let askpassServer: AskpassBridgeServer
    private let networkMonitor = NetworkReachabilityMonitor()

    var sessions: [Session] = []
    var portForwardRules: [PortForwardRule] = []
    var activeForwardIDs: Set<UUID> = []
    var quickCommands: [QuickCommand] = []
    var tabs: [TerminalTabModel] = []
    var activeTabID: UUID?
    var editorTabs: [EditorTabModel] = []
    var activeEditorTabID: UUID?
    var editorTabPendingClose: EditorTabModel?
    var terminalTabPendingClose: TerminalTabModel?
    var terminalTabPendingRename: TerminalTabModel?
    var pendingCloseOtherTabsKeepingID: UUID?
    var pendingMultilinePaste: PendingMultilinePaste?
    var searchText: String = ""
    var collapsedGroupNames: Set<String> = []
    var isSidebarVisible: Bool = true
    private(set) var recentSessionIDs: [UUID] = []

    var editingSession: Session?
    var pendingSessionReconnectPrompt: Session?
    var portForwardingSession: Session?
    var isPresentingQuickCommands = false
    var isPresentingNewSessionSheet = false
    var isPresentingImportSheet = false
    var isPresentingCommandPalette = false
    var isPresentingAboutSheet = false
    var triggerAutoUpdateCheckOnAbout = false
    var terminalFocusNonce: Int = 0
    private var isEditorFilePanelVisible = false
    var isFilePanelVisible: Bool {
        get {
            if activeEditorTab != nil {
                return isEditorFilePanelVisible
            }
            guard let tab = activeTab, tab.session.protocolType == .ssh else {
                return false
            }
            return tab.isFilePanelVisible
        }
        set {
            if activeEditorTab != nil {
                isEditorFilePanelVisible = newValue
            } else if let tab = activeTab, tab.session.protocolType == .ssh {
                tab.isFilePanelVisible = newValue
            }
        }
    }
    var filePanelDockEdge: FilePanelDockEdge = .trailing
    var sidebarWidth: CGFloat = AppState.defaultSidebarWidth
    var filePanelTrailingWidth: CGFloat = AppState.defaultFilePanelTrailingWidth
    var filePanelBottomHeight: CGFloat = AppState.defaultFilePanelBottomHeight
    var dualPaneSplitRatio: CGFloat = AppState.defaultDualPaneSplitRatio
    private(set) var fileManagersBySessionID: [UUID: FileManagerModel] = [:]
    private var openDualPaneWindowCounts: [UUID: Int] = [:]
    var lastErrorMessage: String?

    // MARK: - 保险库与锁屏状态

    var isVaultInitialized: Bool
    var isVaultUnlocked: Bool
    var hasRecoveryKey: Bool
    var savedCredentialCount: Int = 0
    var lastVaultBackupURL: URL?
    var isScreenLocked: Bool = false
    var unlockSheetMode: UnlockSheetMode?
    var pendingSessionAfterUnlock: Session?
    var pendingDuplicateSessionAfterUnlock: Session?
    var pendingPrompts: [PendingPromptItem] = []

    private var sealedSessionSecret: SealedSessionSecret?
    @ObservationIgnored private var lastUserActivityAt: Date = Date()
    private var promptGenerationByToken: [String: Int] = [:]
    private var pendingSavesByToken: [String: PendingCredentialSave] = [:]

    private var appNapActivity: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var screenLockObserver: NSObjectProtocol?
    private var antiIdleTimer: Timer?
    private var idleLockTimer: Timer?
    private var activityMonitor: Any?
    private(set) var isShuttingDown = false
    private(set) var isInspectingQuit = false
    private var hasCompletedShutdown = false
    private var hasClosedControlMasters = false
    private var isClosingControlMasters = false

    var isInteractionBlocked: Bool {
        isScreenLocked || isShuttingDown || isInspectingQuit
    }

    init(
        sessionStore: SessionStore = SessionStore(),
        portForwardStore: PortForwardStore = PortForwardStore(),
        quickCommandStore: QuickCommandStore = QuickCommandStore(),
        controlMasterRegistry: ControlMasterRegistry = ControlMasterRegistry(),
        credentialVault: CredentialVault = CredentialVault(),
        themeManager: ThemeManager
    ) {
        self.sessionStore = sessionStore
        self.portForwardStore = portForwardStore
        self.quickCommandStore = quickCommandStore
        self.controlMasterRegistry = controlMasterRegistry
        self.credentialVault = credentialVault
        self.askpassServer = AskpassBridgeServer(vault: credentialVault)
        self.themeManager = themeManager
        self.isVaultInitialized = credentialVault.vaultExists
        self.isVaultUnlocked = credentialVault.isUnlocked
        self.hasRecoveryKey = credentialVault.hasRecoveryKey
        self.savedCredentialCount = credentialVault.savedCredentialCount
        if let savedCollapsed = UserDefaults.standard.stringArray(forKey: Self.collapsedGroupsDefaultsKey) {
            self.collapsedGroupNames = Set(savedCollapsed)
        }
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.sidebarVisibleDefaultsKey) != nil {
            self.isSidebarVisible = defaults.bool(forKey: Self.sidebarVisibleDefaultsKey)
        }
        if let savedRecent = defaults.stringArray(forKey: Self.recentSessionIDsDefaultsKey) {
            self.recentSessionIDs = savedRecent.compactMap { UUID(uuidString: $0) }
        }
        if defaults.object(forKey: Self.sidebarWidthDefaultsKey) != nil {
            self.sidebarWidth = min(max(200, CGFloat(defaults.double(forKey: Self.sidebarWidthDefaultsKey))), 440)
        }
        if defaults.object(forKey: Self.filePanelTrailingWidthDefaultsKey) != nil {
            self.filePanelTrailingWidth = min(max(240, CGFloat(defaults.double(forKey: Self.filePanelTrailingWidthDefaultsKey))), 780)
        }
        if defaults.object(forKey: Self.filePanelBottomHeightDefaultsKey) != nil {
            self.filePanelBottomHeight = min(max(160, CGFloat(defaults.double(forKey: Self.filePanelBottomHeightDefaultsKey))), 520)
        }
        if defaults.object(forKey: Self.dualPaneSplitRatioDefaultsKey) != nil {
            self.dualPaneSplitRatio = min(max(0.25, CGFloat(defaults.double(forKey: Self.dualPaneSplitRatioDefaultsKey))), 0.75)
        }

        if let settingsWarning = themeManager.settingsLoadWarning {
            lastErrorMessage = settingsWarning
        }
        loadSessions()
        loadM5Stores()
        configureAskpassServer()
        startMonitoring()
        cleanupStaleRuntimeArtifactsOnStartup()
    }

    /// 启动后后台清理上次异常崩溃残留的死 ControlMaster socket 与非当前进程的 `$TMPDIR/ht-log-*` 临时暂存目录（D23/V8）。
    private func cleanupStaleRuntimeArtifactsOnStartup() {
        let reg = controlMasterRegistry
        let currentPID = getpid()
        let currentPIDPrefix = "ht-log-\(currentPID)-"
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory
        // 在主线程同步快照启动前已存在的暂存目录，彻底消除后台清理与启动 2.5s 内新开日志录制的竞态。
        let startupSnapshotURLs = ((try? fm.contentsOfDirectory(
            at: tmpDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsSubdirectoryDescendants]
        )) ?? []).filter { $0.lastPathComponent.hasPrefix("ht-log-") }

        Task.detached(priority: .utility) {
            _ = reg.liveSocketPaths(includeOnDiskControlDirectory: true)
            let bgFM = FileManager.default
            for url in startupSnapshotURLs {
                let name = url.lastPathComponent
                if name.hasPrefix(currentPIDPrefix) {
                    continue
                }
                let suffix = name.dropFirst("ht-log-".count)
                if let dashIdx = suffix.firstIndex(of: "-"),
                   let ownerPID = pid_t(suffix[..<dashIdx]),
                   ownerPID > 0 {
                    if ownerPID == currentPID {
                        continue
                    }
                    // 若其他进程仍存活则不误删其日志暂存目录。
                    if Darwin.kill(ownerPID, 0) == 0 || errno != ESRCH {
                        continue
                    }
                }
                try? bgFM.removeItem(at: url)
            }
        }
    }

    var activeTab: TerminalTabModel? {
        guard let activeTabID else { return nil }
        return tabs.first { $0.id == activeTabID }
    }

    var activeEditorTab: EditorTabModel? {
        guard let activeEditorTabID else { return nil }
        return editorTabs.first { $0.id == activeEditorTabID }
    }

    var activeRemoteFileManager: FileManagerModel? {
        if let editorTab = activeEditorTab {
            return existingFileManager(for: editorTab.sessionID)
        }
        guard let tab = activeTab, tab.session.protocolType == .ssh else { return nil }
        return existingFileManager(for: tab.session.id)
    }

    /// 纯读查询，避免在 SwiftUI body 渲染期间产生状态变更副作用。
    func existingFileManager(for sessionID: UUID) -> FileManagerModel? {
        fileManagersBySessionID[sessionID]
    }

    @discardableResult
    func ensureFileManager(for sessionID: UUID) -> FileManagerModel? {
        if let existing = fileManagersBySessionID[sessionID] {
            return existing
        }
        guard let session = tabs.first(where: { $0.session.id == sessionID })?.session
                ?? sessions.first(where: { $0.id == sessionID }),
              session.protocolType == .ssh else {
            return nil
        }

        guard let initial = makeSFTPLaunchConfiguration(for: session) else {
            return nil
        }

        let title = session.name.isEmpty ? session.displayAddress : session.name
        let model = FileManagerModel(
            sessionID: session.id,
            sessionTitle: title,
            initialConfiguration: initial.config,
            launchConfigProvider: { [weak self] in
                guard let self,
                      let currentSession = self.tabs.first(where: { $0.session.id == sessionID })?.session
                          ?? self.sessions.first(where: { $0.id == sessionID }) else {
                    return nil
                }
                return self.makeSFTPLaunchConfiguration(for: currentSession)
            },
            askpassTicketRevoker: { [weak self] token, clearPendingSaves in
                self?.revokeAskpassTicket(token, clearPendingSaves: clearPendingSaves)
            },
            onAskpassConnectionSucceeded: { [weak self] token in
                self?.commitPendingSFTPCredentialIfNeeded(token: token)
            },
            onAllTransfersFinished: { [weak self] finishedSessionID in
                self?.cleanupUnusedFileManagerIfNeeded(for: finishedSessionID)
            }
        )
        if let initialToken = initial.askpassToken {
            revokeAskpassTicket(initialToken, clearPendingSaves: true)
        }
        fileManagersBySessionID[session.id] = model
        return model
    }

    private func makeSFTPLaunchConfiguration(for session: Session) -> (config: SFTPLaunchConfiguration, askpassToken: String?)? {
        let askpassConfig = makeAskpassConfig(for: session)
        guard let spec = try? SSHCommandBuilder.buildSFTPLaunchSpec(
            for: session,
            defaultKeepAlive: themeManager.settings.defaultKeepAlive,
            askpassConfig: askpassConfig
        ) else {
            if let token = askpassConfig?.token {
                revokeAskpassTicket(token)
            }
            return nil
        }
        if let sock = spec.controlSocketPath {
            controlMasterRegistry.register(socketPath: sock)
        }
        return (SFTPLaunchConfiguration(launchSpec: spec), askpassConfig?.token)
    }

    func requestFocusActiveTerminal() {
        guard !isScreenLocked else { return }
        terminalFocusNonce &+= 1
    }

    func requestAccessToRemoteFileManager() -> Bool {
        if credentialVault.vaultExists && !credentialVault.isUnlocked {
            unlockSheetMode = .unlock
            return false
        }
        return true
    }

    func registerDualPaneWindow(sessionID: UUID) {
        openDualPaneWindowCounts[sessionID, default: 0] += 1
        _ = ensureFileManager(for: sessionID)
    }

    func unregisterDualPaneWindow(sessionID: UUID) {
        let current = openDualPaneWindowCounts[sessionID] ?? 0
        if current <= 1 {
            openDualPaneWindowCounts.removeValue(forKey: sessionID)
        } else {
            openDualPaneWindowCounts[sessionID] = current - 1
        }
        cleanupUnusedFileManagerIfNeeded(for: sessionID)
    }

    private func cleanupUnusedFileManagerIfNeeded(for sessionID: UUID, force: Bool = false) {
        if !force {
            let hasTerminalTab = tabs.contains { $0.session.id == sessionID }
            let hasEditorTab = editorTabs.contains { $0.sessionID == sessionID }
            let hasDualPane = (openDualPaneWindowCounts[sessionID] ?? 0) > 0
            let hasTransfers = fileManagersBySessionID[sessionID]?.hasActiveTransfers == true
            if hasTerminalTab || hasEditorTab || hasDualPane || hasTransfers {
                return
            }
        }
        if let fm = fileManagersBySessionID.removeValue(forKey: sessionID) {
            fm.disconnectImmediately()
        }
    }

    func toggleFilePanel() {
        guard !isShuttingDown else { return }
        let sshSessionID: UUID? = activeEditorTab?.sessionID
            ?? (activeTab?.session.protocolType == .ssh ? activeTab?.session.id : nil)
        guard let sshSessionID else {
            return
        }
        if isFilePanelVisible {
            hideFilePanel()
            return
        }
        guard requestAccessToRemoteFileManager() else {
            return
        }
        guard ensureFileManager(for: sshSessionID) != nil else {
            return
        }
        isFilePanelVisible = true
    }

    func hideFilePanel() {
        isFilePanelVisible = false
        requestFocusActiveTerminal()
    }

    func toggleSidebar() {
        setSidebarVisible(!isSidebarVisible)
    }

    func setSidebarVisible(_ visible: Bool) {
        isSidebarVisible = visible
        UserDefaults.standard.set(visible, forKey: Self.sidebarVisibleDefaultsKey)
    }

    func updateSidebarWidth(_ width: CGFloat) {
        let clamped = min(max(200, width), 440)
        sidebarWidth = clamped
        UserDefaults.standard.set(Double(clamped), forKey: Self.sidebarWidthDefaultsKey)
    }

    func resetSidebarWidth() {
        updateSidebarWidth(Self.defaultSidebarWidth)
    }

    func updateFilePanelTrailingWidth(_ width: CGFloat) {
        let clamped = min(max(240, width), 780)
        filePanelTrailingWidth = clamped
        UserDefaults.standard.set(Double(clamped), forKey: Self.filePanelTrailingWidthDefaultsKey)
    }

    func resetFilePanelTrailingWidth() {
        updateFilePanelTrailingWidth(Self.defaultFilePanelTrailingWidth)
    }

    func updateFilePanelBottomHeight(_ height: CGFloat) {
        let clamped = min(max(160, height), 520)
        filePanelBottomHeight = clamped
        UserDefaults.standard.set(Double(clamped), forKey: Self.filePanelBottomHeightDefaultsKey)
    }

    func resetFilePanelBottomHeight() {
        updateFilePanelBottomHeight(Self.defaultFilePanelBottomHeight)
    }

    func updateDualPaneSplitRatio(_ ratio: CGFloat) {
        let clamped = min(max(0.25, ratio), 0.75)
        dualPaneSplitRatio = clamped
        UserDefaults.standard.set(Double(clamped), forKey: Self.dualPaneSplitRatioDefaultsKey)
    }

    func resetDualPaneSplitRatio() {
        updateDualPaneSplitRatio(Self.defaultDualPaneSplitRatio)
    }

    func handleTerminalDirectoryChanged(sessionID: UUID, directory: String?) {
        guard let fm = fileManagersBySessionID[sessionID] else { return }
        Task { @MainActor in
            await fm.followTerminalOSC7(directory)
        }
    }

    var activeInteractivePrompt: PendingPromptItem? {
        pendingPrompts.first
    }

    var groupedSessions: [SessionGroup] {
        SessionStore.groupedSessions(from: sessions, query: searchText)
    }

    var recentSessions: [Session] {
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return recentSessionIDs.compactMap { byID[$0] }
    }

    var favoriteSessions: [Session] {
        sessions.filter(\.isFavorite)
    }

    private func recordRecentSession(_ session: Session) {
        guard sessions.contains(where: { $0.id == session.id }) else { return }
        recentSessionIDs.removeAll { $0 == session.id }
        recentSessionIDs.insert(session.id, at: 0)
        if recentSessionIDs.count > 6 {
            recentSessionIDs = Array(recentSessionIDs.prefix(6))
        }
        UserDefaults.standard.set(recentSessionIDs.map(\.uuidString), forKey: Self.recentSessionIDsDefaultsKey)
    }

    var isSearchingSessions: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func isGroupCollapsed(_ groupName: String) -> Bool {
        guard !isSearchingSessions else { return false }
        return collapsedGroupNames.contains(groupName)
    }

    func toggleGroupCollapsed(_ groupName: String) {
        if collapsedGroupNames.contains(groupName) {
            collapsedGroupNames.remove(groupName)
        } else {
            collapsedGroupNames.insert(groupName)
        }
        persistCollapsedGroups()
    }

    func expandGroup(_ groupName: String) {
        guard collapsedGroupNames.remove(groupName) != nil else { return }
        persistCollapsedGroups()
    }

    func expandAllGroups() {
        guard !collapsedGroupNames.isEmpty else { return }
        collapsedGroupNames.removeAll()
        persistCollapsedGroups()
    }

    func collapseAllGroups() {
        let allNames = Set(groupedSessions.map(\.name))
        guard collapsedGroupNames != allNames else { return }
        collapsedGroupNames = allNames
        persistCollapsedGroups()
    }

    private func persistCollapsedGroups() {
        UserDefaults.standard.set(Array(collapsedGroupNames).sorted(), forKey: Self.collapsedGroupsDefaultsKey)
    }

    private func expandGroupsForSession(_ session: Session) {
        let trimmed = session.group.trimmingCharacters(in: .whitespacesAndNewlines)
        expandGroup(trimmed.isEmpty ? "未分组" : trimmed)
        if session.isFavorite {
            expandGroup("收藏")
        }
    }

    func isSessionConnected(_ sessionID: UUID) -> ConnectionState? {
        tabs.first(where: { $0.session.id == sessionID })?.connectionState
    }

    func savedCredentials(for sessionID: UUID) -> SessionCredentials? {
        try? credentialVault.credentials(for: sessionID)
    }

    var hasWriteLockedStore: Bool {
        sessionStore.isWriteLocked
            || portForwardStore.isWriteLocked
            || quickCommandStore.isWriteLocked
            || themeManager.isSettingsWriteLocked
    }

    /// 解除因损坏配置触发的写保护：保留已生成的 `.corrupt-*` / UserDefaults 备份，移除损坏源文件并写入当前内存配置。
    func unlockWriteLockedStoresAndResetCorrupted() {
        var failures: [String] = []
        if sessionStore.isWriteLocked {
            sessionStore.resetCorruptedAndUnlock()
            do {
                try sessionStore.save(sessions)
            } catch {
                failures.append("会话配置：\(error.localizedDescription)")
            }
        }
        if portForwardStore.isWriteLocked {
            portForwardStore.resetCorruptedAndUnlock()
            do {
                try portForwardStore.save(portForwardRules)
            } catch {
                failures.append("端口转发规则：\(error.localizedDescription)")
            }
        }
        if quickCommandStore.isWriteLocked {
            quickCommandStore.resetCorruptedAndUnlock()
            do {
                try quickCommandStore.save(quickCommands)
            } catch {
                failures.append("快捷命令：\(error.localizedDescription)")
            }
        }
        if themeManager.isSettingsWriteLocked,
           let settingsErr = themeManager.resetCorruptedSettingsAndUnlock() {
            failures.append(settingsErr)
        }
        lastErrorMessage = failures.isEmpty ? nil : "部分配置恢复写入失败：\(failures.joined(separator: "；"))"
    }

    func loadSessions() {
        let result = sessionStore.loadSafely()
        sessions = result.items
        if let warning = result.warningMessage {
            lastErrorMessage = warning
        }
    }

    func persistSessions() {
        do {
            try sessionStore.save(sessions)
        } catch {
            lastErrorMessage = "保存会话失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 会话与标签操作

    func openSession(_ session: Session) {
        guard !isShuttingDown else { return }
        if session.needsCompletion {
            editingSession = session
            return
        }

        // 启动时不锁屏；仅在已开启软件全局密码锁且当前锁定时提示解锁。
        if session.protocolType == .ssh, credentialVault.vaultExists, !credentialVault.isUnlocked {
            pendingDuplicateSessionAfterUnlock = nil
            pendingSessionAfterUnlock = session
            unlockSheetMode = .unlock
            return
        }

        launchTab(for: session)
    }

    private func launchTab(for session: Session) {
        let existingNumbers: [Int]
        if session.protocolType == .localShell {
            existingNumbers = tabs.filter { $0.session.protocolType == .localShell }.map(\.instanceNumber)
        } else {
            existingNumbers = tabs.filter { $0.session.id == session.id }.map(\.instanceNumber)
        }
        let instanceNumber = TabTitleAllocator.nextInstanceNumber(existingNumbers: existingNumbers)

        let tab = TerminalTabModel(
            session: session,
            instanceNumber: instanceNumber,
            defaultKeepAlive: themeManager.settings.defaultKeepAlive,
            autoReconnectEnabled: themeManager.settings.autoReconnect,
            registry: controlMasterRegistry,
            themeManager: themeManager,
            askpassConfigProvider: { [weak self] targetSession in
                self?.makeAskpassConfig(for: targetSession)
            },
            askpassTicketRevoker: { [weak self] token in
                self?.revokeAskpassTicket(token)
            },
            onDirectoryChanged: { [weak self] sessionID, dir in
                self?.handleTerminalDirectoryChanged(sessionID: sessionID, directory: dir)
            },
            canAutoReconnectNow: { [weak self] in
                guard let self else { return false }
                return !self.isScreenLocked && (!self.credentialVault.vaultExists || self.credentialVault.isUnlocked)
            },
            onFocusRequested: { [weak self] in
                self?.requestFocusActiveTerminal()
            }
        )
        tab.onAutoCloseRequested = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.handleCleanAutoClose(tabID: tab.id)
        }
        tab.onMultilinePasteRequested = { [weak self] pane, text in
            guard let self else { return }
            self.pendingMultilinePaste = PendingMultilinePaste(pane: pane, text: text)
        }
        tab.onDisconnectedStateChanged = { [weak self] sessionID in
            guard let self else { return }
            Task { @MainActor [weak self] in
                await self?.reconcileActiveForwards(for: sessionID)
            }
        }
        tab.onLogWriteError = { [weak self] message in
            self?.lastErrorMessage = message
        }
        tab.onSplitPaneClosed = { [weak self] closedPane in
            self?.clearPendingMultilinePaste(ifMatches: closedPane)
        }
        tabs.append(tab)
        activeTabID = tab.id
        activeEditorTabID = nil
        recordRecentSession(session)
        requestFocusActiveTerminal()
        tab.startIfNeeded(
            defaultKeepAlive: themeManager.settings.defaultKeepAlive,
            autoReconnectEnabled: themeManager.settings.autoReconnect
        )
        updateAppNapAssertion()
    }

    func openQuickLocalShell() {
        let local = Session(
            name: "zsh",
            group: "",
            protocolType: .localShell,
            shellPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh",
            shellArguments: ["-l"],
            workingDirectory: "~"
        )
        openSession(local)
    }

    func containsPane(_ pane: TerminalTabModel) -> Bool {
        tabs.contains { $0 === pane || $0.splitPane === pane }
    }

    func closeTab(id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if terminalTabPendingClose?.id == id {
            terminalTabPendingClose = nil
        }
        if pendingCloseOtherTabsKeepingID == id {
            pendingCloseOtherTabsKeepingID = nil
        }
        let tab = tabs.remove(at: index)
        if let pendingPaste = pendingMultilinePaste,
           pendingPaste.pane === tab || pendingPaste.pane === tab.splitPane {
            pendingMultilinePaste = nil
        }
        tab.terminateProcess()

        if activeTabID == id {
            if tabs.isEmpty {
                activeTabID = nil
                if activeEditorTabID == nil, let lastEditor = editorTabs.last {
                    activeEditorTabID = lastEditor.id
                }
            } else {
                let nextIndex = min(index, tabs.count - 1)
                activeTabID = tabs[nextIndex].id
            }
        }
        cleanupUnusedFileManagerIfNeeded(for: tab.session.id)
        updateAppNapAssertion()
        requestFocusActiveTerminal()
    }

    private func requiresCloseConfirmation(for tab: TerminalTabModel) -> Bool {
        func paneNeedsConfirmation(_ pane: TerminalTabModel) -> Bool {
            guard pane.session.protocolType == .ssh else { return false }
            switch pane.connectionState {
            case .connecting, .connected, .reconnecting:
                return true
            case .disconnected:
                return false
            }
        }
        if paneNeedsConfirmation(tab) {
            return true
        }
        if let child = tab.splitPane, paneNeedsConfirmation(child) {
            return true
        }
        return false
    }

    func requestCloseTerminalTab(id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        if requiresCloseConfirmation(for: tab) {
            terminalTabPendingClose = tab
        } else {
            closeTab(id: id)
        }
    }

    func duplicateTerminalTab(id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        openSession(tab.session)
    }

    func requestCloseOtherTerminalTabs(keeping id: UUID) {
        let others = tabs.filter { $0.id != id }
        guard !others.isEmpty else { return }
        if others.contains(where: { requiresCloseConfirmation(for: $0) }) {
            pendingCloseOtherTabsKeepingID = id
        } else {
            closeOtherTerminalTabs(keeping: id)
        }
    }

    func closeOtherTerminalTabs(keeping id: UUID) {
        pendingCloseOtherTabsKeepingID = nil
        // D17: 若保留目标在确认期间已退出或被替换，中止操作避免误清空剩余全部标签。
        guard tabs.contains(where: { $0.id == id }) else { return }
        let idsToClose = tabs.filter { $0.id != id }.map(\.id)
        for tabID in idsToClose {
            closeTab(id: tabID)
        }
        if tabs.contains(where: { $0.id == id }) {
            selectTerminalTab(id: id)
        }
    }

    func selectTab(atOneBasedIndex index: Int) {
        if let keyWindow = NSApp.keyWindow, keyWindow.title != HarmonyTermCore.appName {
            return
        }
        guard index >= 1 else { return }
        let totalCount = tabs.count + editorTabs.count
        guard totalCount > 0 else { return }

        let targetZeroBased: Int
        if index == 9 && totalCount > 9 {
            targetZeroBased = totalCount - 1
        } else if index <= totalCount {
            targetZeroBased = index - 1
        } else if index == 9 {
            targetZeroBased = totalCount - 1
        } else {
            return
        }

        if targetZeroBased < tabs.count {
            selectTerminalTab(id: tabs[targetZeroBased].id)
        } else {
            selectEditorTab(id: editorTabs[targetZeroBased - tabs.count].id)
        }
    }

    func selectRelativeTab(delta: Int) {
        if let keyWindow = NSApp.keyWindow, keyWindow.title != HarmonyTermCore.appName {
            return
        }
        let totalCount = tabs.count + editorTabs.count
        guard totalCount > 1 else { return }

        let currentIndex: Int
        if let activeEditorTabID, let idx = editorTabs.firstIndex(where: { $0.id == activeEditorTabID }) {
            currentIndex = tabs.count + idx
        } else if let activeTabID, let idx = tabs.firstIndex(where: { $0.id == activeTabID }) {
            currentIndex = idx
        } else {
            currentIndex = 0
        }

        let nextIndex = ((currentIndex + delta) % totalCount + totalCount) % totalCount
        if nextIndex < tabs.count {
            selectTerminalTab(id: tabs[nextIndex].id)
        } else {
            selectEditorTab(id: editorTabs[nextIndex - tabs.count].id)
        }
    }

    func confirmPendingMultilinePaste(_ pending: PendingMultilinePaste? = nil) {
        guard let target = pending ?? pendingMultilinePaste else { return }
        if pendingMultilinePaste?.id == target.id || pending == nil {
            pendingMultilinePaste = nil
        }
        guard !isScreenLocked, containsPane(target.pane) else { return }
        target.pane.performConfirmedPaste(target.text)
        requestFocusActiveTerminal()
    }

    func cancelPendingMultilinePaste() {
        pendingMultilinePaste = nil
        requestFocusActiveTerminal()
    }

    func adjustTerminalFontSize(delta: Double) {
        let next = min(max(10, themeManager.settings.fonts.terminalFontSize + delta), 28)
        guard next != themeManager.settings.fonts.terminalFontSize else { return }
        themeManager.settings.fonts.terminalFontSize = next
    }

    func resetTerminalFontSize() {
        let defaultSize = FontSettings().terminalFontSize
        guard themeManager.settings.fonts.terminalFontSize != defaultSize else { return }
        themeManager.settings.fonts.terminalFontSize = defaultSize
    }

    func handleCleanAutoClose(tabID: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let tab = tabs[index]
        if let survivingChild = tab.detachSplitPaneForPromotion() {
            clearPendingMultilinePaste(ifMatches: tab)
            survivingChild.isFilePanelVisible = tab.isFilePanelVisible
            tab.terminateProcess()
            survivingChild.onAutoCloseRequested = { [weak self, weak survivingChild] in
                guard let self, let survivingChild else { return }
                self.handleCleanAutoClose(tabID: survivingChild.id)
            }
            survivingChild.onFocusRequested = { [weak self] in
                self?.requestFocusActiveTerminal()
            }
            survivingChild.onSplitPaneClosed = { [weak self] closedPane in
                self?.clearPendingMultilinePaste(ifMatches: closedPane)
            }
            tabs[index] = survivingChild
            if pendingCloseOtherTabsKeepingID == tabID {
                pendingCloseOtherTabsKeepingID = survivingChild.id
            }
            if activeTabID == tabID {
                activeTabID = survivingChild.id
            }
            if survivingChild.isFilePanelVisible {
                _ = ensureFileManager(for: survivingChild.session.id)
            }
            updateAppNapAssertion()
            requestFocusActiveTerminal()
        } else {
            closeTab(id: tabID)
        }
    }

    func closeActiveTab() {
        if let activeEditorTabID {
            requestCloseEditorTab(id: activeEditorTabID)
            return
        }
        guard let activeTabID else { return }
        requestCloseTerminalTab(id: activeTabID)
    }

    func closeActiveTabOrWindow() {
        guard !isShuttingDown, !isInspectingQuit else { return }
        if let keyWindow = NSApp.keyWindow {
            // 若当前聚焦在 sheet 上或窗口正挂有模态 sheet（如恢复密钥展示页），交由 sheet 自身交互控制，禁止 ⌘W 穿透或绕过禁用关闭。
            if keyWindow.sheetParent != nil || keyWindow.attachedSheet != nil {
                return
            }
            if keyWindow.title != HarmonyTermCore.appName {
                if keyWindow.styleMask.contains(.closable) {
                    keyWindow.performClose(nil)
                }
                return
            }
        }
        guard !isScreenLocked else { return }
        if activeEditorTabID != nil || activeTabID != nil {
            closeActiveTab()
            return
        }
        NSApp.keyWindow?.performClose(nil)
    }

    func selectTerminalTab(id: UUID) {
        activeTabID = id
        activeEditorTabID = nil
        if let tab = tabs.first(where: { $0.id == id }),
           tab.session.protocolType == .ssh,
           tab.isFilePanelVisible {
            _ = ensureFileManager(for: tab.session.id)
        }
        requestFocusActiveTerminal()
    }

    func selectEditorTab(id: UUID) {
        activeEditorTabID = id
    }

    func openRemoteFileInEditor(sessionID: UUID, remotePath: String) {
        let normalized = SFTPPath.normalized(remotePath)
        if let existing = editorTabs.first(where: { $0.sessionID == sessionID && $0.remotePath == normalized }) {
            activeEditorTabID = existing.id
            return
        }
        guard let fm = ensureFileManager(for: sessionID) else { return }
        let tab = EditorTabModel(
            sessionID: sessionID,
            sessionTitle: fm.sessionTitle,
            remotePath: normalized,
            fileManager: fm,
            createBackupOnSave: themeManager.settings.editorCreateBackupOnSave
        )
        editorTabs.append(tab)
        activeEditorTabID = tab.id
        Task { @MainActor in
            await tab.load()
        }
    }

    func requestCloseEditorTab(id: UUID) {
        guard let tab = editorTabs.first(where: { $0.id == id }) else { return }
        if tab.isDirty {
            activeEditorTabID = id
            editorTabPendingClose = tab
            return
        }
        forceCloseEditorTab(id: id)
    }

    func forceCloseEditorTab(id: UUID) {
        guard let index = editorTabs.firstIndex(where: { $0.id == id }) else { return }
        let removed = editorTabs.remove(at: index)
        if editorTabPendingClose?.id == id {
            editorTabPendingClose = nil
        }
        if activeEditorTabID == id {
            if editorTabs.isEmpty {
                activeEditorTabID = nil
                isEditorFilePanelVisible = false
                requestFocusActiveTerminal()
            } else {
                let nextIndex = min(index, editorTabs.count - 1)
                activeEditorTabID = editorTabs[nextIndex].id
            }
        }
        cleanupUnusedFileManagerIfNeeded(for: removed.sessionID)
    }

    func saveActiveEditor() {
        guard let tab = activeEditorTab else { return }
        Task { @MainActor in
            _ = await tab.save()
        }
    }

    func reconnectTab(id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        reconnectPane(tab.focusedPane)
    }

    func reconnectPane(_ pane: TerminalTabModel) {
        guard !isShuttingDown else { return }
        if pane.session.protocolType == .ssh, credentialVault.vaultExists, !credentialVault.isUnlocked {
            unlockSheetMode = .unlock
            return
        }
        pane.reconnect(
            defaultKeepAlive: themeManager.settings.defaultKeepAlive,
            autoReconnectEnabled: themeManager.settings.autoReconnect
        )
        requestFocusActiveTerminal()
    }

    func applyCompactPromptToActivePane(depth: Int) {
        guard let pane = activeTab?.focusedPane else { return }
        pane.applyCompactPromptToLiveShell(depth: depth)
        requestFocusActiveTerminal()
    }

    func saveSession(_ session: Session, credentials: SessionCredentials? = nil, shouldModifyCredentials: Bool = false) {
        let oldSession = sessions.first(where: { $0.id == session.id })
        var updated = session
        updated.updatedAt = Date()
        if let idx = sessions.firstIndex(where: { $0.id == updated.id }) {
            sessions[idx] = updated
        } else {
            sessions.append(updated)
            expandGroupsForSession(updated)
        }
        persistSessions()

        if shouldModifyCredentials, credentialVault.isUnlocked {
            do {
                try credentialVault.setCredentials(credentials, for: updated.id)
                refreshVaultStatus()
            } catch {
                lastErrorMessage = "保存会话凭据失败：\(error.localizedDescription)"
            }
        }

        let updatedTitle = updated.name.isEmpty ? updated.displayAddress : updated.name
        for tab in tabs where tab.session.id == updated.id {
            tab.applyUpdatedSession(updated)
        }
        if let fm = fileManagersBySessionID[updated.id] {
            fm.sessionTitle = updatedTitle
        }

        let hasLiveConnection = tabs.contains(where: { $0.session.id == updated.id })
            || (fileManagersBySessionID[updated.id]?.isConnected == true)
        if hasLiveConnection,
           let oldSession,
           oldSession.hasConnectionRelevantChanges(comparedTo: updated) || shouldModifyCredentials {
            pendingSessionReconnectPrompt = updated
        }
    }

    func reconnectSessionAfterEdit(_ session: Session) {
        pendingSessionReconnectPrompt = nil
        var socketsToClose = Set<String>()
        if session.protocolType == .ssh {
            if let newSock = try? ControlPathManager.socketPath(for: session, ensureDirectory: false) {
                socketsToClose.insert(newSock)
            }
            for tab in tabs where tab.session.id == session.id {
                if let sock = tab.controlSocketPath {
                    socketsToClose.insert(sock)
                }
                if let childSock = tab.splitPane?.controlSocketPath {
                    socketsToClose.insert(childSock)
                }
            }
        }
        let shouldReconnectFileManager = (openDualPaneWindowCounts[session.id] ?? 0) > 0
            || tabs.contains(where: { $0.session.id == session.id && $0.isFilePanelVisible })
            || (activeEditorTab?.sessionID == session.id && isEditorFilePanelVisible)
        fileManagersBySessionID[session.id]?.disconnectImmediately()
        activeForwardIDs = activeForwardIDs.filter { id in
            portForwardRules.first(where: { $0.id == id })?.sessionID != session.id
        }

        let reg = controlMasterRegistry
        let socketList = Array(socketsToClose)
        let keepAlive = themeManager.settings.defaultKeepAlive
        let autoReconnect = themeManager.settings.autoReconnect

        Task { @MainActor [weak self] in
            if !socketList.isEmpty {
                await Task.detached(priority: .userInitiated) {
                    for sock in socketList {
                        reg.closeMaster(socketPath: sock)
                    }
                }.value
            }
            guard let self else { return }
            for tab in self.tabs where tab.session.id == session.id {
                tab.applyUpdatedSession(session)
                tab.reconnect(
                    defaultKeepAlive: keepAlive,
                    autoReconnectEnabled: autoReconnect
                )
                tab.splitPane?.reconnect(
                    defaultKeepAlive: keepAlive,
                    autoReconnectEnabled: autoReconnect
                )
            }
            if shouldReconnectFileManager, let fm = self.fileManagersBySessionID[session.id] {
                await fm.connectIfNeeded(navigateToHome: false)
            }
            self.requestFocusActiveTerminal()
        }
    }

    func importSessions(_ imported: [Session]) {
        guard !imported.isEmpty else { return }
        sessions.append(contentsOf: imported)
        persistSessions()
    }

    func deleteSession(id: UUID) {
        let removedSession = sessions.first(where: { $0.id == id })
        sessions.removeAll { $0.id == id }
        recentSessionIDs.removeAll { $0 == id }
        UserDefaults.standard.set(recentSessionIDs.map(\.uuidString), forKey: Self.recentSessionIDsDefaultsKey)
        persistSessions()
        if credentialVault.isUnlocked {
            try? credentialVault.setCredentials(nil, for: id)
            refreshVaultStatus()
        }

        let removedRules = portForwardRules.filter { $0.sessionID == id }
        if !removedRules.isEmpty {
            let activeRules = removedRules.filter { activeForwardIDs.contains($0.id) }
            for rule in removedRules {
                activeForwardIDs.remove(rule.id)
            }
            portForwardRules.removeAll { $0.sessionID == id }
            persistPortForwards()
            if !activeRules.isEmpty {
                var candidateSockets = candidateControlSocketPaths(for: id)
                if let removedSession,
                   removedSession.protocolType == .ssh,
                   let path = try? ControlPathManager.socketPath(for: removedSession, ensureDirectory: false),
                   !candidateSockets.contains(path) {
                    candidateSockets.append(path)
                }
                let reg = controlMasterRegistry
                Task.detached(priority: .utility) {
                    guard let sock = candidateSockets.first(where: { reg.checkMasterAlive(socketPath: $0) }) else {
                        return
                    }
                    for rule in activeRules {
                        try? PortForwardController.cancelForward(socketPath: sock, rule: rule)
                    }
                }
            }
        }
        for tab in tabs where tab.session.id == id {
            tab.isFilePanelVisible = false
        }
        if activeEditorTab?.sessionID == id {
            isEditorFilePanelVisible = false
        }
        cleanupUnusedFileManagerIfNeeded(for: id, force: true)
    }

    func duplicateSession(_ session: Session) {
        if session.protocolType == .ssh,
           session.authMethod != .agent,
           credentialVault.vaultExists,
           !credentialVault.isUnlocked {
            pendingSessionAfterUnlock = nil
            pendingDuplicateSessionAfterUnlock = session
            unlockSheetMode = .unlock
            return
        }
        performDuplicateSession(session)
    }

    private func performDuplicateSession(_ session: Session) {
        var copy = session
        copy.id = UUID()
        copy.name = "\(session.name) 副本"
        copy.externalId = nil
        copy.importSource = nil
        copy.createdAt = Date()
        copy.updatedAt = Date()
        sessions.append(copy)
        persistSessions()
        expandGroupsForSession(copy)

        if credentialVault.isUnlocked {
            do {
                try credentialVault.copyCredentials(from: session.id, to: copy.id)
                refreshVaultStatus()
            } catch {
                lastErrorMessage = "会话已复制，但复制已保存凭据失败：\(error.localizedDescription)"
            }
        }
    }

    func renameTerminalTab(id: UUID, customTitle: String?) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        tab.setCustomTitle(customTitle)
        requestFocusActiveTerminal()
    }

    func toggleFavorite(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[idx].isFavorite.toggle()
        sessions[idx].updatedAt = Date()
        persistSessions()
    }

    func showFindInActiveTerminal() {
        if let activeEditorTab {
            activeEditorTab.performFindAction(.showFindInterface)
            return
        }
        activeTab?.focusedPane.showFindPanel()
    }

    func clearActiveTerminal() {
        activeTab?.focusedPane.clearScreen()
    }

    // MARK: - 分屏、会话日志、端口转发与快捷命令

    func splitActiveTab(axis: TerminalSplitAxis) {
        guard let tab = activeTab else { return }
        activeEditorTabID = nil
        tab.split(axis: axis)
    }

    private func clearPendingMultilinePaste(ifMatches pane: TerminalTabModel) {
        if pendingMultilinePaste?.pane === pane {
            pendingMultilinePaste = nil
        }
    }

    func closeSplitPane(of tab: TerminalTabModel) {
        if let child = tab.splitPane {
            clearPendingMultilinePaste(ifMatches: child)
        }
        tab.closeSplitPane()
    }

    func closeActiveSplitPane() {
        guard let activeTab else { return }
        closeSplitPane(of: activeTab)
    }

    func toggleLogOnActivePane() {
        guard let pane = activeTab?.focusedPane else { return }
        if pane.isLogging {
            pane.stopSessionLog()
        } else {
            do {
                _ = try pane.startSessionLog()
            } catch {
                lastErrorMessage = "启动会话日志失败：\(error.localizedDescription)"
            }
        }
    }

    func portForwardRules(for sessionID: UUID) -> [PortForwardRule] {
        portForwardRules.filter { $0.sessionID == sessionID }
    }

    private func candidateControlSocketPaths(for sessionID: UUID) -> [String] {
        var candidates: [String] = []
        for tab in tabs where tab.session.id == sessionID {
            if let sock = tab.controlSocketPath, !candidates.contains(sock) {
                candidates.append(sock)
            }
            if let childSock = tab.splitPane?.controlSocketPath, !candidates.contains(childSock) {
                candidates.append(childSock)
            }
        }
        if let session = tabs.first(where: { $0.session.id == sessionID })?.session
            ?? sessions.first(where: { $0.id == sessionID }),
           session.protocolType == .ssh,
           let path = try? ControlPathManager.socketPath(for: session, ensureDirectory: false),
           !candidates.contains(path) {
            candidates.append(path)
        }
        return candidates
    }

    func resolveLiveControlSocketPath(for sessionID: UUID) async -> String? {
        let candidates = candidateControlSocketPaths(for: sessionID)
        guard !candidates.isEmpty else { return nil }
        let reg = controlMasterRegistry
        return await Task.detached(priority: .userInitiated) {
            candidates.first { reg.checkMasterAlive(socketPath: $0) }
        }.value
    }

    func checkAliveControlMaster(for sessionID: UUID) async -> Bool {
        await resolveLiveControlSocketPath(for: sessionID) != nil
    }

    func reconcileActiveForwards(for sessionID: UUID? = nil) async {
        let validRuleMap = Dictionary(portForwardRules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let targetIDs: [UUID] = activeForwardIDs.filter { ruleID in
            guard let rule = validRuleMap[ruleID] else { return true }
            if let sessionID {
                return rule.sessionID == sessionID
            }
            return true
        }
        guard !targetIDs.isEmpty else { return }

        var sessionIDsToCheck = Set<UUID>()
        for ruleID in targetIDs {
            if let rule = validRuleMap[ruleID] {
                sessionIDsToCheck.insert(rule.sessionID)
            } else {
                activeForwardIDs.remove(ruleID)
            }
        }

        var aliveBySession: [UUID: Bool] = [:]
        for sid in sessionIDsToCheck {
            aliveBySession[sid] = await checkAliveControlMaster(for: sid)
        }

        for ruleID in targetIDs {
            guard let rule = validRuleMap[ruleID] else {
                activeForwardIDs.remove(ruleID)
                continue
            }
            if aliveBySession[rule.sessionID] != true {
                activeForwardIDs.remove(ruleID)
            }
        }
    }

    func addPortForwardRule(_ rule: PortForwardRule) {
        portForwardRules.append(rule)
        persistPortForwards()
    }

    func deletePortForwardRule(id: UUID) async {
        let ruleToCancel = portForwardRules.first(where: { $0.id == id })
        let wasActive = activeForwardIDs.contains(id)
        activeForwardIDs.remove(id)
        portForwardRules.removeAll { $0.id == id }
        persistPortForwards()

        if wasActive, let ruleToCancel,
           let sock = await resolveLiveControlSocketPath(for: ruleToCancel.sessionID) {
            await Task.detached(priority: .userInitiated) {
                try? PortForwardController.cancelForward(socketPath: sock, rule: ruleToCancel)
            }.value
        }
    }

    func togglePortForward(_ rule: PortForwardRule) async throws {
        guard let sock = await resolveLiveControlSocketPath(for: rule.sessionID) else {
            activeForwardIDs.remove(rule.id)
            throw PortForwardError.missingControlSocket
        }
        let currentlyActive = activeForwardIDs.contains(rule.id)
        try await Task.detached(priority: .userInitiated) {
            if currentlyActive {
                try PortForwardController.cancelForward(socketPath: sock, rule: rule)
            } else {
                try PortForwardController.startForward(socketPath: sock, rule: rule)
            }
        }.value
        if currentlyActive {
            activeForwardIDs.remove(rule.id)
        } else {
            activeForwardIDs.insert(rule.id)
        }
    }

    func addQuickCommand(_ command: QuickCommand) {
        quickCommands.append(command)
        persistQuickCommands()
    }

    func deleteQuickCommand(id: UUID) {
        quickCommands.removeAll { $0.id == id }
        persistQuickCommands()
    }

    func sendQuickCommand(_ command: QuickCommand) {
        guard !isShuttingDown,
              let pane = activeTab?.focusedPane,
              case .connected = pane.connectionState else {
            return
        }
        activeEditorTabID = nil
        let hasInternalNewline = command.command.contains("\n") || command.command.contains("\r")
        if hasInternalNewline,
           pane.session.protocolType == .ssh,
           themeManager.settings.confirmMultilinePaste {
            pendingMultilinePaste = PendingMultilinePaste(pane: pane, text: command.payloadToSend)
            return
        }
        pane.sendText(command.payloadToSend)
    }

    private func loadM5Stores() {
        let pfResult = portForwardStore.loadSafely()
        portForwardRules = pfResult.items
        if let warning = pfResult.warningMessage, lastErrorMessage == nil {
            lastErrorMessage = warning
        }

        let qcResult = quickCommandStore.loadSafely()
        quickCommands = qcResult.items
        if let warning = qcResult.warningMessage, lastErrorMessage == nil {
            lastErrorMessage = warning
        }
    }

    private func persistPortForwards() {
        do {
            try portForwardStore.save(portForwardRules)
        } catch {
            lastErrorMessage = "保存端口转发规则失败：\(error.localizedDescription)"
        }
    }

    private func persistQuickCommands() {
        do {
            try quickCommandStore.save(quickCommands)
        } catch {
            lastErrorMessage = "保存快捷命令失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 主密码与锁屏控制

    var canUnlockWithTouchID: Bool {
        isVaultInitialized
            && isScreenLocked
            && themeManager.settings.touchIDUnlockEnabled
            && BiometricUnlockService.isAvailable()
            && (sealedSessionSecret?.isValid == true)
    }

    func setupMasterPassword(_ password: String) throws -> String {
        clearTouchIDSecret()
        let recoveryKey = try credentialVault.setupMasterPassword(password)
        handleUnlockSuccess(clearUnlockSheetMode: false)
        return recoveryKey
    }

    func unlockVault(masterPassword: String) throws {
        try credentialVault.unlock(masterPassword: masterPassword)
        clearTouchIDSecret()
        handleUnlockSuccess()
    }

    func unlockWithTouchID() async throws {
        guard let sealed = sealedSessionSecret, sealed.isValid else {
            throw VaultError.locked
        }
        let authenticated = try await BiometricUnlockService.authenticate(reason: "使用 Touch ID 解锁 HarmonyTerm 凭据保险库")
        guard authenticated else {
            throw VaultError.locked
        }
        try credentialVault.unlock(using: sealed)
        clearTouchIDSecret()
        handleUnlockSuccess()
    }

    func changeMasterPassword(current: String, new: String) throws {
        clearTouchIDSecret()
        try credentialVault.changeMasterPassword(current: current, new: new)
        lastUserActivityAt = Date()
        refreshVaultStatus()
    }

    func generateRecoveryKey(currentMasterPassword: String) throws -> String {
        let key = try credentialVault.generateRecoveryKey(currentMasterPassword: currentMasterPassword)
        lastUserActivityAt = Date()
        refreshVaultStatus()
        return key
    }

    func recoverMasterPassword(recoveryKey: String, newMasterPassword: String) throws -> String {
        clearTouchIDSecret()
        let nextRecoveryKey = try credentialVault.recoverMasterPassword(
            recoveryKey: recoveryKey,
            newMasterPassword: newMasterPassword
        )
        handleUnlockSuccess(clearUnlockSheetMode: false)
        return nextRecoveryKey
    }

    /// 从加密备份恢复凭据保险库：若当前已初始化保险库，须先强鉴权（主密码或 macOS 系统身份）、验证备份口令可解密，再断开全部活动连接并替换保险库。
    func restoreVaultFromBackup(
        backupURL: URL,
        backupMasterPassword: String,
        currentMasterPassword: String? = nil,
        requireSystemAuth: Bool = false
    ) async throws {
        if credentialVault.vaultExists {
            if isVaultUnlocked && !requireSystemAuth {
                try credentialVault.verifyMasterPassword(currentMasterPassword ?? "")
            } else {
                let authenticated = try await BiometricUnlockService.authenticateDeviceOwner(
                    reason: "验证 macOS 账户身份以从加密备份恢复并替换当前 HarmonyTerm 凭据保险库"
                )
                guard authenticated else {
                    throw BiometricUnlockError.failed("macOS 系统身份验证未通过")
                }
            }
            try credentialVault.verifyBackup(at: backupURL, masterPassword: backupMasterPassword)
            await teardownAllActiveSessionsForVaultReplacement()
        }
        clearTouchIDSecret()
        try credentialVault.restoreVaultFromBackup(backupURL: backupURL, masterPassword: backupMasterPassword)
        handleUnlockSuccess()
    }

    func clearTouchIDSecret() {
        sealedSessionSecret?.clear()
        sealedSessionSecret = nil
    }

    private func dismissAllTransientModals() {
        isPresentingQuickCommands = false
        isPresentingNewSessionSheet = false
        isPresentingImportSheet = false
        isPresentingCommandPalette = false
        isPresentingAboutSheet = false
        editingSession = nil
        portForwardingSession = nil
        pendingSessionReconnectPrompt = nil
        pendingMultilinePaste = nil
        editorTabPendingClose = nil
        terminalTabPendingClose = nil
        terminalTabPendingRename = nil
        pendingCloseOtherTabsKeepingID = nil
        unlockSheetMode = nil
    }

    func lockApp() {
        guard !isScreenLocked else {
            for window in NSApplication.shared.windows where window.attachedSheet == nil {
                window.makeFirstResponder(nil)
            }
            return
        }
        BiometricUnlockService.invalidateAvailabilityCache()
        pendingSavesByToken.removeAll()
        if themeManager.settings.touchIDUnlockEnabled && BiometricUnlockService.isAvailable() {
            sealedSessionSecret = credentialVault.exportSealedSessionSecret()
        } else {
            clearTouchIDSecret()
        }
        credentialVault.lock()
        refreshVaultStatus()
        if isVaultInitialized {
            dismissAllTransientModals()
            isScreenLocked = true
            for window in NSApplication.shared.windows {
                window.makeFirstResponder(nil)
            }
        }
    }

    /// 在重置或备份覆盖现有保险库前统一清场断开全部活动连接、编辑器、SFTP 面板与后台 ControlMaster，防止借操作绕过锁定。
    private func teardownAllActiveSessionsForVaultReplacement() async {
        dismissAllTransientModals()
        for pending in pendingPrompts {
            pending.completion(AskpassInteractiveAnswer(approved: false))
        }
        pendingPrompts.removeAll()
        pendingSavesByToken.removeAll()
        promptGenerationByToken.removeAll()
        pendingSessionAfterUnlock = nil
        pendingDuplicateSessionAfterUnlock = nil
        activeForwardIDs.removeAll()

        for fm in fileManagersBySessionID.values {
            fm.disconnectImmediately()
        }
        fileManagersBySessionID.removeAll()

        for window in NSApplication.shared.windows where window.title.hasPrefix("文件管理") {
            window.close()
        }
        openDualPaneWindowCounts.removeAll()

        editorTabs.removeAll()
        activeEditorTabID = nil
        isEditorFilePanelVisible = false

        for tab in tabs {
            tab.terminateProcess()
        }
        tabs.removeAll()
        activeTabID = nil

        let reg = controlMasterRegistry
        await Task.detached(priority: .userInitiated) {
            reg.closeAllMasters()
        }.value
        updateAppNapAssertion()
    }

    /// 强鉴权并安全重置保险库：验证主密码或 macOS 系统身份，先强制断开所有终端/编辑器/SFTP/Socket 防绕过，再自动加密归档旧文件后清除。
    func resetVaultSecurely(currentMasterPassword: String?, requireSystemAuth: Bool) async throws -> URL? {
        if isVaultUnlocked && !requireSystemAuth {
            try credentialVault.verifyMasterPassword(currentMasterPassword ?? "")
        } else {
            let authenticated = try await BiometricUnlockService.authenticateDeviceOwner(
                reason: "验证 macOS 账户身份以安全重置 HarmonyTerm 凭据保险库"
            )
            guard authenticated else {
                throw BiometricUnlockError.failed("macOS 系统身份验证未通过")
            }
        }

        await teardownAllActiveSessionsForVaultReplacement()

        clearTouchIDSecret()
        let backupURL = try credentialVault.resetVaultWithBackup()
        lastVaultBackupURL = backupURL
        isScreenLocked = false
        unlockSheetMode = nil
        refreshVaultStatus()
        return backupURL
    }

    func cancelPendingUnlock() {
        pendingSessionAfterUnlock = nil
        pendingDuplicateSessionAfterUnlock = nil
        unlockSheetMode = nil
        requestFocusActiveTerminal()
    }

    func presentUnlockOrSetup() {
        unlockSheetMode = credentialVault.vaultExists ? .unlock : .setup
    }

    private func refreshVaultStatus() {
        isVaultInitialized = credentialVault.vaultExists
        isVaultUnlocked = credentialVault.isUnlocked
        hasRecoveryKey = credentialVault.hasRecoveryKey
        savedCredentialCount = credentialVault.savedCredentialCount
    }

    private func handleUnlockSuccess(clearUnlockSheetMode: Bool = true) {
        BiometricUnlockService.invalidateAvailabilityCache()
        refreshVaultStatus()
        isScreenLocked = false
        if clearUnlockSheetMode {
            unlockSheetMode = nil
        }
        lastUserActivityAt = Date()

        for tab in tabs {
            tab.resumeDeferredReconnectIfNeeded(
                defaultKeepAlive: themeManager.settings.defaultKeepAlive,
                autoReconnectEnabled: themeManager.settings.autoReconnect
            )
        }

        if let pendingDuplicate = pendingDuplicateSessionAfterUnlock {
            pendingDuplicateSessionAfterUnlock = nil
            performDuplicateSession(pendingDuplicate)
            requestFocusActiveTerminal()
        } else if let pending = pendingSessionAfterUnlock {
            pendingSessionAfterUnlock = nil
            launchTab(for: pending)
        } else {
            requestFocusActiveTerminal()
        }
    }

    // MARK: - askpass 认证桥交互

    func answerActivePrompt(_ answer: AskpassInteractiveAnswer, promptID: UUID) {
        guard let index = pendingPrompts.firstIndex(where: { $0.id == promptID }) else { return }
        let current = pendingPrompts.remove(at: index)

        if !answer.approved {
            let cancelledToken = current.prompt.token
            let cancelledSessionID = current.prompt.sessionID

            revokeAskpassTicket(cancelledToken)

            var siblingPrompts: [PendingPromptItem] = []
            pendingPrompts.removeAll { item in
                if item.prompt.token == cancelledToken || item.prompt.sessionID == cancelledSessionID {
                    siblingPrompts.append(item)
                    return true
                }
                return false
            }
            for sibling in siblingPrompts {
                revokeAskpassTicket(sibling.prompt.token)
            }

            current.completion(answer)
            for sibling in siblingPrompts {
                sibling.completion(AskpassInteractiveAnswer(approved: false))
            }

            cancelPendingAuthentication(token: cancelledToken, sessionID: cancelledSessionID)
            requestFocusActiveTerminal()
        } else {
            current.completion(answer)
        }
    }

    private func cancelPendingAuthentication(
        token: String,
        sessionID: UUID,
        reason: String = "已取消身份验证"
    ) {
        for tab in tabs {
            if tab.askpassTicketToken == token
                || (tab.session.id == sessionID && tab.connectionState == .connecting) {
                tab.handleUserCancelledAuthentication(reason: reason)
            }
            if let child = tab.splitPane,
               child.askpassTicketToken == token
                || (child.session.id == sessionID && child.connectionState == .connecting) {
                child.handleUserCancelledAuthentication(reason: reason)
            }
        }
    }

    private func configureAskpassServer() {
        askpassServer.onInteractivePrompt = { [weak self] prompt, completion in
            Task { @MainActor [weak self] in
                guard let self else {
                    completion(AskpassInteractiveAnswer(approved: false))
                    return
                }
                self.pendingPrompts.append(
                    PendingPromptItem(id: prompt.id, prompt: prompt, completion: completion)
                )
            }
        }

        askpassServer.onPromptObserved = { [weak self] token, _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let nextGen = (self.promptGenerationByToken[token] ?? 0) + 1
                self.promptGenerationByToken[token] = nextGen
                // 如果再次触发交互，说明上一次待保存凭据未通过认证，丢弃它
                self.pendingSavesByToken.removeValue(forKey: token)
            }
        }

        askpassServer.onSaveCandidate = { [weak self] token, sessionID, kind, secret in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let gen = self.promptGenerationByToken[token] ?? 0
                self.pendingSavesByToken[token] = PendingCredentialSave(
                    generation: gen,
                    token: token,
                    sessionID: sessionID,
                    kind: kind,
                    secret: secret
                )
                self.schedulePendingCredentialCommit(token: token, expectedGeneration: gen)
            }
        }

        askpassServer.onPromptTimedOut = { [weak self] timedOutPromptID in
            Task { @MainActor [weak self] in
                guard let self,
                      let index = self.pendingPrompts.firstIndex(where: { $0.id == timedOutPromptID }) else {
                    return
                }
                let expired = self.pendingPrompts.remove(at: index)
                self.revokeAskpassTicket(expired.prompt.token, clearPendingSaves: true)
                self.cancelPendingAuthentication(
                    token: expired.prompt.token,
                    sessionID: expired.prompt.sessionID,
                    reason: "身份验证已超时"
                )
                self.requestFocusActiveTerminal()
            }
        }

        do {
            try askpassServer.start()
        } catch {
            lastErrorMessage = "启动认证桥服务失败：\(error.localizedDescription)"
        }
    }

    private func persistPendingCredential(_ candidate: PendingCredentialSave) {
        var existing = (try? credentialVault.credentials(for: candidate.sessionID)) ?? SessionCredentials()
        switch candidate.kind {
        case .password:
            existing.password = candidate.secret
        case .keyPassphrase:
            existing.keyPassphrase = candidate.secret
        default:
            pendingSavesByToken.removeValue(forKey: candidate.token)
            promptGenerationByToken.removeValue(forKey: candidate.token)
            return
        }
        do {
            try credentialVault.setCredentials(existing, for: candidate.sessionID)
            refreshVaultStatus()
        } catch {
            lastErrorMessage = "保存会话凭据失败：\(error.localizedDescription)"
        }
        pendingSavesByToken.removeValue(forKey: candidate.token)
        promptGenerationByToken.removeValue(forKey: candidate.token)
    }

    private func commitPendingSFTPCredentialIfNeeded(token: String) {
        guard let candidate = pendingSavesByToken[token],
              (promptGenerationByToken[token] ?? 0) == candidate.generation,
              credentialVault.isUnlocked,
              let fm = fileManagersBySessionID[candidate.sessionID],
              fm.isConnected,
              fm.lastConnectedAskpassToken == token else {
            return
        }
        persistPendingCredential(candidate)
    }

    private func schedulePendingCredentialCommit(token: String, expectedGeneration: Int) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let immediateCandidate = self.pendingSavesByToken[token],
               immediateCandidate.generation == expectedGeneration,
               (self.promptGenerationByToken[token] ?? 0) == expectedGeneration,
               self.credentialVault.isUnlocked,
               let immediateFM = self.fileManagersBySessionID[immediateCandidate.sessionID],
               immediateFM.isConnected,
               immediateFM.lastConnectedAskpassToken == token {
                self.persistPendingCredential(immediateCandidate)
                return
            }

            try? await Task.sleep(for: .seconds(2))
            for attempt in 0 ..< 20 {
                guard let candidate = self.pendingSavesByToken[token],
                      candidate.generation == expectedGeneration,
                      (self.promptGenerationByToken[token] ?? 0) == expectedGeneration,
                      self.credentialVault.isUnlocked else {
                    return
                }

                let matchingPanes = self.tabs.flatMap { tab -> [TerminalTabModel] in
                    var items = [tab]
                    if let child = tab.splitPane {
                        items.append(child)
                    }
                    return items
                }.filter { $0.askpassTicketToken == token }

                let fm = self.fileManagersBySessionID[candidate.sessionID]
                let terminalConnected = matchingPanes.contains { $0.connectionState == .connected }
                let sftpConnected = (fm?.isConnected == true && fm?.lastConnectedAskpassToken == token)

                if terminalConnected || sftpConnected {
                    self.persistPendingCredential(candidate)
                    return
                }

                let terminalConnecting = matchingPanes.contains { $0.connectionState == .connecting }
                let sftpConnecting = (fm?.isCurrentlyConnecting == true)
                guard (terminalConnecting || sftpConnecting), attempt < 19 else {
                    self.pendingSavesByToken.removeValue(forKey: token)
                    self.promptGenerationByToken.removeValue(forKey: token)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func makeAskpassConfig(for session: Session) -> AskpassLaunchConfig? {
        guard let helperPath = Bundle.main.url(forAuxiliaryExecutable: "harmony-askpass")?.path,
              FileManager.default.isExecutableFile(atPath: helperPath) else {
            return nil
        }
        let socketPath: String
        if let existing = askpassServer.socketPath {
            socketPath = existing
        } else if let started = try? askpassServer.start() {
            socketPath = started
        } else {
            return nil
        }
        let token = askpassServer.issueTicket(for: session)
        return AskpassLaunchConfig(
            executablePath: helperPath,
            socketPath: socketPath,
            token: token,
            askHostKeyConfirmation: session.hostKeyPolicy == .acceptNew
        )
    }

    private func revokeAskpassTicket(_ token: String, clearPendingSaves: Bool = true) {
        askpassServer.revokeTicket(token: token)
        var cancelledPrompts: [PendingPromptItem] = []
        pendingPrompts.removeAll { item in
            if item.prompt.token == token {
                cancelledPrompts.append(item)
                return true
            }
            return false
        }
        for item in cancelledPrompts {
            item.completion(AskpassInteractiveAnswer(approved: false))
        }
        if clearPendingSaves {
            pendingSavesByToken.removeValue(forKey: token)
            promptGenerationByToken.removeValue(forKey: token)
        }
    }

    // MARK: - 生命周期与监控

    private func startMonitoring() {
        themeManager.onSettingsSaveError = { [weak self] message in
            self?.lastErrorMessage = message
        }

        themeManager.onAppearanceOrThemeChanged = { [weak self] in
            guard let self else { return }
            self.lastUserActivityAt = Date()
            for tab in self.tabs {
                self.themeManager.applyToTerminalView(tab.terminalView)
                if let child = tab.splitPane {
                    self.themeManager.applyToTerminalView(child.terminalView)
                }
                tab.updatePolicies(
                    defaultKeepAlive: self.themeManager.settings.defaultKeepAlive,
                    autoReconnectEnabled: self.themeManager.settings.autoReconnect
                )
            }
        }

        networkMonitor.onRestored = { [weak self] in
            self?.handleNetworkOrSystemRestored()
        }
        networkMonitor.start()

        antiIdleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let now = Date()
                for tab in self.tabs {
                    tab.sendAntiIdleIfNeeded(now: now)
                }
            }
        }

        idleLockTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      self.credentialVault.isUnlocked,
                      !self.isScreenLocked else {
                    return
                }
                let lockOption = self.themeManager.settings.autoLockOption
                guard lockOption != .never else { return }
                let timeout = TimeInterval(lockOption.rawValue * 60)
                if Date().timeIntervalSince(self.lastUserActivityAt) >= timeout {
                    self.lockApp()
                }
            }
        }

        activityMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Date()
                if now.timeIntervalSince(self.lastUserActivityAt) >= 1.0 {
                    self.lastUserActivityAt = now
                }
                if event.type == .keyDown,
                   let pane = self.activeTab?.focusedPane,
                   pane.terminalView.window?.firstResponder === pane.terminalView {
                    pane.recordInputActivity(now: now)
                }
            }
            return event
        }

        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.themeManager.settings.autoLockOption != .never else { return }
                self.lockApp()
            }
        }

        screenLockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.themeManager.settings.autoLockOption != .never else { return }
                self.lockApp()
            }
        }

        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.shutdownAllConnections()
            }
        }
    }

    func inspectQuitSummaryAsync() async -> QuitCheckSummary {
        isInspectingQuit = true
        defer { isInspectingQuit = false }
        let reg = controlMasterRegistry
        let liveCount = await Task.detached(priority: .userInitiated) {
            reg.liveSocketPaths().count
        }.value
        // D20: 在异步探测 socket 之后重新采集编辑器脏态与传输状态，避免探测期间产生的新修改被漏检。
        let dirtyEditors = editorTabs.filter(\.isDirty).count
        let activeTransfers = fileManagersBySessionID.values.filter(\.hasActiveTransfers).count
        return QuitCheckSummary(
            liveControlSocketCount: liveCount,
            dirtyEditorCount: dirtyEditors,
            activeTransferCount: activeTransfers
        )
    }

    private func prepareShutdownOnMainActor() {
        guard !hasCompletedShutdown else { return }
        isShuttingDown = true
        hasCompletedShutdown = true
        networkMonitor.stop()
        antiIdleTimer?.invalidate()
        antiIdleTimer = nil
        idleLockTimer?.invalidate()
        idleLockTimer = nil
        if let activityMonitor {
            NSEvent.removeMonitor(activityMonitor)
            self.activityMonitor = nil
        }
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
        if let screenLockObserver {
            DistributedNotificationCenter.default().removeObserver(screenLockObserver)
            self.screenLockObserver = nil
        }
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
            self.terminateObserver = nil
        }
        for pending in pendingPrompts {
            pending.completion(AskpassInteractiveAnswer(approved: false))
        }
        pendingPrompts.removeAll()
        askpassServer.stop()
        clearTouchIDSecret()
        credentialVault.lock()
        activeForwardIDs.removeAll()
        for fm in fileManagersBySessionID.values {
            fm.disconnectImmediately()
        }
        fileManagersBySessionID.removeAll()
        for tab in tabs {
            tab.terminateProcess()
        }
        if let activity = appNapActivity {
            ProcessInfo.processInfo.endActivity(activity)
            appNapActivity = nil
        }
    }

    func shutdownAllConnectionsAsync() async {
        prepareShutdownOnMainActor()
        guard !hasClosedControlMasters, !isClosingControlMasters else { return }
        isClosingControlMasters = true
        let reg = controlMasterRegistry
        await Task.detached(priority: .userInitiated) {
            reg.closeAllMasters()
        }.value
        isClosingControlMasters = false
        hasClosedControlMasters = true
    }

    func shutdownAllConnections() {
        prepareShutdownOnMainActor()
        guard !hasClosedControlMasters else { return }
        hasClosedControlMasters = true
        controlMasterRegistry.closeAllMasters()
    }

    private func handleNetworkOrSystemRestored() {
        guard themeManager.settings.autoReconnect else { return }
        for tab in tabs {
            tab.triggerImmediateReconnectIfDisconnected(
                defaultKeepAlive: themeManager.settings.defaultKeepAlive,
                autoReconnectEnabled: true
            )
        }
    }

    private func updateAppNapAssertion() {
        if tabs.isEmpty {
            if let activity = appNapActivity {
                ProcessInfo.processInfo.endActivity(activity)
                appNapActivity = nil
            }
        } else if appNapActivity == nil {
            appNapActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                reason: "HarmonyTerm active terminal sessions"
            )
        }
    }
}
