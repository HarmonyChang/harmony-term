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
