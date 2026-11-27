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

    public var sshForwardSpec: String {
        switch kind {
        case .dynamic:
            return "\(normalizedBindAddress):\(bindPort)"
        case .local, .remote:
            let host = targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeHost = host.isEmpty ? "127.0.0.1" : host
            return "\(normalizedBindAddress):\(bindPort):\(safeHost):\(targetPort)"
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

public final class PortForwardStore: Sendable {
    private struct FileEnvelope: Codable {
        var version: Int
        var rules: [PortForwardRule]
    }

    public let fileURL: URL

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
            return []
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        let envelope = try decoder.decode(FileEnvelope.self, from: data)
        return envelope.rules
    }

    public func save(_ rules: [PortForwardRule]) throws {
        let dirURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let envelope = FileEnvelope(version: 1, rules: rules)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(envelope)
        try data.write(to: fileURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}

public enum PortForwardController {
    public enum ControlAction: String, Sendable {
        case forward
        case cancel
    }

    public static func validate(_ rule: PortForwardRule) throws {
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        let bind = rule.normalizedBindAddress
        guard !bind.hasPrefix("-"), bind.rangeOfCharacter(from: forbidden) == nil else {
            throw PortForwardError.invalidRule("监听绑定地址格式无效（不能以 - 开头或包含空白字符）")
        }
        guard (1 ... 65535).contains(rule.bindPort) else {
            throw PortForwardError.invalidRule("监听端口必须在 1 ~ 65535 之间")
        }
        if rule.kind != .dynamic {
            let trimmedTarget = rule.targetHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTarget.isEmpty else {
                throw PortForwardError.invalidRule("目标主机不能为空")
            }
            guard !trimmedTarget.hasPrefix("-"), trimmedTarget.rangeOfCharacter(from: forbidden) == nil else {
                throw PortForwardError.invalidRule("目标主机格式无效（不能以 - 开头或包含空白字符）")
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
        try proc.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let errMsg = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PortForwardError.commandFailed(errMsg.isEmpty ? "exit \(proc.terminationStatus)" : errMsg)
        }
    }
}
