import Foundation

/// 终端子进程退出后的处置策略。
public enum TerminalExitDisposition: Equatable, Sendable {
    case autoClose
    case scheduleReconnect(attempt: Int, maxAttempts: Int, delaySeconds: TimeInterval)
    case stayDisconnected(exitCode: Int32?, message: String?, exhaustedRetries: Bool)
}

/// 终端正常退出自动关闭与有限次自动重连策略状态机。
public struct TerminalReconnectPolicy: Equatable, Sendable {
    public static let defaultBackoffDelays: [TimeInterval] = [2, 4, 8, 16, 30]
    public static let defaultRecentInputWindow: TimeInterval = 5.0

    public let backoffDelays: [TimeInterval]
    public let recentInputWindow: TimeInterval

    public private(set) var attemptCount: Int = 0
    public private(set) var hasExhaustedRetries: Bool = false
    public private(set) var isCancelledByUser: Bool = false

    public var maxAttempts: Int {
        backoffDelays.count
    }

    public init(
        backoffDelays: [TimeInterval] = TerminalReconnectPolicy.defaultBackoffDelays,
        recentInputWindow: TimeInterval = TerminalReconnectPolicy.defaultRecentInputWindow
    ) {
        self.backoffDelays = backoffDelays
        self.recentInputWindow = recentInputWindow
    }

    /// 确认建立真实连接后重置重连状态。
    public mutating func markConnectionEstablished() {
        attemptCount = 0
        hasExhaustedRetries = false
        isCancelledByUser = false
    }

    /// 用户手动发起重连前重置重连状态。
    public mutating func resetForManualReconnect() {
        attemptCount = 0
        hasExhaustedRetries = false
        isCancelledByUser = false
    }

    /// 用户点击取消自动重连后停止后续自动重连。
    public mutating func markCancelledByUser() {
        isCancelledByUser = true
    }

    /// 仅当当前标签正处于未耗尽且未取消的自动重连等待阶段时，才允许网络/唤醒加速下一次尝试。
    public func shouldAcceleratePendingReconnect(
        isCurrentlyReconnecting: Bool,
        isManuallyClosed: Bool
    ) -> Bool {
        isCurrentlyReconnecting && !isManuallyClosed && !isCancelledByUser && !hasExhaustedRetries
    }

    /// 根据进程退出情况计算下一步处置方式。
    public mutating func handleProcessTermination(
        protocolType: SessionProtocol,
        exitCode: Int32?,
        isManuallyClosed: Bool,
        autoReconnectEnabled: Bool,
        hasReceivedUserInput: Bool,
        secondsSinceLastInput: TimeInterval?,
        hasEstablishedConnection: Bool = true,
        fatalDisconnectReason: String? = nil
    ) -> TerminalExitDisposition {
        if isManuallyClosed {
            return .stayDisconnected(
                exitCode: exitCode,
                message: nil,
                exhaustedRetries: hasExhaustedRetries
            )
        }

        if exitCode == 0 {
            return .autoClose
        }

        if hasReceivedUserInput,
           let secondsSinceLastInput,
           secondsSinceLastInput <= recentInputWindow,
           let code = exitCode {
            switch protocolType {
            case .localShell:
                return .autoClose
            case .ssh:
                // OpenSSH 自身连接错误通常返回 255，保留错误现场；其余非 0 多为远端上一条命令退出码被 exit 继承。
                if code != 255 {
                    return .autoClose
                }
            }
        }

        if protocolType != .ssh {
            let msg = exitCode.map { "终端进程异常退出（退出码 \($0)）" } ?? "终端进程已终止"
            return .stayDisconnected(exitCode: exitCode, message: msg, exhaustedRetries: false)
        }

        if let fatalDisconnectReason, !fatalDisconnectReason.isEmpty {
            return .stayDisconnected(
                exitCode: exitCode,
                message: fatalDisconnectReason,
                exhaustedRetries: false
            )
        }

        if let code = exitCode, code != 255 {
            return .stayDisconnected(
                exitCode: code,
                message: "远端会话已退出（退出码 \(code)）",
                exhaustedRetries: false
            )
        }

        if !hasEstablishedConnection && attemptCount == 0 {
            return .stayDisconnected(
                exitCode: exitCode,
                message: "首次连接未成功建立（退出码 \(exitCode ?? 255)），已停止自动重连以避免重复认证失败",
                exhaustedRetries: false
            )
        }

        if !autoReconnectEnabled || isCancelledByUser {
            return .stayDisconnected(exitCode: exitCode, message: "连接已断开", exhaustedRetries: false)
        }

        if attemptCount >= maxAttempts {
            hasExhaustedRetries = true
            return .stayDisconnected(
                exitCode: exitCode,
                message: "自动重连失败 \(maxAttempts) 次，已停止重连",
                exhaustedRetries: true
            )
        }

        let delay = backoffDelays[attemptCount]
        attemptCount += 1
        return .scheduleReconnect(
            attempt: attemptCount,
            maxAttempts: maxAttempts,
            delaySeconds: delay
        )
    }
}

/// 解析 OpenSSH 主机指纹变更输出（支持窄分屏软换行拼接、~/.ssh 路径白名单校验与 ProxyJump 异端口保护）。
public enum SSHHostKeyOutputParser {
    public struct RowFragment: Sendable, Equatable {
        public let text: String
        public let isWrapped: Bool
        public let endsWithTrailingSpace: Bool

        public init(text: String, isWrapped: Bool, endsWithTrailingSpace: Bool = false) {
            self.text = text
            self.isWrapped = isWrapped
            self.endsWithTrailingSpace = endsWithTrailingSpace
        }
    }

    public static func joinWrappedRows(_ rows: [RowFragment]) -> [String] {
        var logicalLines: [String] = []
        var previousEndedWithSpace = false
        for row in rows {
            if row.isWrapped, !logicalLines.isEmpty {
                if previousEndedWithSpace && !row.text.hasPrefix(" ") {
                    logicalLines[logicalLines.count - 1] += " " + row.text
                } else {
                    logicalLines[logicalLines.count - 1] += row.text
                }
            } else {
                logicalLines.append(row.text)
            }
            previousEndedWithSpace = row.endsWithTrailingSpace
        }
        return logicalLines
    }

    public static func validatedKnownHostsPath(
        _ rawPath: String?,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        guard let rawPath else { return nil }
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded: String
        if trimmed == "~" {
            expanded = homeDirectory.path
        } else if trimmed.hasPrefix("~/") {
            expanded = homeDirectory.appendingPathComponent(String(trimmed.dropFirst(2))).path
        } else {
            expanded = (trimmed as NSString).expandingTildeInPath
        }
        let targetURL = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
        let sshDirURL = homeDirectory.appendingPathComponent(".ssh", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let sshPrefix = sshDirURL.path.hasSuffix("/") ? sshDirURL.path : sshDirURL.path + "/"
        guard targetURL.path.hasPrefix(sshPrefix) else {
            return nil
        }
        return targetURL.path
    }

    public static func parseOffendingKnownHostsPath(
        from output: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = line.lowercased()
            guard lower.contains("offending "), let keyInRange = lower.range(of: " key in ") else {
                continue
            }
            let suffixStart = line.index(
                line.startIndex,
                offsetBy: lower.distance(from: lower.startIndex, to: keyInRange.upperBound)
            )
            var pathPart = String(line[suffixStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let colonIdx = pathPart.lastIndex(of: ":") {
                let lineNum = pathPart[pathPart.index(after: colonIdx)...]
                if !lineNum.isEmpty && lineNum.allSatisfy(\.isNumber) {
                    pathPart = String(pathPart[..<colonIdx])
                }
            }
            if let validated = validatedKnownHostsPath(pathPart, homeDirectory: homeDirectory) {
                return validated
            }
        }
        return nil
    }

    public static func parseChangedHost(from output: String) -> String? {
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

    public static func resolveRemovalTarget(
        output: String,
        sessionHost: String,
        resolvedHostName: String?,
        sessionPort: Int,
        proxyJump: String?
    ) -> String? {
        let trimmedResolved = resolvedHostName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedSessionHost = sessionHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackHost = trimmedResolved.isEmpty ? trimmedSessionHost : trimmedResolved

        let parsedChangedHost = parseChangedHost(from: output)
        let rawHost = parsedChangedHost ?? fallbackHost
        guard !rawHost.isEmpty else { return nil }
        if rawHost.hasPrefix("[") && rawHost.contains("]:") {
            return rawHost
        }
        let unwrapped = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[] \t\r\n"))
        guard !unwrapped.isEmpty else { return nil }

        let hasProxyJump = !(proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if parsedChangedHost != nil, hasProxyJump {
            // OpenSSH 对非 22 端口跳板机会自动输出 `[bastion]:port`；当输出为裸主机名且不同于目标机时，说明是默认 22 端口跳板机，切勿误拼目标机端口。
            let targetCandidates = [trimmedSessionHost, trimmedResolved]
                .map { $0.lowercased() }
                .filter { !$0.isEmpty }
            if !targetCandidates.contains(unwrapped.lowercased()) {
                return unwrapped
            }
        }
        return sessionPort == 22 ? unwrapped : "[\(unwrapped)]:\(sessionPort)"
    }
}
