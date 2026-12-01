import CryptoKit
import Darwin
import Foundation

/// 控制 socket 短路径生成与目录管理（严格遵守 macOS 104 字节路径上限）。
public enum ControlPathManager {
    public static let maxSocketPathBytes = 96

    public static func defaultControlDirectory(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory
            .appendingPathComponent(".harmony-term", isDirectory: true)
            .appendingPathComponent("cm", isDirectory: true)
    }

    /// 为指定会话生成确定性短控制路径，并按需创建 0700 目录。
    public static func socketPath(
        for session: Session,
        baseDirectory: URL? = nil,
        ensureDirectory: Bool = true
    ) throws -> String {
        let trimmedJump = session.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let seed = trimmedJump.isEmpty
            ? "\(session.id.uuidString)|\(session.username)@\(session.host):\(session.port)"
            : "\(session.id.uuidString)|\(session.username)@\(session.host):\(session.port)|\(trimmedJump)"
        let digest = SHA256.hash(data: Data(seed.utf8))
        let hex16 = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let fileName = "ht-\(hex16).sock"

        let preferredDir = baseDirectory ?? defaultControlDirectory()
        let preferredPath = preferredDir.appendingPathComponent(fileName, isDirectory: false).path
        let chosenDir: URL
        if preferredPath.utf8.count <= maxSocketPathBytes {
            chosenDir = preferredDir
        } else {
            chosenDir = URL(fileURLWithPath: "/tmp/ht-\(getuid())", isDirectory: true)
        }

        if ensureDirectory {
            try FileManager.default.createDirectory(
                at: chosenDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: chosenDir.path
            )
        }

        return chosenDir.appendingPathComponent(fileName, isDirectory: false).path
    }
}

/// askpass 认证桥启动配置（不含任何明文密码）。
public struct AskpassLaunchConfig: Equatable, Sendable {
    public let executablePath: String
    public let socketPath: String
    public let token: String
    public let askHostKeyConfirmation: Bool

    public init(
        executablePath: String,
        socketPath: String,
        token: String,
        askHostKeyConfirmation: Bool = true
    ) {
        self.executablePath = executablePath
        self.socketPath = socketPath
        self.token = token
        self.askHostKeyConfirmation = askHostKeyConfirmation
    }
}

/// 终端进程启动描述。
public struct SSHLaunchSpec: Equatable, Sendable {
    public let executable: String
    public let arguments: [String]
    public let environment: [String]
    public let workingDirectory: String?
    public let controlSocketPath: String?

    public init(
        executable: String,
        arguments: [String],
        environment: [String],
        workingDirectory: String?,
        controlSocketPath: String?
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.controlSocketPath = controlSocketPath
    }
}

/// SSH 命令构建校验错误。
public enum SSHCommandError: Error, LocalizedError, Equatable, Sendable {
    case invalidHost
    case invalidUsername
    case invalidProxyJump

    public var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "主机地址无效：不能为空、不能以 - 开头且不能包含空白或控制字符"
        case .invalidUsername:
            return "用户名无效：不能以 - 开头且不能包含空白或控制字符"
        case .invalidProxyJump:
            return "跳板机 ProxyJump 无效：不能以 - 开头且不能包含空白或控制字符"
        }
    }
}

/// 构建 OpenSSH 与本地 Shell 的启动参数和环境变量。
public enum SSHCommandBuilder {
    public static let sshExecutable = "/usr/bin/ssh"

    public static func isValidSSHParameterToken(_ value: String, allowEmpty: Bool) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return allowEmpty
        }
        if trimmed.hasPrefix("-") {
            return false
        }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        return trimmed.rangeOfCharacter(from: forbidden) == nil
    }

    public static func buildLaunchSpec(
        for session: Session,
        defaultKeepAlive: KeepAliveConfig = KeepAliveConfig(),
        controlDirectory: URL? = nil,
        ensureControlDirectory: Bool = true,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        knownHostsFilePath: String? = nil,
        askpassConfig: AskpassLaunchConfig? = nil,
        extraArguments: [String] = []
    ) throws -> SSHLaunchSpec {
        let env = buildEnvironment(baseEnvironment: baseEnvironment, askpassConfig: askpassConfig)
        let homePath = homeDirectory.path

        switch session.protocolType {
        case .localShell:
            let shell = normalizedNonEmpty(session.shellPath)
                ?? normalizedNonEmpty(baseEnvironment["SHELL"])
                ?? "/bin/zsh"
            let args = session.shellArguments.isEmpty ? ["-l"] : session.shellArguments
            let workDir = expandTilde(session.workingDirectory, homePath: homePath) ?? homePath
            return SSHLaunchSpec(
                executable: shell,
                arguments: args + extraArguments,
                environment: env,
                workingDirectory: workDir,
                controlSocketPath: nil
            )

        case .ssh:
            let built = try buildCommonSSHArguments(
                for: session,
                defaultKeepAlive: defaultKeepAlive,
                controlDirectory: controlDirectory,
                ensureControlDirectory: ensureControlDirectory,
                homePath: homePath,
                knownHostsFilePath: knownHostsFilePath,
                askpassConfig: askpassConfig
            )
            var args = built.args
            args.append("--")
            args.append(built.target)
            args.append(contentsOf: extraArguments)

            return SSHLaunchSpec(
                executable: sshExecutable,
                arguments: args,
                environment: env,
                workingDirectory: homePath,
                controlSocketPath: built.controlSocket
            )
        }
    }

    public static func buildSFTPLaunchSpec(
        for session: Session,
        defaultKeepAlive: KeepAliveConfig = KeepAliveConfig(),
        controlDirectory: URL? = nil,
        ensureControlDirectory: Bool = true,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        knownHostsFilePath: String? = nil,
        askpassConfig: AskpassLaunchConfig? = nil,
        extraSSHOptions: [String] = []
    ) throws -> SSHLaunchSpec {
        guard session.protocolType == .ssh else {
            throw SFTPError.protocolViolation("SFTP 仅支持 SSH 会话")
        }

        let homePath = homeDirectory.path
        let built = try buildCommonSSHArguments(
            for: session,
            defaultKeepAlive: defaultKeepAlive,
            controlDirectory: controlDirectory,
            ensureControlDirectory: ensureControlDirectory,
            homePath: homePath,
            knownHostsFilePath: knownHostsFilePath,
            askpassConfig: askpassConfig
        )
        var args = built.args
        args.append(contentsOf: extraSSHOptions)
        args.append("-s")
        args.append("--")
        args.append(built.target)
        args.append("sftp")

        let envArray = buildEnvironment(baseEnvironment: baseEnvironment, askpassConfig: askpassConfig)
        return SSHLaunchSpec(
            executable: sshExecutable,
            arguments: args,
            environment: envArray,
            workingDirectory: homePath,
            controlSocketPath: built.controlSocket
        )
    }

    private static func buildCommonSSHArguments(
        for session: Session,
        defaultKeepAlive: KeepAliveConfig,
        controlDirectory: URL?,
        ensureControlDirectory: Bool,
        homePath: String,
        knownHostsFilePath: String?,
        askpassConfig: AskpassLaunchConfig?
    ) throws -> (args: [String], controlSocket: String, target: String) {
        let trimmedHost = session.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidSSHParameterToken(trimmedHost, allowEmpty: false) else {
            throw SSHCommandError.invalidHost
        }
        let trimmedUser = session.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidSSHParameterToken(trimmedUser, allowEmpty: true) else {
            throw SSHCommandError.invalidUsername
        }
        if let jump = normalizedNonEmpty(session.proxyJump),
           !isValidSSHParameterToken(jump, allowEmpty: false) {
            throw SSHCommandError.invalidProxyJump
        }

        let controlSocket = try ControlPathManager.socketPath(
            for: session,
            baseDirectory: controlDirectory,
            ensureDirectory: ensureControlDirectory
        )
        let keepAlive = session.keepAlive ?? defaultKeepAlive
        var args: [String] = [
            "-o", "ControlMaster=auto",
            "-S", controlSocket,
            "-o", keepAlive.controlPersistSeconds > 0 ? "ControlPersist=\(keepAlive.controlPersistSeconds)s" : "ControlPersist=no",
            "-o", "IPQoS=none",
        ]

        if keepAlive.serverAliveInterval > 0 {
            args += [
                "-o", "ServerAliveInterval=\(keepAlive.serverAliveInterval)",
                "-o", "ServerAliveCountMax=\(max(1, keepAlive.serverAliveCountMax))",
            ]
        }

        switch session.hostKeyPolicy {
        case .acceptNew:
            let strictValue = (askpassConfig?.askHostKeyConfirmation == true) ? "ask" : "accept-new"
            args += ["-o", "StrictHostKeyChecking=\(strictValue)"]
            if let knownHostsFilePath {
                args += ["-o", "UserKnownHostsFile=\(knownHostsFilePath)"]
            }
        case .strict:
            args += ["-o", "StrictHostKeyChecking=yes"]
            if let knownHostsFilePath {
                args += ["-o", "UserKnownHostsFile=\(knownHostsFilePath)"]
            }
        case .ignore:
            args += [
                "-o", "StrictHostKeyChecking=no",
                "-o", "UserKnownHostsFile=/dev/null",
            ]
        }

        if session.port != 22 {
            args += ["-p", "\(session.port)"]
        }

        if let identity = expandTilde(session.identityFilePath, homePath: homePath) {
            args += ["-i", identity]
            if session.authMethod == .privateKey {
                args += ["-o", "IdentitiesOnly=yes"]
            }
        }

        if let jump = normalizedNonEmpty(session.proxyJump) {
            args += ["-J", jump]
        }

        let target = trimmedUser.isEmpty ? trimmedHost : "\(trimmedUser)@\(trimmedHost)"
        return (args, controlSocket, target)
    }

    public static func buildEnvironment(
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        askpassConfig: AskpassLaunchConfig? = nil
    ) -> [String] {
        var merged: [String: String] = [:]
        let passthroughKeys = ["HOME", "USER", "LOGNAME", "SHELL", "PATH", "SSH_AUTH_SOCK", "TMPDIR", "LC_CTYPE"]
        for key in passthroughKeys {
            if let value = baseEnvironment[key], !value.isEmpty {
                merged[key] = value
            }
        }
        if merged["PATH"] == nil {
            merged["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        }
        merged["LANG"] = normalizedNonEmpty(baseEnvironment["LANG"]) ?? "en_US.UTF-8"
        merged["TERM"] = "xterm-256color"
        merged["COLORTERM"] = "truecolor"
        merged["TERM_PROGRAM"] = HarmonyTermCore.appName

        if let askpassConfig {
            merged["SSH_ASKPASS"] = askpassConfig.executablePath
            merged["SSH_ASKPASS_REQUIRE"] = "force"
            merged["HARMONY_ASKPASS_SOCK"] = askpassConfig.socketPath
            merged["HARMONY_ASKPASS_TOKEN"] = askpassConfig.token
        }

        return merged.keys.sorted().map { "\($0)=\(merged[$0]!)" }
    }

    public static func expandTilde(_ path: String?, homePath: String) -> String? {
        guard let trimmed = normalizedNonEmpty(path) else { return nil }
        let expanded = trimmed.replacingOccurrences(of: "${HomeDir}", with: homePath)
        if expanded == "~" {
            return homePath
        }
        if expanded.hasPrefix("~/") {
            return homePath + String(expanded.dropFirst(1))
        }
        return expanded
    }

    private static func normalizedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
