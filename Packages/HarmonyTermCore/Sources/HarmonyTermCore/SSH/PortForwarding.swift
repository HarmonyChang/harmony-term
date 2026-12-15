import Darwin
import Foundation

public enum PortForwardKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case local
    case remote
    case dynamic

    public var id: String { rawValue }

    public var flag: String {
        switch self {
        case .local: return "-L"
        case .remote: return "-R"
        case .dynamic: return "-D"
        }
    }

    public var displayName: String {
        switch self {
        case .local: return "本地转发 (-L)"
        case .remote: return "远程转发 (-R)"
        case .dynamic: return "动态 SOCKS5 (-D)"
        }
    }
}

public struct PortForwardRule: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var sessionID: UUID
    public var kind: PortForwardKind
    public var bindAddress: String
    public var bindPort: Int
    public var targetHost: String
    public var targetPort: Int
    public var note: String

    public init(
        id: UUID = UUID(),
        sessionID: UUID,
        kind: PortForwardKind = .local,
        bindAddress: String = "127.0.0.1",
        bindPort: Int,
        targetHost: String = "127.0.0.1",
        targetPort: Int = 0,
        note: String = ""
    ) {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
        self.bindAddress = bindAddress
        self.bindPort = bindPort
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.note = note
    }

    public var normalizedBindAddress: String {
        let trimmed = bindAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "127.0.0.1" : trimmed
    }

    private static func formatSSHHost(_ host: String) -> String {
        if host.contains(":") && !host.hasPrefix("[") {
            return "[\(host)]"
        }
        return host
    }

    public var sshForwardSpec: String {
        let formattedBind = Self.formatSSHHost(normalizedBindAddress)
        switch kind {
        case .dynamic:
            return "\(formattedBind):\(bindPort)"
        case .local, .remote:
            let host = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeHost = Self.formatSSHHost(host.isEmpty ? "127.0.0.1" : host)
            return "\(formattedBind):\(bindPort):\(safeHost):\(targetPort)"
        }
    }

    public var summary: String {
        switch kind {
        case .dynamic:
            return "\(normalizedBindAddress):\(bindPort) (SOCKS5)"
        case .local:
            return "\(normalizedBindAddress):\(bindPort) → \(targetHost):\(targetPort)"
        case .remote:
            return "远端 \(normalizedBindAddress):\(bindPort) → \(targetHost):\(targetPort)"
        }
    }
}

public enum PortForwardError: Error, LocalizedError, Sendable {
    case invalidRule(String)
    case missingControlSocket
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRule(let msg): return msg
        case .missingControlSocket: return "SSH ControlMaster 尚未就绪，请先连接终端"
        case .commandFailed(let detail): return "端口转发命令失败：\(detail)"
        }
    }
}

public final class PortForwardStore: @unchecked Sendable {
    private struct FileEnvelope: Codable {
        var version: Int
        var rules: [PortForwardRule]
    }

    private struct LossyFileEnvelope: Decodable {
        var version: Int?
        var rules: LossyCodableArray<PortForwardRule>
    }

    public let fileURL: URL
    private let lock = NSLock()
    private var writeLockedFlag = false
    private var lastCorruptBackupPath: String?

    public var isWriteLocked: Bool {
        lock.withLock { writeLockedFlag }
    }

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first!
            self.fileURL = appSupport
                .appendingPathComponent(HarmonyTermCore.appSupportDirectoryName, isDirectory: true)
                .appendingPathComponent("port-forwards.json", isDirectory: false)
        }
    }

    public func load() throws -> [PortForwardRule] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            lock.withLock { writeLockedFlag = false; lastCorruptBackupPath = nil }
            return []
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        let envelope = try decoder.decode(FileEnvelope.self, from: data)
        lock.withLock { writeLockedFlag = false; lastCorruptBackupPath = nil }
        return SafeJSONBackup.deduplicateByID(envelope.rules).items
    }

    public func loadSafely() -> SafeStoreLoadResult<PortForwardRule> {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            lock.withLock { writeLockedFlag = false; lastCorruptBackupPath = nil }
            return SafeStoreLoadResult(items: [])
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            if let strict = try? decoder.decode(FileEnvelope.self, from: data) {
                let dedup = SafeJSONBackup.deduplicateByID(strict.rules)
                lock.withLock { writeLockedFlag = false; lastCorruptBackupPath = nil }
                let duplicateWarning = dedup.duplicateCount > 0
                    ? "端口转发规则存在 \(dedup.duplicateCount) 条重复 ID 记录，已自动去重。"
                    : nil
                return SafeStoreLoadResult(
                    items: dedup.items,
                    droppedCount: dedup.duplicateCount,
                    warningMessage: duplicateWarning
                )
            }
            let lossy = try decoder.decode(LossyFileEnvelope.self, from: data)
            let dedup = SafeJSONBackup.deduplicateByID(lossy.rules.elements)
            let backupURL = SafeJSONBackup.backupCorruptedFile(at: fileURL)
            let allDropped = dedup.items.isEmpty && lossy.rules.droppedCount > 0
            lock.withLock { writeLockedFlag = allDropped; lastCorruptBackupPath = backupURL?.path }
            return SafeStoreLoadResult(
                items: dedup.items,
                droppedCount: lossy.rules.droppedCount + dedup.duplicateCount,
                backupURL: backupURL,
                writeLocked: allDropped,
                warningMessage: allDropped
                    ? "端口转发规则全部 \(lossy.rules.droppedCount) 条记录均损坏，已备份原文件并暂停覆盖保存。"
                    : "端口转发规则存在 \(lossy.rules.droppedCount) 条损坏记录，已备份原文件并保留有效记录。"
            )
        } catch {
            let backupURL = SafeJSONBackup.backupCorruptedFile(at: fileURL)
            lock.withLock { writeLockedFlag = true; lastCorruptBackupPath = backupURL?.path }
            return SafeStoreLoadResult(
                items: [],
                backupURL: backupURL,
                writeLocked: true,
                warningMessage: "端口转发规则解析失败，已备份至 \(backupURL?.lastPathComponent ?? "原目录") 并暂停覆盖保存。"
            )
        }
    }

    public func resetCorruptedAndUnlock() {
        lock.withLock {
            if writeLockedFlag {
                try? FileManager.default.removeItem(at: fileURL)
            }
            writeLockedFlag = false
            lastCorruptBackupPath = nil
        }
    }

    public func save(_ rules: [PortForwardRule]) throws {
        let dedup = SafeJSONBackup.deduplicateByID(rules).items
        let envelope = FileEnvelope(version: 1, rules: dedup)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(envelope)
        try lock.withLock {
            if writeLockedFlag {
                throw SafeStorageError.writeLocked(fileName: fileURL.lastPathComponent, backupPath: lastCorruptBackupPath)
            }
            try SafeJSONBackup.writePrivateFileAtomically(data: data, to: fileURL, excludeFromBackup: false)
        }
    }
}

public enum PortForwardController {
    public enum ControlAction: String, Sendable {
        case forward
        case cancel
    }

    private static func isValidHostToken(_ host: String) -> Bool {
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        guard !host.isEmpty,
              !host.hasPrefix("-"),
              host.rangeOfCharacter(from: forbidden) == nil,
              !host.contains("/") else {
            return false
        }
        if host.contains(":") || host.contains("[") || host.contains("]") {
            let unwrapped: String
            if host.hasPrefix("[") || host.hasSuffix("]") {
                guard host.hasPrefix("[") && host.hasSuffix("]"), host.count > 2 else {
                    return false
                }
                unwrapped = String(host.dropFirst().dropLast())
            } else {
                unwrapped = host
            }
            guard !unwrapped.contains("["), !unwrapped.contains("]") else {
                return false
            }
            var addr6 = in6_addr()
            return unwrapped.withCString { inet_pton(AF_INET6, $0, &addr6) == 1 }
        }
        return true
    }

    public static func validate(_ rule: PortForwardRule) throws {
        let bind = rule.normalizedBindAddress
        guard isValidHostToken(bind) else {
            throw PortForwardError.invalidRule("监听绑定地址格式无效（不能包含空白、/、非法冒号或以 - 开头；IPv6 请填写标准格式）")
        }
        guard (1 ... 65535).contains(rule.bindPort) else {
            throw PortForwardError.invalidRule("监听端口必须在 1 ~ 65535 之间")
        }
        if rule.kind != .dynamic {
            let trimmedTarget = rule.targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTarget.isEmpty else {
                throw PortForwardError.invalidRule("目标主机不能为空")
            }
            guard isValidHostToken(trimmedTarget) else {
                throw PortForwardError.invalidRule("目标主机格式无效（不能包含空白、/、非法冒号或以 - 开头；IPv6 请填写标准格式）")
            }
            guard (1 ... 65535).contains(rule.targetPort) else {
                throw PortForwardError.invalidRule("目标端口必须在 1 ~ 65535 之间")
            }
        }
    }

    public static func buildControlArguments(
        socketPath: String,
        action: ControlAction,
        rule: PortForwardRule
    ) -> [String] {
        [
            "-S", socketPath,
            "-O", action.rawValue,
            rule.kind.flag,
            rule.sshForwardSpec,
            "placeholder",
        ]
    }

    public static func startForward(
        socketPath: String,
        rule: PortForwardRule,
        sshExecutable: String = SSHCommandBuilder.sshExecutable
    ) throws {
        try validate(rule)
        guard !socketPath.isEmpty else {
            throw PortForwardError.missingControlSocket
        }
        try runControl(socketPath: socketPath, action: .forward, rule: rule, sshExecutable: sshExecutable)
    }

    public static func cancelForward(
        socketPath: String,
        rule: PortForwardRule,
        sshExecutable: String = SSHCommandBuilder.sshExecutable
    ) throws {
        try validate(rule)
        guard !socketPath.isEmpty else {
            throw PortForwardError.missingControlSocket
        }
        try runControl(socketPath: socketPath, action: .cancel, rule: rule, sshExecutable: sshExecutable)
    }

    private static func runControl(
        socketPath: String,
        action: ControlAction,
        rule: PortForwardRule,
        sshExecutable: String
    ) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: sshExecutable)
        proc.arguments = buildControlArguments(socketPath: socketPath, action: action, rule: rule)
        let errPipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            sem.signal()
        }
        try proc.run()
        if sem.wait(timeout: .now() + 5.0) == .timedOut {
            proc.terminate()
            _ = sem.wait(timeout: .now() + 0.3)
            throw PortForwardError.commandFailed("端口转发控制命令超时（5 秒）")
        }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        guard proc.terminationStatus == 0 else {
            let errMsg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PortForwardError.commandFailed(errMsg.isEmpty ? "exit \(proc.terminationStatus)" : errMsg)
        }
    }
}
