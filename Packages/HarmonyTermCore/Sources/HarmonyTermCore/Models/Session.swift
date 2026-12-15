import Foundation

/// 会话协议类型。
public enum SessionProtocol: String, Codable, CaseIterable, Sendable {
    case ssh
    case localShell

    public var displayName: String {
        switch self {
        case .ssh: return "SSH"
        case .localShell: return "本地终端"
        }
    }
}

/// 主机指纹校验策略。
public enum HostKeyPolicy: String, Codable, CaseIterable, Sendable {
    case acceptNew
    case strict
    case ignore

    public var displayName: String {
        switch self {
        case .acceptNew: return "首次信任"
        case .strict: return "严格校验"
        case .ignore: return "忽略校验"
        }
    }
}

/// SSH 认证方式。
public enum AuthMethod: String, Codable, CaseIterable, Sendable {
    case privateKey
    case password
    case agent

    public var displayName: String {
        switch self {
        case .privateKey: return "私钥"
        case .password: return "密码"
        case .agent: return "SSH Agent"
        }
    }
}

/// 连接保活与防闲置配置。
public struct KeepAliveConfig: Codable, Hashable, Sendable {
    /// ServerAliveInterval（秒），0 表示关闭。
    public var serverAliveInterval: Int
    /// ServerAliveCountMax。
    public var serverAliveCountMax: Int
    /// ControlPersist（秒），0 表示关闭（不后台驻留）。
    public var controlPersistSeconds: Int
    /// 是否开启防闲置主动输入（应对服务器 TMOUT 等配置）。
    public var antiIdleEnabled: Bool
    /// 防闲置发送间隔（秒）。
    public var antiIdleIntervalSeconds: Int
    /// 防闲置发送负载（默认 NUL 字符）。
    public var antiIdlePayload: String

    public init(
        serverAliveInterval: Int = 30,
        serverAliveCountMax: Int = 4,
        controlPersistSeconds: Int = 600,
        antiIdleEnabled: Bool = false,
        antiIdleIntervalSeconds: Int = 240,
        antiIdlePayload: String = "\0"
    ) {
        self.serverAliveInterval = serverAliveInterval
        self.serverAliveCountMax = serverAliveCountMax
        self.controlPersistSeconds = controlPersistSeconds
        self.antiIdleEnabled = antiIdleEnabled
        self.antiIdleIntervalSeconds = antiIdleIntervalSeconds
        self.antiIdlePayload = antiIdlePayload
    }
}

/// 会话配置模型（不含密码、私钥口令等敏感凭据）。
public struct Session: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// 空字符串表示“未分组”。
    public var group: String
    public var protocolType: SessionProtocol

    // MARK: - SSH 字段

    public var host: String
    /// 从 ~/.ssh/config 导入且保留 Host 别名时记录解析后的 HostName，便于 askpass 校验密码提示归属。
    public var resolvedHostName: String?
    public var port: Int
    public var username: String
    public var authMethod: AuthMethod
    public var identityFilePath: String?
    public var hostKeyPolicy: HostKeyPolicy
    public var proxyJump: String?

    // MARK: - 本地 Shell 字段

    public var shellPath: String?
    public var shellArguments: [String]
    public var workingDirectory: String?

    // MARK: - 通用字段

    /// 为 nil 时继承全局默认保活配置。
    public var keepAlive: KeepAliveConfig?
    /// 为 nil 时跟随全局终端目录精简设置；0 为关闭；1~3 为保留目录级数。
    public var promptDirectoryTrimDepth: Int?
    public var isFavorite: Bool
    public var notes: String?
    public var importSource: String?
    public var externalId: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        group: String = "",
        protocolType: SessionProtocol = .ssh,
        host: String = "",
        resolvedHostName: String? = nil,
        port: Int = 22,
        username: String = "",
        authMethod: AuthMethod = .privateKey,
        identityFilePath: String? = nil,
        hostKeyPolicy: HostKeyPolicy = .acceptNew,
        proxyJump: String? = nil,
        shellPath: String? = nil,
        shellArguments: [String] = ["-l"],
        workingDirectory: String? = nil,
        keepAlive: KeepAliveConfig? = nil,
        promptDirectoryTrimDepth: Int? = nil,
        isFavorite: Bool = false,
        notes: String? = nil,
        importSource: String? = nil,
        externalId: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.protocolType = protocolType
        self.host = host
        self.resolvedHostName = resolvedHostName
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.identityFilePath = identityFilePath
        self.hostKeyPolicy = hostKeyPolicy
        self.proxyJump = proxyJump
        self.shellPath = shellPath
        self.shellArguments = shellArguments
        self.workingDirectory = workingDirectory
        self.keepAlive = keepAlive
        self.promptDirectoryTrimDepth = promptDirectoryTrimDepth
        self.isFavorite = isFavorite
        self.notes = notes
        self.importSource = importSource
        self.externalId = externalId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case group
        case protocolType
        case host
        case resolvedHostName
        case port
        case username
        case authMethod
        case identityFilePath
        case hostKeyPolicy
        case proxyJump
        case shellPath
        case shellArguments
        case workingDirectory
        case keepAlive
        case promptDirectoryTrimDepth
        case isFavorite
        case notes
        case importSource
        case externalId
        case createdAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
        self.protocolType = try c.decodeIfPresent(SessionProtocol.self, forKey: .protocolType) ?? .ssh
        self.host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        self.resolvedHostName = try c.decodeIfPresent(String.self, forKey: .resolvedHostName)
        self.port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        self.username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        self.authMethod = try c.decodeIfPresent(AuthMethod.self, forKey: .authMethod) ?? .privateKey
        self.identityFilePath = try c.decodeIfPresent(String.self, forKey: .identityFilePath)
        self.hostKeyPolicy = try c.decodeIfPresent(HostKeyPolicy.self, forKey: .hostKeyPolicy) ?? .acceptNew
        self.proxyJump = try c.decodeIfPresent(String.self, forKey: .proxyJump)
        self.shellPath = try c.decodeIfPresent(String.self, forKey: .shellPath)
        self.shellArguments = try c.decodeIfPresent([String].self, forKey: .shellArguments) ?? ["-l"]
        self.workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        self.keepAlive = try c.decodeIfPresent(KeepAliveConfig.self, forKey: .keepAlive)
        self.promptDirectoryTrimDepth = try c.decodeIfPresent(Int.self, forKey: .promptDirectoryTrimDepth)
        self.isFavorite = try c.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        self.notes = try c.decodeIfPresent(String.self, forKey: .notes)
        self.importSource = try c.decodeIfPresent(String.self, forKey: .importSource)
        self.externalId = try c.decodeIfPresent(String.self, forKey: .externalId)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    /// SSH 会话缺少主机或用户名时标记为待补全。
    public var needsCompletion: Bool {
        guard protocolType == .ssh else { return false }
        return host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 比较与另一会话配置相比，是否存在影响网络连接的参数变更（改名/分组/收藏/备注不视为连接变更）。
    public func hasConnectionRelevantChanges(comparedTo other: Session) -> Bool {
        protocolType != other.protocolType
            || host != other.host
            || port != other.port
            || username != other.username
            || authMethod != other.authMethod
            || identityFilePath != other.identityFilePath
            || hostKeyPolicy != other.hostKeyPolicy
            || proxyJump != other.proxyJump
            || keepAlive != other.keepAlive
            || promptDirectoryTrimDepth != other.promptDirectoryTrimDepth
            || shellPath != other.shellPath
            || shellArguments != other.shellArguments
            || workingDirectory != other.workingDirectory
    }

    /// 供侧栏和状态栏展示的地址文案。
    public var displayAddress: String {
        switch protocolType {
        case .ssh:
            let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            let hostPart = trimmedHost.isEmpty ? "未配置主机" : trimmedHost
            if trimmedUser.isEmpty {
                return "\(hostPart):\(port)"
            }
            return "\(trimmedUser)@\(hostPart):\(port)"
        case .localShell:
            let path = shellPath?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let path, !path.isEmpty {
                return URL(fileURLWithPath: path).lastPathComponent
            }
            return "zsh"
        }
    }
}

/// 会话分组结果。
public struct SessionGroup: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let sessions: [Session]

    public init(name: String, sessions: [Session]) {
        self.name = name
        self.sessions = sessions
    }
}

/// 会话持久化存储（JSON 文件，目录权限 0700，原子写入，损坏自动备份防覆盖）。
public final class SessionStore: @unchecked Sendable {
    private struct FileEnvelope: Codable {
        var version: Int
        var sessions: [Session]
    }

    private struct LossyFileEnvelope: Decodable {
        var version: Int?
        var sessions: LossyCodableArray<Session>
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
                .appendingPathComponent("sessions.json", isDirectory: false)
        }
    }

    public func load() throws -> [Session] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            lock.withLock {
                writeLockedFlag = false
                lastCorruptBackupPath = nil
            }
            return []
        }
        let data = try Data(contentsOf: fileURL)
        if data.isEmpty {
            lock.withLock {
                writeLockedFlag = false
                lastCorruptBackupPath = nil
            }
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(FileEnvelope.self, from: data)
        lock.withLock {
            writeLockedFlag = false
            lastCorruptBackupPath = nil
        }
        return SafeJSONBackup.deduplicateByID(envelope.sessions).items
    }

    /// 容错加载会话：若部分条目损坏则备份原文件并保留有效条目；若整体损坏则备份原文件并锁定本次写入防止覆盖清空。
    public func loadSafely() -> SafeStoreLoadResult<Session> {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            lock.withLock {
                writeLockedFlag = false
                lastCorruptBackupPath = nil
            }
            return SafeStoreLoadResult(items: [])
        }
        do {
            let data = try Data(contentsOf: fileURL)
            if data.isEmpty {
                lock.withLock {
                    writeLockedFlag = false
                    lastCorruptBackupPath = nil
                }
                return SafeStoreLoadResult(items: [])
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let strict = try? decoder.decode(FileEnvelope.self, from: data) {
                let dedup = SafeJSONBackup.deduplicateByID(strict.sessions)
                lock.withLock {
                    writeLockedFlag = false
                    lastCorruptBackupPath = nil
                }
                let duplicateWarning = dedup.duplicateCount > 0
                    ? "会话文件存在 \(dedup.duplicateCount) 条重复 ID 记录，已自动保留首次出现项。"
                    : nil
                return SafeStoreLoadResult(
                    items: dedup.items,
                    droppedCount: dedup.duplicateCount,
                    warningMessage: duplicateWarning
                )
            }
            let lossy = try decoder.decode(LossyFileEnvelope.self, from: data)
            let dedup = SafeJSONBackup.deduplicateByID(lossy.sessions.elements)
            let backupURL = SafeJSONBackup.backupCorruptedFile(at: fileURL)
            let allDropped = dedup.items.isEmpty && lossy.sessions.droppedCount > 0
            lock.withLock {
                writeLockedFlag = allDropped
                lastCorruptBackupPath = backupURL?.path
            }
            let dupSuffix = dedup.duplicateCount > 0 ? "（另已去重 \(dedup.duplicateCount) 条重复 ID）" : ""
            let msg = allDropped
                ? "会话文件中全部 \(lossy.sessions.droppedCount) 条记录均损坏，已备份至 \(backupURL?.lastPathComponent ?? "同目录") 并暂停覆盖保存。"
                : "会话文件存在 \(lossy.sessions.droppedCount) 条损坏记录，已自动跳过并保留其余 \(dedup.items.count) 条\(dupSuffix)（原文件已备份至 \(backupURL?.lastPathComponent ?? "同目录")）。"
            return SafeStoreLoadResult(
                items: dedup.items,
                droppedCount: lossy.sessions.droppedCount + dedup.duplicateCount,
                backupURL: backupURL,
                writeLocked: allDropped,
                warningMessage: msg
            )
        } catch {
            let backupURL = SafeJSONBackup.backupCorruptedFile(at: fileURL)
            lock.withLock {
                writeLockedFlag = true
                lastCorruptBackupPath = backupURL?.path
            }
            let backupHint = backupURL.map { "原文件已自动备份至 \($0.path)，" } ?? ""
            let msg = "会话文件解析失败（\(error.localizedDescription)）。\(backupHint)本次会话已暂停写入以防覆盖原有数据。"
            return SafeStoreLoadResult(
                items: [],
                backupURL: backupURL,
                writeLocked: true,
                warningMessage: msg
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

    public func save(_ sessions: [Session]) throws {
        let dedup = SafeJSONBackup.deduplicateByID(sessions).items
        let envelope = FileEnvelope(version: 1, sessions: dedup)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(envelope)
        try lock.withLock {
            if writeLockedFlag {
                throw SafeStorageError.writeLocked(fileName: fileURL.lastPathComponent, backupPath: lastCorruptBackupPath)
            }
            try SafeJSONBackup.writePrivateFileAtomically(data: data, to: fileURL, excludeFromBackup: false)
        }
    }

    /// 按分组整理会话：支持大小写不敏感检索、收藏组置顶、空分组归入“未分组”。
    public static func groupedSessions(from sessions: [Session], query: String = "") -> [SessionGroup] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = sessions.filter { session in
            guard !trimmedQuery.isEmpty else { return true }
            return session.name.lowercased().contains(trimmedQuery)
                || session.host.lowercased().contains(trimmedQuery)
                || session.username.lowercased().contains(trimmedQuery)
                || session.group.lowercased().contains(trimmedQuery)
                || (session.shellPath?.lowercased().contains(trimmedQuery) ?? false)
        }

        var result: [SessionGroup] = []
        let favorites = filtered
            .filter(\.isFavorite)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if !favorites.isEmpty {
            result.append(SessionGroup(name: "收藏", sessions: favorites))
        }

        var buckets: [String: [Session]] = [:]
        for session in filtered {
            let groupName = session.group.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = groupName.isEmpty ? "未分组" : groupName
            buckets[key, default: []].append(session)
        }

        let sortedGroupNames = buckets.keys.sorted { lhs, rhs in
            if lhs == "未分组" { return false }
            if rhs == "未分组" { return true }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }

        for groupName in sortedGroupNames {
            let items = (buckets[groupName] ?? []).sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            result.append(SessionGroup(name: groupName, sessions: items))
        }
        return result
    }

    /// 提取全部已有非空分组名（去重、去空白、排除保留显示名，按本地化不区分大小写排序）。
    public static func existingGroupNames(from sessions: [Session]) -> [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for session in sessions {
            let trimmed = session.group.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed != "未分组",
                  trimmed != "收藏",
                  seen.insert(trimmed).inserted else {
                continue
            }
            names.append(trimmed)
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

/// 同一会话打开多标签时的序号分配与标题拼接。
public enum TabTitleAllocator {
    public static func nextInstanceNumber(existingNumbers: some Sequence<Int>) -> Int {
        let used = Set(existingNumbers)
        var candidate = 1
        while used.contains(candidate) {
            candidate += 1
        }
        return candidate
    }

    public static func formattedTitle(baseName: String, instanceNumber: Int) -> String {
        let cleanBase = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = cleanBase.isEmpty ? "会话" : cleanBase
        return instanceNumber <= 1 ? title : "\(title) \(instanceNumber)"
    }
}

/// 新建 / 编辑会话表单的 SSH 必填参数与认证凭据校验。
public enum SessionFormValidator {
    public static func validateSSH(
        host: String,
        portText: String,
        username: String = "",
        proxyJump: String = "",
        authMethod: AuthMethod,
        identityFilePath: String,
        passwordInput: String,
        isVaultInitialized: Bool,
        isVaultUnlocked: Bool,
        hasSavedPassword: Bool,
        canReuseLockedPasswordCredential: Bool
    ) -> String? {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedHost.isEmpty {
            return "请填写主机地址"
        }
        guard SSHCommandBuilder.isValidSSHParameterToken(trimmedHost, allowEmpty: false) else {
            return SSHCommandError.invalidHost.errorDescription
        }
        guard SSHCommandBuilder.isValidSSHParameterToken(username, allowEmpty: true) else {
            return SSHCommandError.invalidUsername.errorDescription
        }
        guard SSHCommandBuilder.isValidSSHParameterToken(proxyJump, allowEmpty: true) else {
            return SSHCommandError.invalidProxyJump.errorDescription
        }

        guard let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1 ... 65535).contains(port) else {
            return "端口必须为 1 到 65535 之间的整数"
        }

        switch authMethod {
        case .privateKey:
            if identityFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "认证方式为私钥时，必须选择或填写私钥文件"
            }
            return nil

        case .password:
            if !isVaultInitialized {
                return "认证方式为密码时，请先开启软件全局密码锁并填写登录密码"
            }
            if !isVaultUnlocked {
                return canReuseLockedPasswordCredential
                    ? nil
                    : "认证方式为密码时，请先解锁软件全局密码锁并填写登录密码"
            }
            if passwordInput.isEmpty && !hasSavedPassword {
                return "认证方式为密码时，必须填写登录密码"
            }
            return nil

        case .agent:
            return nil
        }
    }
}
