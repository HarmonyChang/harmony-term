import CryptoKit
import Darwin
import Foundation

/// 控制 socket 短路径生成与目录管理（严格遵守 macOS 104 字节路径上限，并预留 OpenSSH 临时后缀余量）。
public enum ControlPathManager {
    /// macOS `sockaddr_un.sun_path` 上限 104 字节（含 NUL），OpenSSH ControlMaster 绑定临时后缀 `.` + 16 字符共 17 字节，安全上限为 86 字节。
    public static let maxSocketPathBytes = 86

    public static func defaultControlDirectory(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory
            .appendingPathComponent(".harmony-term", isDirectory: true)
            .appendingPathComponent("cm", isDirectory: true)
    }

    /// 校验并返回安全的 Unix socket 存放目录（优先 `preferred`，超长时尝试 macOS 用户独占临时目录，兜底 `/tmp/ht-<uid>` 并通过 `lstat` 严格校验属主与 0700 权限、拒绝符号链接）。
    public static func resolveSafeSocketDirectory(
        preferred: URL,
        fileName: String,
        ensureDirectory: Bool = true
    ) throws -> URL {
        let preferredPath = preferred.appendingPathComponent(fileName, isDirectory: false).path
        if preferredPath.utf8.count <= maxSocketPathBytes {
            if ensureDirectory {
                try ensurePrivateDirectory(preferred)
            }
            return preferred
        }

        if let darwinTemp = darwinUserTempDirectory() {
            let candidateDir = darwinTemp.appendingPathComponent("ht", isDirectory: true)
            let candidatePath = candidateDir.appendingPathComponent(fileName, isDirectory: false).path
            if candidatePath.utf8.count <= maxSocketPathBytes {
                if ensureDirectory {
                    try ensurePrivateDirectory(candidateDir)
                }
                return candidateDir
            }
        }

        let fallbackDir = URL(fileURLWithPath: "/tmp/ht-\(getuid())", isDirectory: true)
        if ensureDirectory {
            try ensurePrivateDirectory(fallbackDir)
        }
        return fallbackDir
    }

    /// 通过 `mkdir` + `lstat` 校验目标目录为当前用户独占且权限严格为 0700 的真实目录（拒绝符号链接或他人预建目录）。
    public static func ensurePrivateDirectory(_ directory: URL) throws {
        let path = directory.path
        var st = Darwin.stat()
        if Darwin.lstat(path, &st) != 0 {
            if errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            guard Darwin.lstat(path, &st) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        let fileType = st.st_mode & S_IFMT
        guard fileType == S_IFDIR else {
            throw POSIXError(.ENOTDIR)
        }
        guard st.st_uid == getuid() else {
            throw POSIXError(.EACCES)
        }
        if (st.st_mode & 0o777) != 0o700 {
            guard Darwin.chmod(path, 0o700) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
            }
            guard Darwin.lstat(path, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR,
                  st.st_uid == getuid(),
                  (st.st_mode & 0o777) == 0o700 else {
                throw POSIXError(.EACCES)
            }
        }
    }

    public static func darwinUserTempDirectory() -> URL? {
        let len = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard len > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: len)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, len) == len else { return nil }
        let raw = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    /// 为指定会话生成确定性短控制路径，并按需创建经安全校验的 0700 目录。
    public static func socketPath(
        for session: Session,
        baseDirectory: URL? = nil,
        ensureDirectory: Bool = true
    ) throws -> String {
        let trimmedJump = session.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let seed = "\(session.id.uuidString)|\(session.username)@\(session.host):\(session.port)|\(trimmedJump)|\(session.hostKeyPolicy.rawValue)"
        let digest = SHA256.hash(data: Data(seed.utf8))
        let hex16 = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let fileName = "ht-\(hex16).sock"

        let preferredDir = baseDirectory ?? defaultControlDirectory()
        let chosenDir = try resolveSafeSocketDirectory(
            preferred: preferredDir,
            fileName: fileName,
            ensureDirectory: ensureDirectory
        )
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
    public let usedCompactPromptWrapper: Bool

    public init(
        executable: String,
        arguments: [String],
        environment: [String],
        workingDirectory: String?,
        controlSocketPath: String?,
        usedCompactPromptWrapper: Bool = false
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.controlSocketPath = controlSocketPath
        self.usedCompactPromptWrapper = usedCompactPromptWrapper
    }
}

/// SSH 命令构建校验错误。
public enum SSHCommandError: Error, LocalizedError, Equatable, Sendable {
    case invalidHost
    case invalidUsername
    case invalidProxyJump
    case invalidPort

    public var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "主机地址无效：不能为空、不能以 - 开头且不能包含空白或控制字符"
        case .invalidUsername:
            return "用户名无效：不能以 - 开头且不能包含空白或控制字符"
        case .invalidProxyJump:
            return "跳板机 ProxyJump 无效：不能以 - 开头且不能包含空白或控制字符"
        case .invalidPort:
            return "端口无效：必须在 1 ~ 65535 之间"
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

    public static func compactPromptRemoteCommand(depth: Int) -> String {
        let clamped = max(1, min(depth, 5))
        return "exec env PROMPT_DIRTRIM=\(clamped) /bin/sh -c 'if [ -e \"$HOME/.hushlogin\" ]; then :; else _ht_dyn=\"\"; for _ht_f in /run/motd.dynamic /var/run/motd.dynamic; do if [ -f \"$_ht_f\" ] && [ -r \"$_ht_f\" ]; then cat \"$_ht_f\" 2>/dev/null; _ht_dyn=\"$_ht_f\"; break; fi; done; if [ -f /etc/motd ] && [ -r /etc/motd ]; then if [ -n \"$_ht_dyn\" ] && [ /etc/motd -ef \"$_ht_dyn\" ] 2>/dev/null; then :; else cat /etc/motd 2>/dev/null; fi; fi; for _ht_f in /run/motd.d/* /etc/motd.d/*; do [ -f \"$_ht_f\" ] && [ -r \"$_ht_f\" ] && cat \"$_ht_f\" 2>/dev/null; done; unset _ht_dyn _ht_f; fi; exec \"${SHELL:-/bin/sh}\" -l'"
    }

    /// 供已连接终端手动触发的跨 Shell 提示符目录精简/恢复指令（带前导空格避免记录到 Shell 历史）。
    public static func liveCompactPromptShellCommand(depth: Int) -> String {
        if depth <= 0 {
            return " if [ -n \"${ZSH_VERSION:-}\" ]; then eval '[[ -n \"${_HT_ORIG_PROMPT+x}\" ]] && PROMPT=\"$_HT_ORIG_PROMPT\"'; else unset PROMPT_DIRTRIM; fi\n"
        }
        let d = max(1, min(depth, 5))
        let n = d + 1
        return " if [ -n \"${ZSH_VERSION:-}\" ]; then eval '[[ -z \"${_HT_ORIG_PROMPT+x}\" ]] && _HT_ORIG_PROMPT=\"${PROMPT:-$PS1}\"; PROMPT=\"$_HT_ORIG_PROMPT\"; case \"$PROMPT\" in *\"~|\"*|*\"/|\"* ) ;; *\"%~\"* ) PROMPT=\"${PROMPT//\\%~/%(\(n)~|.../%\(d)~|%~)}\" ;; *\"%/\"* ) PROMPT=\"${PROMPT//\\%\\//%(\(n)/|.../%\(d)/|%/)}\" ;; *\"%d\"* ) PROMPT=\"${PROMPT//\\%d/%(\(n)/|.../%\(d)/|%/)}\" ;; esac'; else export PROMPT_DIRTRIM=\(d); fi\n"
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
        extraArguments: [String] = [],
        promptDirectoryTrimDepth: Int = 0
    ) throws -> SSHLaunchSpec {
        let homePath = homeDirectory.path

        switch session.protocolType {
        case .localShell:
            let shell = normalizedNonEmpty(session.shellPath)
                ?? normalizedNonEmpty(baseEnvironment["SHELL"])
                ?? "/bin/zsh"
            let args = session.shellArguments.isEmpty ? ["-l"] : session.shellArguments
            let workDir = expandTilde(session.workingDirectory, homePath: homePath) ?? homePath

            var additionalEnv: [String: String] = [:]
            if promptDirectoryTrimDepth > 0 {
                let clampedDepth = max(1, min(promptDirectoryTrimDepth, 5))
                additionalEnv["PROMPT_DIRTRIM"] = "\(clampedDepth)"

                let shellName = URL(fileURLWithPath: shell).lastPathComponent.lowercased()
                let standardZshFlags: Set<String> = ["-l", "-i", "-il", "-li", "--login", "--interactive"]
                if shellName == "zsh",
                   extraArguments.isEmpty,
                   args.allSatisfy({ standardZshFlags.contains($0) }),
                   ensureControlDirectory,
                   let shimURL = ensureLocalZshShimDirectory(homeDirectory: homeDirectory) {
                    if let origZdotdir = normalizedNonEmpty(baseEnvironment["ZDOTDIR"]) {
                        additionalEnv["HARMONY_ORIG_ZDOTDIR"] = origZdotdir
                    }
                    additionalEnv["HARMONY_ZDOTDIR"] = shimURL.path
                    additionalEnv["ZDOTDIR"] = shimURL.path
                    additionalEnv["HARMONY_PROMPT_DIRTRIM"] = "\(clampedDepth)"
                }
            }

            let env = buildEnvironment(
                baseEnvironment: baseEnvironment,
                askpassConfig: askpassConfig,
                additionalEnvironment: additionalEnv
            )
            return SSHLaunchSpec(
                executable: shell,
                arguments: args + extraArguments,
                environment: env,
                workingDirectory: workDir,
                controlSocketPath: nil,
                usedCompactPromptWrapper: false
            )

        case .ssh:
            let env = buildEnvironment(baseEnvironment: baseEnvironment, askpassConfig: askpassConfig)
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
            let shouldWrapCompactPrompt = promptDirectoryTrimDepth > 0 && extraArguments.isEmpty
            if shouldWrapCompactPrompt {
                args.append("-t")
                args.append("--")
                args.append(built.target)
                args.append(compactPromptRemoteCommand(depth: promptDirectoryTrimDepth))
            } else {
                args.append("--")
                args.append(built.target)
                args.append(contentsOf: extraArguments)
            }

            return SSHLaunchSpec(
                executable: sshExecutable,
                arguments: args,
                environment: env,
                workingDirectory: homePath,
                controlSocketPath: built.controlSocket,
                usedCompactPromptWrapper: shouldWrapCompactPrompt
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

        guard (1 ... 65535).contains(session.port) else {
            throw SSHCommandError.invalidPort
        }

        let controlSocket = try ControlPathManager.socketPath(
            for: session,
            baseDirectory: controlDirectory,
            ensureDirectory: ensureControlDirectory
        )
        let keepAlive = session.keepAlive ?? defaultKeepAlive
        let connectTimeout = normalizedNonEmpty(session.proxyJump) != nil ? 60 : 15
        var args: [String] = [
            "-o", "ControlMaster=auto",
            "-S", controlSocket,
            "-o", keepAlive.controlPersistSeconds > 0 ? "ControlPersist=\(keepAlive.controlPersistSeconds)s" : "ControlPersist=no",
            "-o", "ConnectTimeout=\(connectTimeout)",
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

        if session.authMethod != .password,
           let identity = expandTilde(session.identityFilePath, homePath: homePath) {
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
        askpassConfig: AskpassLaunchConfig? = nil,
        additionalEnvironment: [String: String] = [:]
    ) -> [String] {
        var merged: [String: String] = [:]
        let passthroughKeys = ["HOME", "USER", "LOGNAME", "SHELL", "PATH", "SSH_AUTH_SOCK", "TMPDIR", "LC_CTYPE", "ZDOTDIR"]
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

        for (key, value) in additionalEnvironment {
            merged[key] = value
        }

        return merged.keys.sorted().map { "\($0)=\(merged[$0]!)" }
    }

    private static func ensureLocalZshShimDirectory(homeDirectory: URL) -> URL? {
        let shimDir = homeDirectory
            .appendingPathComponent(".harmony-term", isDirectory: true)
            .appendingPathComponent("shell", isDirectory: true)
            .appendingPathComponent("zsh", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: shimDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shimDir.path)

            let files: [String: String] = [
                ".zshenv": """
                typeset _ht_orig="${HARMONY_ORIG_ZDOTDIR:-$HOME}"
                ZDOTDIR="$_ht_orig"
                [[ -r "$ZDOTDIR/.zshenv" ]] && source "$ZDOTDIR/.zshenv"
                [[ "$ZDOTDIR" == "$_ht_orig" ]] && ZDOTDIR="$HARMONY_ZDOTDIR"
                unset _ht_orig
                """,
                ".zprofile": """
                typeset _ht_orig="${HARMONY_ORIG_ZDOTDIR:-$HOME}"
                ZDOTDIR="$_ht_orig"
                [[ -r "$ZDOTDIR/.zprofile" ]] && source "$ZDOTDIR/.zprofile"
                [[ "$ZDOTDIR" == "$_ht_orig" ]] && ZDOTDIR="$HARMONY_ZDOTDIR"
                unset _ht_orig
                """,
                ".zshrc": """
                typeset _ht_orig="${HARMONY_ORIG_ZDOTDIR:-$HOME}"
                if [[ "$HISTFILE" == "$HARMONY_ZDOTDIR/.zsh_history" ]]; then
                  HISTFILE="$_ht_orig/.zsh_history"
                fi
                ZDOTDIR="$_ht_orig"
                [[ -r "$ZDOTDIR/.zshrc" ]] && source "$ZDOTDIR/.zshrc"
                if [[ -n "${HARMONY_PROMPT_DIRTRIM:-}" && "${HARMONY_PROMPT_DIRTRIM}" -gt 0 ]] 2>/dev/null; then
                  if ! (( $+functions[prompt_p10k_precmd] || $+functions[starship_precmd] )); then
                    typeset _ht_d="${HARMONY_PROMPT_DIRTRIM}"
                    typeset _ht_n=$(( _ht_d + 1 ))
                    [[ -z "${_HT_ORIG_PROMPT+x}" ]] && _HT_ORIG_PROMPT="${PROMPT:-$PS1}"
                    if [[ "$PROMPT" != *"~|"* && "$PROMPT" != *"/|"* ]]; then
                      if [[ "$PROMPT" == *"%~"* ]]; then
                        PROMPT="${PROMPT//\\%~/%(${_ht_n}~|.../%${_ht_d}~|%~)}"
                      elif [[ "$PROMPT" == *"%/"* ]]; then
                        PROMPT="${PROMPT//\\%\\//%(${_ht_n}/|.../%${_ht_d}/|%/)}"
                      elif [[ "$PROMPT" == *"%d"* ]]; then
                        PROMPT="${PROMPT//\\%d/%(${_ht_n}/|.../%${_ht_d}/|%/)}"
                      fi
                    fi
                    unset _ht_d _ht_n
                  fi
                fi
                if [[ -o login && "$ZDOTDIR" == "$_ht_orig" ]]; then
                  ZDOTDIR="$HARMONY_ZDOTDIR"
                else
                  if [[ "$ZDOTDIR" == "$_ht_orig" && -z "${HARMONY_ORIG_ZDOTDIR:-}" ]]; then
                    unset ZDOTDIR
                  fi
                  unset HARMONY_ZDOTDIR HARMONY_ORIG_ZDOTDIR
                fi
                unset _ht_orig
                """,
                ".zlogin": """
                typeset _ht_orig="${HARMONY_ORIG_ZDOTDIR:-$HOME}"
                if [[ -n "${HARMONY_ORIG_ZDOTDIR:-}" ]]; then
                  ZDOTDIR="$HARMONY_ORIG_ZDOTDIR"
                else
                  unset ZDOTDIR
                fi
                [[ -r "$_ht_orig/.zlogin" ]] && source "$_ht_orig/.zlogin"
                unset HARMONY_ZDOTDIR HARMONY_ORIG_ZDOTDIR _ht_orig
                """,
            ]

            for (filename, content) in files {
                let fileURL = shimDir.appendingPathComponent(filename, isDirectory: false)
                let normalizedContent = content + "\n"
                if let existing = try? String(contentsOf: fileURL, encoding: .utf8), existing == normalizedContent {
                    continue
                }
                try normalizedContent.write(to: fileURL, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            }
            return shimDir
        } catch {
            return nil
        }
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
