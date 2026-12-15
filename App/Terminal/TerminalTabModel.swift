import AppKit
import Darwin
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

/// SSH 断开错误诊断信息（用于阻止认证/指纹错误无限重连及展示中文排障建议）。
struct SSHDisconnectDiagnosis: Equatable, Sendable {
    let summary: String
    let suggestion: String
    let isFatalNoAutoReconnect: Bool
    let isHostKeyMismatch: Bool
    let hostKeyRemovalTarget: String?
    let hostKeyKnownHostsFilePath: String?

    init(
        summary: String,
        suggestion: String,
        isFatalNoAutoReconnect: Bool,
        isHostKeyMismatch: Bool,
        hostKeyRemovalTarget: String?,
        hostKeyKnownHostsFilePath: String? = nil
    ) {
        self.summary = summary
        self.suggestion = suggestion
        self.isFatalNoAutoReconnect = isFatalNoAutoReconnect
        self.isHostKeyMismatch = isHostKeyMismatch
        self.hostKeyRemovalTarget = hostKeyRemovalTarget
        self.hostKeyKnownHostsFilePath = hostKeyKnownHostsFilePath
    }

    var combinedMessage: String {
        "\(summary) -- \(suggestion)"
    }
}

/// 定制终端视图：支持多行粘贴确认拦截。
final class HarmonyTerminalView: LocalProcessTerminalView {
    var shouldConfirmMultilinePaste: (() -> Bool)?
    var onRequestMultilinePaste: ((String) -> Void)?
    private var isBypassingPasteConfirmation = false

    override func paste(_ sender: Any) {
        if !isBypassingPasteConfirmation,
           shouldConfirmMultilinePaste?() == true,
           let text = NSPasteboard.general.string(forType: .string),
           text.contains("\n") || text.contains("\r") {
            onRequestMultilinePaste?(text)
            return
        }
        super.paste(sender)
    }

    func performConfirmedPaste() {
        isBypassingPasteConfirmation = true
        defer { isBypassingPasteConfirmation = false }
        super.paste(self)
    }
}

/// 单个终端标签页模型，持久化持有自己的 HarmonyTerminalView 实例，并支持分屏与会话日志。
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
    var onMultilinePasteRequested: (@MainActor (TerminalTabModel, String) -> Void)?
    var onDisconnectedStateChanged: (@MainActor (UUID) -> Void)?
    var lastDisconnectDiagnosis: SSHDisconnectDiagnosis?

    let terminalView: HarmonyTerminalView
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
    private var pendingManualRelaunch: KeepAliveConfig?
    private var hasEverEstablishedConnection = false
    private var hasEstablishedConnectionInCurrentLaunch = false
    private var outputBaselineAbsoluteRow: Int = -1
    private var authCancelledByUser = false
    private var authAbortReason: String = "已取消身份验证"
    private var hasDeferredReconnectUntilUnlock = false
    private var isShowingCountdownLine = false
    private var launchGeneration: Int = 0
    private var launchedWithCompactPromptWrapper = false
    private(set) var hasFallenBackFromCompactPrompt = false
    private(set) var isRemovingHostKey = false
    private var connectedAt: Date?
    private var reconnectPolicy = TerminalReconnectPolicy()
    private var reconnectTask: Task<Void, Never>?
    private var connectionVerificationTask: Task<Void, Never>?
    private var terminationEscalationTask: Task<Void, Never>?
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

        let tv = HarmonyTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        self.terminalView = tv
        tv.processDelegate = self
        tv.shouldConfirmMultilinePaste = { [weak self] in
            guard let self else { return false }
            return self.session.protocolType == .ssh && (self.themeManager?.settings.confirmMultilinePaste ?? true)
        }
        tv.onRequestMultilinePaste = { [weak self] text in
            guard let self else { return }
            self.onMultilinePasteRequested?(self, text)
        }
        themeManager.applyToTerminalView(tv)
    }

    isolated deinit {
        logFlushTimer?.invalidate()
        logFlusher?.stopAndCleanup()
        reconnectTask?.cancel()
        connectionVerificationTask?.cancel()
        terminationEscalationTask?.cancel()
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
            child.onMultilinePasteRequested = onMultilinePasteRequested
            child.onDisconnectedStateChanged = onDisconnectedStateChanged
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
        terminationEscalationTask?.cancel()
        terminationEscalationTask = nil
        isManuallyClosed = false
        hasDeferredReconnectUntilUnlock = false
        hasFallenBackFromCompactPrompt = false
        hasEverEstablishedConnection = false
        lastDisconnectDiagnosis = nil
        reconnectPolicy.resetForManualReconnect()
        self.autoReconnectEnabled = autoReconnectEnabled
        self.defaultKeepAlive = defaultKeepAlive
        terminalView.feed(text: "\r\n\u{1B}[36m[HarmonyTerm]\u{1B}[0m 正在重新连接...\r\n")
        if terminalView.process.running || terminalView.process.windingDown {
            // H6 & D14: SwiftTerm 在 running/windingDown 期间会静默忽略 startProcess，需等待 processTerminated 后拉起；
            // 若交互式 shell（如 zsh -l）忽略 SIGTERM，则超时依次升级 SIGHUP / SIGKILL 防止无限卡住。
            connectionState = .connecting
            pendingManualRelaunch = defaultKeepAlive
            isRestartingProcess = true
            let pidToWatch = terminalView.process.shellPid
            if terminalView.process.running {
                terminalView.terminate()
            }
            scheduleTerminationEscalation(pid: pidToWatch)
            return
        }
        pendingManualRelaunch = nil
        isRestartingProcess = false
        launchProcess(defaultKeepAlive: defaultKeepAlive)
    }

    private func scheduleTerminationEscalation(pid: pid_t) {
        terminationEscalationTask?.cancel()
        guard pid > 0 else { return }
        terminationEscalationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self,
                  !Task.isCancelled,
                  self.pendingManualRelaunch != nil,
                  self.terminalView.process.running,
                  self.terminalView.process.shellPid == pid else {
                return
            }
            _ = Darwin.kill(pid, SIGHUP)
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled,
                  self.pendingManualRelaunch != nil,
                  self.terminalView.process.running,
                  self.terminalView.process.shellPid == pid else {
                return
            }
            _ = Darwin.kill(pid, SIGKILL)
        }
    }

    /// 仅执行 `ssh-keygen -R` 移除旧主机指纹并返回结果；不在此方法内直接发起重连，由调用方核验标签存活与保险库解锁状态后再重连（D8）。
    func removeKnownHostKey() async -> Result<String, Error> {
        guard !isRemovingHostKey else {
            return .failure(NSError(
                domain: "HarmonyTerm.SSHKeygen",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "正在移除旧主机指纹，请稍候"]
            ))
        }
        guard let diagnosis = lastDisconnectDiagnosis,
              diagnosis.isHostKeyMismatch,
              let target = diagnosis.hostKeyRemovalTarget,
              !target.isEmpty else {
            return .failure(SSHCommandError.invalidHost)
        }
        let knownHostsPath = diagnosis.hostKeyKnownHostsFilePath
        isRemovingHostKey = true
        defer { isRemovingHostKey = false }

        return await Task.detached(priority: .userInitiated) {
            Self.runSSHKeygenRemoval(target: target, knownHostsPath: knownHostsPath)
        }.value
    }

    nonisolated private static func runSSHKeygenRemoval(target: String, knownHostsPath: String?) -> Result<String, Error> {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        var args: [String] = []
        if let knownHostsPath, !knownHostsPath.isEmpty {
            args += ["-f", knownHostsPath]
        }
        args += ["-R", target]
        proc.arguments = args

        let errPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        let errBufferLock = OSAllocatedUnfairLock(initialState: Data())
        let errHandle = errPipe.fileHandleForReading
        errHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            errBufferLock.withLock { data in
                if data.count < 16_384 {
                    data.append(chunk.prefix(16_384 - data.count))
                }
            }
        }

        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            sem.signal()
        }

        do {
            try proc.run()
            let timedOut = sem.wait(timeout: .now() + 5.0) == .timedOut
            if timedOut {
                proc.terminate()
                _ = sem.wait(timeout: .now() + 0.3)
                errHandle.readabilityHandler = nil
                return .failure(NSError(
                    domain: "HarmonyTerm.SSHKeygen",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "ssh-keygen -R 执行超时（5 秒）"]
                ))
            }
            errHandle.readabilityHandler = nil
            let remaining = (try? errHandle.readToEnd()) ?? Data()
            let collected = errBufferLock.withLock { data -> Data in
                var copy = data
                copy.append(remaining)
                return copy
            }
            if proc.terminationStatus == 0 {
                return .success(target)
            }
            let errText = String(decoding: collected, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(NSError(
                domain: "HarmonyTerm.SSHKeygen",
                code: Int(proc.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: errText.isEmpty ? "ssh-keygen -R 返回非零状态" : errText]
            ))
        } catch {
            errHandle.readabilityHandler = nil
            return .failure(error)
        }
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
           !terminalView.process.running,
           !terminalView.process.windingDown {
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
        lastDisconnectDiagnosis = nil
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

    func performConfirmedPaste(_ text: String) {
        recordInputActivity()
        // D19: 直接使用 SwiftTerm 的 pasteText，无论剪贴板是否在弹窗期间变动均完整保留 Bracketed Paste 安全包装。
        terminalView.pasteText(text)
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
        pendingManualRelaunch = nil
        isRestartingProcess = false
        hasDeferredReconnectUntilUnlock = false
        cancelAutoReconnect()
        connectionVerificationTask?.cancel()
        connectionVerificationTask = nil
        terminationEscalationTask?.cancel()
        terminationEscalationTask = nil
        stopSessionLog()
        splitPane?.terminateProcess()
        splitPane = nil
        if let token = askpassTicketToken {
            askpassTicketRevoker?(token)
            askpassTicketToken = nil
        }
        if terminalView.process.running {
            let pid = terminalView.process.shellPid
            terminalView.terminate()
            if pid > 0 {
                Task { @MainActor [weak tv = terminalView] in
                    try? await Task.sleep(for: .milliseconds(1200))
                    guard let tv, tv.process.running, tv.process.shellPid == pid else { return }
                    _ = Darwin.kill(pid, SIGHUP)
                    try? await Task.sleep(for: .milliseconds(800))
                    guard tv.process.running, tv.process.shellPid == pid else { return }
                    _ = Darwin.kill(pid, SIGKILL)
                }
            }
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
        hasEstablishedConnectionInCurrentLaunch = false
        lastDisconnectDiagnosis = nil
        connectedAt = nil
        launchGeneration &+= 1
        let currentGeneration = launchGeneration
        connectionVerificationTask?.cancel()
        connectionVerificationTask = nil
        terminationEscalationTask?.cancel()
        terminationEscalationTask = nil
        hasReceivedUserInput = false
        connectionState = .connecting
        lastInputAt = Date()
        if let snapshot = terminalView.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0)) {
            outputBaselineAbsoluteRow = snapshot.rows.last(where: { !$0.text.isEmpty })?.absoluteRow ?? -1
        } else {
            outputBaselineAbsoluteRow = -1
        }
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
                hasEverEstablishedConnection = true
                hasEstablishedConnectionInCurrentLaunch = true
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
        hasEverEstablishedConnection = true
        hasEstablishedConnectionInCurrentLaunch = true
        connectedAt = Date()
        lastDisconnectDiagnosis = nil
        reconnectPolicy.markConnectionEstablished()
        connectionVerificationTask?.cancel()
        connectionVerificationTask = nil
    }

    /// 仅截取本次进程启动基线行（`outputBaselineAbsoluteRow`）之后的新输出，避免上一轮正常会话中的普通 stderr 文本误判本次断开原因（R9）。
    private func visibleTerminalOutputTail(maxLines: Int = 24) -> String {
        guard let snapshot = terminalView.terminalContentSnapshot(region: .history(maximumScrollbackRows: 30)) else {
            return ""
        }
        let nonEmptyLines = snapshot.rows
            .filter { $0.absoluteRow > outputBaselineAbsoluteRow }
            .map(\.text)
            .filter { !$0.isEmpty }
        return nonEmptyLines.suffix(maxLines).joined(separator: "\n")
    }

    private static func parseOffendingKnownHostsPath(from output: String) -> String? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = line.lowercased()
            guard lower.contains("offending "), let keyInRange = lower.range(of: " key in ") else {
                continue
            }
            let suffixStart = line.index(line.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: keyInRange.upperBound))
            var pathPart = String(line[suffixStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let colonIdx = pathPart.lastIndex(of: ":") {
                let lineNum = pathPart[pathPart.index(after: colonIdx)...]
                if !lineNum.isEmpty && lineNum.allSatisfy(\.isNumber) {
                    pathPart = String(pathPart[..<colonIdx])
                }
            }
            if !pathPart.isEmpty {
                return pathPart
            }
        }
        return nil
    }

    private static func parseChangedHostFromOutput(_ output: String) -> String? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = line.lowercased()
            guard let startRange = lower.range(of: "host key for "),
                  let endRange = lower.range(of: " has changed", range: startRange.upperBound ..< lower.endIndex) else {
                continue
            }
            let startOffset = lower.distance(from: lower.startIndex, to: startRange.upperBound)
            let endOffset = lower.distance(from: lower.startIndex, to: endRange.lowerBound)
            let sIdx = line.index(line.startIndex, offsetBy: startOffset)
            let eIdx = line.index(line.startIndex, offsetBy: endOffset)
            let extracted = String(line[sIdx ..< eIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !extracted.isEmpty {
                return extracted
            }
        }
        return nil
    }

    private func diagnoseRecentSSHOutput() -> SSHDisconnectDiagnosis? {
        guard session.protocolType == .ssh, !hasEstablishedConnectionInCurrentLaunch else {
            return nil
        }
        let tail = visibleTerminalOutputTail()
        guard !tail.isEmpty else { return nil }
        let lower = tail.lowercased()

        let isConfirmedHostKeyChange = lower.contains("remote host identification has changed")
            || (lower.contains("offending ") && lower.contains(" key in "))
        if isConfirmedHostKeyChange {
            let knownHostsPath = Self.parseOffendingKnownHostsPath(from: tail)
            let fallbackHost = session.resolvedHostName?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty
                ?? session.host.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawHost = Self.parseChangedHostFromOutput(tail) ?? fallbackHost
            let keygenTarget: String? = {
                guard !rawHost.isEmpty else { return nil }
                if rawHost.hasPrefix("[") && rawHost.contains("]:") {
                    return rawHost
                }
                let unwrapped = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[] \t\r\n"))
                guard !unwrapped.isEmpty else { return nil }
                return session.port == 22 ? unwrapped : "[\(unwrapped)]:\(session.port)"
            }()
            return SSHDisconnectDiagnosis(
                summary: "服务器主机指纹已变更",
                suggestion: "请确认服务器是否重装系统、更换 IP 或有意更新密钥，核实安全后可点击「移除旧指纹并重试」",
                isFatalNoAutoReconnect: true,
                isHostKeyMismatch: true,
                hostKeyRemovalTarget: keygenTarget,
                hostKeyKnownHostsFilePath: knownHostsPath
            )
        }
        if lower.contains("host key verification failed") {
            return SSHDisconnectDiagnosis(
                summary: "主机指纹未受信任（校验被拦截）",
                suggestion: "当前为严格校验策略或已取消信任新指纹；请先核对服务器指纹并写入 ~/.ssh/known_hosts，或切换为「首次信任」策略",
                isFatalNoAutoReconnect: true,
                isHostKeyMismatch: false,
                hostKeyRemovalTarget: nil
            )
        }
        if lower.contains("permission denied")
            || lower.contains("too many authentication failures")
            || lower.contains("authentication failed") {
            return SSHDisconnectDiagnosis(
                summary: "SSH 身份认证失败（Permission denied）",
                suggestion: "请检查用户名、密码/私钥路径或服务器 sshd 认证方式设置",
                isFatalNoAutoReconnect: true,
                isHostKeyMismatch: false,
                hostKeyRemovalTarget: nil
            )
        }
        if lower.contains("could not resolve hostname")
            || lower.contains("nodename nor servname provided") {
            return SSHDisconnectDiagnosis(
                summary: "无法解析主机名",
                suggestion: "请检查主机域名拼写、DNS 或当前 VPN / 代理网络配置",
                isFatalNoAutoReconnect: false,
                isHostKeyMismatch: false,
                hostKeyRemovalTarget: nil
            )
        }
        if lower.contains("connection timed out") || lower.contains("operation timed out") {
            return SSHDisconnectDiagnosis(
                summary: "连接超时",
                suggestion: "请检查主机 IP、端口（\(session.port)）及防火墙/安全组策略",
                isFatalNoAutoReconnect: false,
                isHostKeyMismatch: false,
                hostKeyRemovalTarget: nil
            )
        }
        if lower.contains("connection refused") {
            return SSHDisconnectDiagnosis(
                summary: "连接被拒绝（Connection refused）",
                suggestion: "请确认目标服务器 SSH 服务已启动且监听端口为 \(session.port)",
                isFatalNoAutoReconnect: false,
                isHostKeyMismatch: false,
                hostKeyRemovalTarget: nil
            )
        }
        return nil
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
        terminationEscalationTask?.cancel()
        terminationEscalationTask = nil
        if let relaunchKeepAlive = pendingManualRelaunch {
            pendingManualRelaunch = nil
            isRestartingProcess = false
            guard !isManuallyClosed else { return }
            launchProcess(defaultKeepAlive: relaunchKeepAlive)
            return
        }
        guard !isManuallyClosed, !isRestartingProcess, !terminalView.process.running else { return }
        connectionVerificationTask?.cancel()
        connectionVerificationTask = nil
        if session.protocolType == .ssh {
            onDisconnectedStateChanged?(session.id)
        }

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
        let diagnosis = diagnoseRecentSSHOutput()
        lastDisconnectDiagnosis = diagnosis
        let fatalReason = (diagnosis?.isFatalNoAutoReconnect == true) ? diagnosis?.combinedMessage : nil

        let disposition = reconnectPolicy.handleProcessTermination(
            protocolType: session.protocolType,
            exitCode: exitCode,
            isManuallyClosed: isManuallyClosed,
            autoReconnectEnabled: autoReconnectEnabled,
            hasReceivedUserInput: hasReceivedUserInput,
            secondsSinceLastInput: Date().timeIntervalSince(lastInputAt),
            hasEstablishedConnection: hasEverEstablishedConnection || hasEstablishedConnectionInCurrentLaunch,
            fatalDisconnectReason: fatalReason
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
            let displayMessage = diagnosis?.combinedMessage ?? message
            connectionState = .disconnected(exitCode: code, message: displayMessage)
            if exhaustedRetries {
                terminalView.feed(text: "\r\n\u{1B}[31m[HarmonyTerm]\u{1B}[0m 连续重连失败 \(reconnectPolicy.maxAttempts) 次，已停止自动重连。\r\n")
            } else if let diagnosis {
                terminalView.feed(text: "\r\n\u{1B}[31m[HarmonyTerm]\u{1B}[0m \(diagnosis.combinedMessage)。\r\n")
            }
        }
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        connectionState = .disconnected(exitCode: -1, message: error.localizedDescription)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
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
