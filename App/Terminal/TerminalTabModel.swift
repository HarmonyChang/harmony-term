import AppKit
import HarmonyTermCore
import os
import SwiftTerm

/// 终端连接状态。
enum ConnectionState: Equatable {
    case connecting
    case connected
    case reconnecting(attempt: Int, maxAttempts: Int, remainingSeconds: Int)
    case disconnected(exitCode: Int32?, message: String?)

    var label: String {
        switch self {
        case .connecting:
            return "连接中"
        case .connected:
            return "已连接"
        case let .reconnecting(attempt, maxAttempts, remainingSeconds):
            return remainingSeconds > 0
                ? "重连中（\(attempt)/\(maxAttempts) · \(remainingSeconds)s）"
                : "重连中（\(attempt)/\(maxAttempts)）"
        case let .disconnected(exitCode, _):
            if let exitCode, exitCode != 0 {
                return "已断开（\(exitCode)）"
            }
            return "已断开"
        }
    }

    var isAlive: Bool {
        switch self {
        case .connecting, .connected:
            return true
        case .reconnecting, .disconnected:
            return false
        }
    }
}

enum TerminalSplitAxis: String, Sendable {
    case horizontal
    case vertical
}

/// 单个终端标签页模型，持久化持有自己的 LocalProcessTerminalView 实例，并支持分屏与会话日志。
@Observable
@MainActor
final class TerminalTabModel: Identifiable {
    let id = UUID()
    var session: Session
    var title: String
    private(set) var defaultTitle: String
    private(set) var customTitle: String?
    var hasCustomTitle: Bool { customTitle != nil }
    var dynamicShellTitle: String?
    let instanceNumber: Int
    var connectionState: ConnectionState = .connecting
    var cols: Int = 80
    var rows: Int = 25
    var currentDirectory: String?
    var controlSocketPath: String?
    var isManuallyClosed = false
    @ObservationIgnored var lastInputAt: Date = Date()
    var isSplitChild: Bool
    var splitPane: TerminalTabModel?
    var splitAxis: TerminalSplitAxis = .horizontal
    var splitRatio: CGFloat = 0.5
    var isSecondaryPaneFocused: Bool = false
    var isFilePanelVisible: Bool = false

    var isLogging: Bool = false
    var activeLogFileURL: URL?

    var onAutoCloseRequested: (@MainActor () -> Void)?
    var onFocusRequested: (@MainActor () -> Void)?

    let terminalView: LocalProcessTerminalView
    private weak var registry: ControlMasterRegistry?
    private weak var themeManager: ThemeManager?
    private let askpassConfigProvider: (@MainActor (Session) -> AskpassLaunchConfig?)?
    private let askpassTicketRevoker: (@MainActor (String) -> Void)?
    private let onDirectoryChanged: (@MainActor (UUID, String?) -> Void)?
    private let canAutoReconnectNow: (@MainActor () -> Bool)?
    private(set) var askpassTicketToken: String?
    private var defaultKeepAlive: KeepAliveConfig
    private var hasStartedOnce = false
    @ObservationIgnored private var hasReceivedUserInput = false
    private var isRestartingProcess = false
    private var authCancelledByUser = false
    private var authAbortReason: String = "已取消身份验证"
    private var hasDeferredReconnectUntilUnlock = false
    private var isShowingCountdownLine = false
    private var launchGeneration: Int = 0
    private var launchedWithCompactPromptWrapper = false
    private(set) var hasFallenBackFromCompactPrompt = false
    private var connectedAt: Date?
    private var reconnectPolicy = TerminalReconnectPolicy()
    private var reconnectTask: Task<Void, Never>?
    private var connectionVerificationTask: Task<Void, Never>?
    private var autoReconnectEnabled: Bool
    @ObservationIgnored private var logFlusher: SessionLogFlusher?
    @ObservationIgnored private var logFlushTimer: Timer?

    init(
        session: Session,
        instanceNumber: Int = 1,
        defaultKeepAlive: KeepAliveConfig,
        autoReconnectEnabled: Bool,
        registry: ControlMasterRegistry,
        themeManager: ThemeManager,
        isSplitChild: Bool = false,
        askpassConfigProvider: (@MainActor (Session) -> AskpassLaunchConfig?)? = nil,
        askpassTicketRevoker: (@MainActor (String) -> Void)? = nil,
        onDirectoryChanged: (@MainActor (UUID, String?) -> Void)? = nil,
        canAutoReconnectNow: (@MainActor () -> Bool)? = nil,
        onAutoCloseRequested: (@MainActor () -> Void)? = nil,
        onFocusRequested: (@MainActor () -> Void)? = nil
    ) {
        self.session = session
        self.instanceNumber = max(1, instanceNumber)
        let baseName = session.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? session.displayAddress
            : session.name
        let formattedTitle = TabTitleAllocator.formattedTitle(baseName: baseName, instanceNumber: self.instanceNumber)
        self.defaultTitle = formattedTitle
        self.customTitle = nil
        self.title = formattedTitle
        self.defaultKeepAlive = defaultKeepAlive
        self.autoReconnectEnabled = autoReconnectEnabled
        self.registry = registry
        self.themeManager = themeManager
        self.isSplitChild = isSplitChild
        self.askpassConfigProvider = askpassConfigProvider
        self.askpassTicketRevoker = askpassTicketRevoker
        self.onDirectoryChanged = onDirectoryChanged
        self.canAutoReconnectNow = canAutoReconnectNow
        self.onAutoCloseRequested = onAutoCloseRequested
        self.onFocusRequested = onFocusRequested

        let tv = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        self.terminalView = tv
        tv.processDelegate = self
        themeManager.applyToTerminalView(tv)
    }

    isolated deinit {
        logFlushTimer?.invalidate()
        logFlusher?.stopAndCleanup()
        reconnectTask?.cancel()
        connectionVerificationTask?.cancel()
    }

    var effectiveKeepAlive: KeepAliveConfig {
        session.keepAlive ?? defaultKeepAlive
    }

    var keepAliveSummary: String {
        guard session.protocolType == .ssh else { return "本地" }
        let interval = effectiveKeepAlive.serverAliveInterval
        return interval > 0 ? "保活 \(interval)s" : "保活 关闭"
    }

    var effectivePromptDirectoryTrimDepth: Int {
        let raw = session.promptDirectoryTrimDepth
            ?? themeManager?.settings.promptDirectoryTrimDepth
            ?? PromptDirectoryTrimOption.keep2.rawValue
        return PromptDirectoryTrimOption.normalized(depth: raw).rawValue
    }

    func applyCompactPromptToLiveShell(depth: Int) {
        guard case .connected = connectionState else { return }
        sendText(SSHCommandBuilder.liveCompactPromptShellCommand(depth: depth))
    }

    var focusedPane: TerminalTabModel {
        if isSecondaryPaneFocused, let splitPane {
            return splitPane
        }
        return self
    }

    func split(axis: TerminalSplitAxis) {
        guard !isSplitChild else { return }
        splitAxis = axis
        if splitPane == nil, let registry, let themeManager {
            let child = TerminalTabModel(
                session: session,
                instanceNumber: instanceNumber,
                defaultKeepAlive: defaultKeepAlive,
                autoReconnectEnabled: autoReconnectEnabled,
                registry: registry,
                themeManager: themeManager,
                isSplitChild: true,
                askpassConfigProvider: askpassConfigProvider,
                askpassTicketRevoker: askpassTicketRevoker,
                onDirectoryChanged: onDirectoryChanged,
                canAutoReconnectNow: canAutoReconnectNow,
                onAutoCloseRequested: { [weak self] in
                    guard let self else { return }
                    self.closeSplitPane()
                    self.onFocusRequested?()
                },
                onFocusRequested: onFocusRequested
            )
            splitPane = child
            isSecondaryPaneFocused = true
            child.startIfNeeded(defaultKeepAlive: defaultKeepAlive, autoReconnectEnabled: autoReconnectEnabled)
        }
    }

    func closeSplitPane() {
        splitPane?.terminateProcess()
        splitPane = nil
        isSecondaryPaneFocused = false
        splitRatio = 0.5
    }

    func updateSplitRatio(_ ratio: CGFloat) {
        splitRatio = min(max(0.2, ratio), 0.8)
    }

    func resetSplitRatio() {
        splitRatio = 0.5
    }

    func detachSplitPaneForPromotion() -> TerminalTabModel? {
        guard let child = splitPane else { return nil }
        splitPane = nil
        isSecondaryPaneFocused = false
        child.isSplitChild = false
        return child
    }

    @discardableResult
    func startSessionLog() throws -> URL {
        if isLogging, let existing = activeLogFileURL {
            return existing
        }
        let writer = try SessionLogWriter(
            sessionName: title,
            sessionAddress: session.displayAddress,
            stripANSI: true
        )
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("ht-log-\(id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        let flusher = SessionLogFlusher(staging: staging, writer: writer)
        self.logFlusher = flusher
        self.activeLogFileURL = writer.fileURL
        self.isLogging = true

        terminalView.setHostLogging(directory: staging.path)
        terminalView.setProcessOutputHandler {
            flusher.scheduleFlush()
        }
        logFlushTimer?.invalidate()
        logFlushTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { _ in
            flusher.scheduleFlush()
        }
        return writer.fileURL
    }

    func stopSessionLog() {
        guard isLogging || logFlusher != nil else { return }
        terminalView.setHostLogging(directory: nil)
        terminalView.setProcessOutputHandler(nil)
        logFlushTimer?.invalidate()
        logFlushTimer = nil
        logFlusher?.stopAndCleanup()
        logFlusher = nil
        isLogging = false
    }

    func setCustomTitle(_ rawTitle: String?) {
        let trimmed = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            customTitle = nil
            title = defaultTitle
        } else {
            customTitle = trimmed
            title = trimmed
        }
    }

    func applyUpdatedSession(_ updated: Session) {
        let promptTrimChanged = session.promptDirectoryTrimDepth != updated.promptDirectoryTrimDepth
        session = updated
        if promptTrimChanged {
            hasFallenBackFromCompactPrompt = false
        }
        let baseName = updated.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? updated.displayAddress
            : updated.name
        defaultTitle = TabTitleAllocator.formattedTitle(baseName: baseName, instanceNumber: instanceNumber)
        title = customTitle ?? defaultTitle
        splitPane?.applyUpdatedSession(updated)
    }

    func updatePolicies(defaultKeepAlive: KeepAliveConfig, autoReconnectEnabled: Bool) {
        self.defaultKeepAlive = defaultKeepAlive
        self.autoReconnectEnabled = autoReconnectEnabled
        splitPane?.updatePolicies(defaultKeepAlive: defaultKeepAlive, autoReconnectEnabled: autoReconnectEnabled)
    }

    func startIfNeeded(defaultKeepAlive: KeepAliveConfig, autoReconnectEnabled: Bool) {
        guard !hasStartedOnce else { return }
        hasStartedOnce = true
        self.autoReconnectEnabled = autoReconnectEnabled
        launchProcess(defaultKeepAlive: defaultKeepAlive)
    }

    func reconnect(defaultKeepAlive: KeepAliveConfig, autoReconnectEnabled: Bool) {
        cancelAutoReconnect()
        connectionVerificationTask?.cancel()
        connectionVerificationTask = nil
        isManuallyClosed = false
        hasDeferredReconnectUntilUnlock = false
        hasFallenBackFromCompactPrompt = false
        reconnectPolicy.resetForManualReconnect()
        self.autoReconnectEnabled = autoReconnectEnabled
        if terminalView.process.running {
            isRestartingProcess = true
            terminalView.terminate()
        }
        defer { isRestartingProcess = false }
        terminalView.feed(text: "\r\n\u{1B}[36m[HarmonyTerm]\u{1B}[0m 正在重新连接...\r\n")
        launchProcess(defaultKeepAlive: defaultKeepAlive)
    }

    func triggerImmediateReconnectIfDisconnected(defaultKeepAlive: KeepAliveConfig, autoReconnectEnabled: Bool) {
        guard canAutoReconnectNow?() ?? true else { return }
        if session.protocolType == .ssh,
           case let .reconnecting(attempt, maxAttempts, _) = connectionState,
           reconnectPolicy.shouldAcceleratePendingReconnect(
               isCurrentlyReconnecting: true,
               isManuallyClosed: isManuallyClosed
           ) {
            self.autoReconnectEnabled = autoReconnectEnabled
            reconnectTask?.cancel()
            reconnectTask = nil
            if isShowingCountdownLine {
                isShowingCountdownLine = false
                terminalView.feed(text: "\r\u{1B}[2K\u{1B}[36m[HarmonyTerm]\u{1B}[0m 网络已恢复，正在尝试第 \(attempt)/\(maxAttempts) 次重连...\r\n")
            }
            launchProcess(defaultKeepAlive: defaultKeepAlive)
        }
        splitPane?.triggerImmediateReconnectIfDisconnected(
            defaultKeepAlive: defaultKeepAlive,
            autoReconnectEnabled: autoReconnectEnabled
        )
    }

    func resumeDeferredReconnectIfNeeded(defaultKeepAlive: KeepAliveConfig, autoReconnectEnabled: Bool) {
        if hasDeferredReconnectUntilUnlock,
           !isManuallyClosed,
           session.protocolType == .ssh,
           autoReconnectEnabled,
           !terminalView.process.running {
            hasDeferredReconnectUntilUnlock = false
            self.autoReconnectEnabled = autoReconnectEnabled
            terminalView.feed(text: "\r\n\u{1B}[36m[HarmonyTerm]\u{1B}[0m 已解锁，正在恢复中断连接...\r\n")
            launchProcess(defaultKeepAlive: defaultKeepAlive)
        }
        splitPane?.resumeDeferredReconnectIfNeeded(
            defaultKeepAlive: defaultKeepAlive,
            autoReconnectEnabled: autoReconnectEnabled
        )
    }

    func cancelAutoReconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        hasDeferredReconnectUntilUnlock = false
        reconnectPolicy.markCancelledByUser()
        if case .reconnecting = connectionState {
            if isShowingCountdownLine {
                isShowingCountdownLine = false
                terminalView.feed(text: "\r\u{1B}[2K\u{1B}[33m[HarmonyTerm]\u{1B}[0m 已取消自动重连。\r\n")
            }
            connectionState = .disconnected(exitCode: nil, message: "已取消自动重连")
        }
    }

    func recordInputActivity(now: Date = Date()) {
        hasReceivedUserInput = true
        lastInputAt = now
    }

    func sendAntiIdleIfNeeded(now: Date = Date()) {
        if session.protocolType == .ssh,
           case .connected = connectionState,
           effectiveKeepAlive.antiIdleEnabled {
            let interval = TimeInterval(max(15, effectiveKeepAlive.antiIdleIntervalSeconds))
            if now.timeIntervalSince(lastInputAt) >= interval {
                writeRawText(effectiveKeepAlive.antiIdlePayload)
                lastInputAt = now
            }
        }
        splitPane?.sendAntiIdleIfNeeded(now: now)
    }

    func sendText(_ text: String) {
        recordInputActivity()
        writeRawText(text)
    }

    private func writeRawText(_ text: String) {
        let bytes = Array(text.utf8)
        terminalView.send(data: bytes[...])
    }

    func clearScreen() {
        terminalView.send(data: Array("\u{0C}".utf8)[...])
    }

    func showFindPanel() {
        let item = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        terminalView.performFindPanelAction(item)
    }

    func terminateProcess() {
        isManuallyClosed = true
        hasDeferredReconnectUntilUnlock = false
        cancelAutoReconnect()
        connectionVerificationTask?.cancel()
        connectionVerificationTask = nil
        stopSessionLog()
        splitPane?.terminateProcess()
        splitPane = nil
        if let token = askpassTicketToken {
            askpassTicketRevoker?(token)
            askpassTicketToken = nil
        }
        if terminalView.process.running {
            terminalView.terminate()
        }
    }

    func handleUserCancelledAuthentication(reason: String = "已取消身份验证") {
        authCancelledByUser = true
        authAbortReason = reason
        hasDeferredReconnectUntilUnlock = false
        reconnectTask?.cancel()
        reconnectTask = nil
        connectionVerificationTask?.cancel()
        connectionVerificationTask = nil
        reconnectPolicy.markCancelledByUser()
        if let token = askpassTicketToken {
            askpassTicketRevoker?(token)
            askpassTicketToken = nil
        }
        connectionState = .disconnected(exitCode: nil, message: reason)
        terminalView.feed(text: "\r\n\u{1B}[33m[HarmonyTerm]\u{1B}[0m \(reason)。\r\n")
        if terminalView.process.running {
            terminalView.terminate()
        }
    }

    private func launchProcess(defaultKeepAlive: KeepAliveConfig) {
        self.defaultKeepAlive = defaultKeepAlive
        authCancelledByUser = false
        authAbortReason = "已取消身份验证"
        hasDeferredReconnectUntilUnlock = false
        isShowingCountdownLine = false
        launchedWithCompactPromptWrapper = false
        connectedAt = nil
        launchGeneration &+= 1
        let currentGeneration = launchGeneration
        connectionVerificationTask?.cancel()
        connectionVerificationTask = nil
        hasReceivedUserInput = false
        connectionState = .connecting
        lastInputAt = Date()
        if let oldToken = askpassTicketToken {
            askpassTicketRevoker?(oldToken)
            askpassTicketToken = nil
        }
        do {
            let askpassConfig = session.protocolType == .ssh ? askpassConfigProvider?(session) : nil
            askpassTicketToken = askpassConfig?.token
            let trimDepth = hasFallenBackFromCompactPrompt ? 0 : effectivePromptDirectoryTrimDepth
            let spec = try SSHCommandBuilder.buildLaunchSpec(
                for: session,
                defaultKeepAlive: defaultKeepAlive,
                askpassConfig: askpassConfig,
                promptDirectoryTrimDepth: trimDepth
            )
            launchedWithCompactPromptWrapper = spec.usedCompactPromptWrapper
            if let socketPath = spec.controlSocketPath {
                controlSocketPath = socketPath
                registry?.register(socketPath: socketPath)
            }
            terminalView.startProcess(
                executable: spec.executable,
                args: spec.arguments,
                environment: spec.environment,
                execName: nil,
                currentDirectory: spec.workingDirectory
            )
            if session.protocolType == .localShell {
                connectionState = .connected
                reconnectPolicy.markConnectionEstablished()
            } else {
                startSSHConnectionVerification(generation: currentGeneration)
            }
        } catch {
            connectionState = .disconnected(exitCode: -1, message: error.localizedDescription)
            terminalView.feed(text: "\r\n启动进程失败：\(error.localizedDescription)\r\n")
        }
    }

    private func startSSHConnectionVerification(generation: Int) {
        connectionVerificationTask?.cancel()
        connectionVerificationTask = Task { @MainActor [weak self] in
            var tick = 0
            while true {
                let intervalSeconds = tick < 120 ? 1 : 3
                tick += 1
                try? await Task.sleep(for: .seconds(intervalSeconds))
                guard let self,
                      !Task.isCancelled,
                      generation == self.launchGeneration,
                      !self.isManuallyClosed,
                      self.terminalView.process.running else {
                    return
                }
                guard case .connecting = self.connectionState else {
                    return
                }
                if let sock = self.controlSocketPath,
                   FileManager.default.fileExists(atPath: sock),
                   let reg = self.registry {
                    let isAlive = await Task.detached(priority: .utility) {
                        reg.checkMasterAlive(socketPath: sock)
                    }.value
                    guard generation == self.launchGeneration,
                          !self.isManuallyClosed,
                          self.terminalView.process.running else {
                        return
                    }
                    if isAlive {
                        self.markSSHConnectedIfStillRunning(generation: generation)
                        return
                    }
                }
            }
        }
    }

    private func markSSHConnectedIfStillRunning(generation: Int) {
        guard generation == launchGeneration,
              !isManuallyClosed,
              terminalView.process.running else {
            return
        }
        connectionState = .connected
        connectedAt = Date()
        reconnectPolicy.markConnectionEstablished()
        connectionVerificationTask?.cancel()
        connectionVerificationTask = nil
    }
}

extension TerminalTabModel: LocalProcessTerminalViewDelegate {
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        cols = newCols
        rows = newRows
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, self.dynamicShellTitle != trimmed {
            self.dynamicShellTitle = trimmed
        }
        if session.protocolType == .ssh,
           terminalView.process.running,
           case .connecting = connectionState {
            markSSHConnectedIfStillRunning(generation: launchGeneration)
        }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        if currentDirectory != directory {
            currentDirectory = directory
            onDirectoryChanged?(session.id, directory)
        }
        if session.protocolType == .ssh,
           terminalView.process.running,
           case .connecting = connectionState {
            markSSHConnectedIfStillRunning(generation: launchGeneration)
        }
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard !isManuallyClosed, !isRestartingProcess, !terminalView.process.running else { return }
        connectionVerificationTask?.cancel()
        connectionVerificationTask = nil

        if authCancelledByUser {
            connectionState = .disconnected(exitCode: exitCode, message: authAbortReason)
            return
        }

        let isEarlyStartupExit = connectedAt.map { Date().timeIntervalSince($0) < 3.0 } ?? true
        if session.protocolType == .ssh,
           launchedWithCompactPromptWrapper,
           !hasFallenBackFromCompactPrompt,
           !hasReceivedUserInput,
           isEarlyStartupExit,
           let code = exitCode,
           code != 0 {
            if code != 255 {
                fallbackFromCompactPromptWrapper()
                return
            }
            if let sock = controlSocketPath, let reg = registry {
                let generation = launchGeneration
                Task { @MainActor [weak self] in
                    let alive = await Task.detached(priority: .utility) {
                        reg.checkMasterAlive(socketPath: sock)
                    }.value
                    guard let self,
                          generation == self.launchGeneration,
                          !self.isManuallyClosed,
                          !self.isRestartingProcess,
                          !self.terminalView.process.running else {
                        return
                    }
                    if alive {
                        self.fallbackFromCompactPromptWrapper()
                    } else {
                        self.handleNormalProcessTermination(exitCode: exitCode)
                    }
                }
                return
            }
        }

        handleNormalProcessTermination(exitCode: exitCode)
    }

    private func fallbackFromCompactPromptWrapper() {
        hasFallenBackFromCompactPrompt = true
        launchedWithCompactPromptWrapper = false
        terminalView.feed(text: "\r\n\u{1B}[33m[HarmonyTerm]\u{1B}[0m 远端环境不支持自动精简目录提示符，已自动切换为标准登录模式...\r\n")
        launchProcess(defaultKeepAlive: defaultKeepAlive)
    }

    private func handleNormalProcessTermination(exitCode: Int32?) {
        let disposition = reconnectPolicy.handleProcessTermination(
            protocolType: session.protocolType,
            exitCode: exitCode,
            isManuallyClosed: isManuallyClosed,
            autoReconnectEnabled: autoReconnectEnabled,
            hasReceivedUserInput: hasReceivedUserInput,
            secondsSinceLastInput: Date().timeIntervalSince(lastInputAt)
        )

        switch disposition {
        case .autoClose:
            stopSessionLog()
            connectionState = .disconnected(exitCode: exitCode, message: nil)
            onAutoCloseRequested?()

        case let .scheduleReconnect(attempt, maxAttempts, delay):
            if !(canAutoReconnectNow?() ?? true) {
                hasDeferredReconnectUntilUnlock = true
                connectionState = .disconnected(exitCode: exitCode, message: "锁屏期间连接已断开，解锁后自动重连")
                terminalView.feed(text: "\r\n\u{1B}[33m[HarmonyTerm]\u{1B}[0m 锁屏期间连接已断开，解锁后将自动恢复第 \(attempt)/\(maxAttempts) 次重连。\r\n")
                return
            }

            let totalSeconds = max(1, Int(delay.rounded()))
            connectionState = .reconnecting(attempt: attempt, maxAttempts: maxAttempts, remainingSeconds: totalSeconds)
            isShowingCountdownLine = true
            terminalView.feed(text: "\r\n\u{1B}[33m[HarmonyTerm]\u{1B}[0m 连接中断，将在 \(totalSeconds) 秒后尝试第 \(attempt)/\(maxAttempts) 次重连...")

            reconnectTask?.cancel()
            reconnectTask = Task { @MainActor [weak self] in
                var remaining = totalSeconds
                while remaining > 0 {
                    do {
                        try await Task.sleep(for: .seconds(1))
                    } catch {
                        return
                    }
                    guard let self, !Task.isCancelled, !self.isManuallyClosed else { return }
                    if !(self.canAutoReconnectNow?() ?? true) {
                        self.hasDeferredReconnectUntilUnlock = true
                        self.isShowingCountdownLine = false
                        self.connectionState = .disconnected(exitCode: exitCode, message: "锁屏期间连接已断开，解锁后自动重连")
                        self.terminalView.feed(text: "\r\u{1B}[2K\u{1B}[33m[HarmonyTerm]\u{1B}[0m 锁屏期间连接已断开，解锁后将自动恢复第 \(attempt)/\(maxAttempts) 次重连。\r\n")
                        return
                    }
                    remaining -= 1
                    if remaining > 0 {
                        self.connectionState = .reconnecting(attempt: attempt, maxAttempts: maxAttempts, remainingSeconds: remaining)
                        self.terminalView.feed(text: "\r\u{1B}[2K\u{1B}[33m[HarmonyTerm]\u{1B}[0m 连接中断，将在 \(remaining) 秒后尝试第 \(attempt)/\(maxAttempts) 次重连...")
                    }
                }
                guard let self, !Task.isCancelled, !self.isManuallyClosed else { return }
                self.isShowingCountdownLine = false
                self.terminalView.feed(text: "\r\u{1B}[2K\u{1B}[36m[HarmonyTerm]\u{1B}[0m 正在尝试第 \(attempt)/\(maxAttempts) 次重连...\r\n")
                self.launchProcess(defaultKeepAlive: self.defaultKeepAlive)
            }

        case let .stayDisconnected(code, message, exhaustedRetries):
            connectionState = .disconnected(exitCode: code, message: message)
            if exhaustedRetries {
                terminalView.feed(text: "\r\n\u{1B}[31m[HarmonyTerm]\u{1B}[0m 连续重连失败 \(reconnectPolicy.maxAttempts) 次，已停止自动重连。\r\n")
            }
        }
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        connectionState = .disconnected(exitCode: -1, message: error.localizedDescription)
    }
}

/// 将终端录制分片清洗与落盘移至低优先级串行队列，避免阻塞主线程输入。
private final class SessionLogFlusher: @unchecked Sendable {
    private let staging: URL
    private let writer: SessionLogWriter
    private let queue = DispatchQueue(label: "com.harmonyterm.session-log-flush", qos: .utility)
    private let pendingLock = OSAllocatedUnfairLock(initialState: false)
    private var isStopped = false

    init(staging: URL, writer: SessionLogWriter) {
        self.staging = staging
        self.writer = writer
    }

    func scheduleFlush() {
        let shouldEnqueue = pendingLock.withLock { pending -> Bool in
            if pending { return false }
            pending = true
            return true
        }
        guard shouldEnqueue else { return }

        queue.async { [self] in
            pendingLock.withLock { $0 = false }
            guard !isStopped else { return }
            drainPendingChunks()
        }
    }

    func stopAndCleanup() {
        queue.async { [self] in
            guard !isStopped else { return }
            isStopped = true
            drainPendingChunks()
            writer.stop()
            try? FileManager.default.removeItem(at: staging)
        }
    }

    private func drainPendingChunks() {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: staging,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let sorted = urls.sorted { lhs, rhs in
            let lNum = Int(lhs.lastPathComponent.replacingOccurrences(of: "log-", with: "")) ?? Int.max
            let rNum = Int(rhs.lastPathComponent.replacingOccurrences(of: "log-", with: "")) ?? Int.max
            return lNum < rNum
        }
        for url in sorted {
            if let data = try? Data(contentsOf: url) {
                writer.append(slice: ArraySlice(data))
            }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
