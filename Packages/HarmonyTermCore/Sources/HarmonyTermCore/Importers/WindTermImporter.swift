import Foundation

/// 单条导入候选项。
public struct ImportCandidate: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var session: Session
    public var selectedByDefault: Bool
    public var warnings: [String]
    public var isDuplicate: Bool

    public init(
        id: UUID = UUID(),
        session: Session,
        selectedByDefault: Bool,
        warnings: [String] = [],
        isDuplicate: Bool = false
    ) {
        self.id = id
        self.session = session
        self.selectedByDefault = selectedByDefault
        self.warnings = warnings
        self.isDuplicate = isDuplicate
    }
}

/// 导入扫描结果。
public struct ImportScanResult: Equatable, Sendable {
    public let sourceURL: URL
    public let candidates: [ImportCandidate]

    public init(sourceURL: URL, candidates: [ImportCandidate]) {
        self.sourceURL = sourceURL
        self.candidates = candidates
    }
}

/// WindTerm 会话导入器（只读解析 user.sessions，严禁读取 onekeys.config 等加密凭据）。
public enum WindTermImporter {
    public static func discoverSessionFiles(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        let profilesDir = homeDirectory
            .appendingPathComponent(".wind", isDirectory: true)
            .appendingPathComponent("profiles", isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: profilesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries
            .map {
                $0.appendingPathComponent("terminal", isDirectory: true)
                    .appendingPathComponent("user.sessions", isDirectory: false)
            }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { $0.path < $1.path }
    }

    public static func parse(
        fileURL: URL,
        existingSessions: [Session] = []
    ) throws -> ImportScanResult {
        var data = try Data(contentsOf: fileURL)
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            data = Data(data.dropFirst(3))
        }
        let rawObject = try JSONSerialization.jsonObject(with: data, options: [.json5Allowed])
        guard let items = rawObject as? [[String: Any]] else {
            return ImportScanResult(sourceURL: fileURL, candidates: [])
        }

        var candidates: [ImportCandidate] = []
        for item in items {
            guard let protoRaw = item["session.protocol"] as? String else { continue }
            switch protoRaw.uppercased() {
            case "SSH":
                if let candidate = parseSSHEntry(item, existingSessions: existingSessions) {
                    candidates.append(candidate)
                }
            case "SHELL":
                if let candidate = parseShellEntry(item, existingSessions: existingSessions) {
                    candidates.append(candidate)
                }
            default:
                continue
            }
        }
        return ImportScanResult(sourceURL: fileURL, candidates: candidates)
    }

    private static func parseSSHEntry(
        _ item: [String: Any],
        existingSessions: [Session]
    ) -> ImportCandidate? {
        guard let targetRaw = (item["session.target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !targetRaw.isEmpty else {
            return nil
        }

        var warnings: [String] = []
        let username: String
        let host: String
        if let atIdx = targetRaw.lastIndex(of: "@") {
            username = String(targetRaw[..<atIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            host = String(targetRaw[targetRaw.index(after: atIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            username = ""
            host = targetRaw
        }

        let hasOneKey = !((item["session.oneKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if username.isEmpty {
            warnings.append(hasOneKey ? "缺少用户名（原会话使用 WindTerm OneKey）" : "缺少用户名")
        }

        let port = (item["session.port"] as? Int) ?? 22
        let label = ((item["session.label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? host
        let group = (item["session.group"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let identityPath = (item["ssh.identityFilePath.macos"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyIdentity = (identityPath?.isEmpty == false) ? identityPath : nil
        let authMethod: AuthMethod = nonEmptyIdentity != nil ? .privateKey : (hasOneKey ? .password : .agent)

        let verifyFingerprint = item["ssh.verifyServerFingerprint"] as? Bool
        let hostKeyPolicy: HostKeyPolicy = .acceptNew
        if verifyFingerprint == false {
            warnings.append("原配置关闭了主机指纹校验，已安全调整为「首次信任」")
        }

        var keepAlive: KeepAliveConfig?
        if let interval = item["session.keepAlive"] as? Int, interval > 0 {
            keepAlive = KeepAliveConfig(serverAliveInterval: interval)
        }

        let externalId = (item["session.uuid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = Session(
            name: label,
            group: group,
            protocolType: .ssh,
            host: host,
            port: (1 ... 65535).contains(port) ? port : 22,
            username: username,
            authMethod: authMethod,
            identityFilePath: nonEmptyIdentity,
            hostKeyPolicy: hostKeyPolicy,
            keepAlive: keepAlive,
            importSource: "windterm",
            externalId: externalId
        )

        let duplicate = isDuplicateSession(session, existingSessions: existingSessions)
        return ImportCandidate(
            session: session,
            selectedByDefault: !duplicate,
            warnings: warnings,
            isDuplicate: duplicate
        )
    }

    private static func parseShellEntry(
        _ item: [String: Any],
        existingSessions: [Session]
    ) -> ImportCandidate? {
        guard let targetRaw = (item["session.target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !targetRaw.isEmpty else {
            return nil
        }
        let label = ((item["session.label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? URL(fileURLWithPath: targetRaw).lastPathComponent
        let group = (item["session.group"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let argsRaw = (item["process.arguments"] as? String) ?? "-l"
        let args = argsRaw.split(whereSeparator: \.isWhitespace).map(String.init)
        let workDirRaw = (item["process.workingDirectory"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedWorkDir = workDirRaw?.replacingOccurrences(of: "${HomeDir}", with: "~")
        let externalId = (item["session.uuid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let session = Session(
            name: label,
            group: group,
            protocolType: .localShell,
            shellPath: targetRaw,
            shellArguments: args.isEmpty ? ["-l"] : args,
            workingDirectory: (normalizedWorkDir?.isEmpty == false) ? normalizedWorkDir : "~",
            importSource: "windterm",
            externalId: externalId
        )

        let duplicate = isDuplicateSession(session, existingSessions: existingSessions)
        return ImportCandidate(
            session: session,
            selectedByDefault: false,
            warnings: ["外部本地命令，请核实 Shell 路径与参数安全后再勾选"],
            isDuplicate: duplicate
        )
    }

    static func isDuplicateSession(_ candidate: Session, existingSessions: [Session]) -> Bool {
        existingSessions.contains { existing in
            if let extA = candidate.externalId, !extA.isEmpty,
               let extB = existing.externalId, !extB.isEmpty,
               extA == extB {
                return true
            }
            guard existing.protocolType == candidate.protocolType else { return false }
            switch candidate.protocolType {
            case .ssh:
                return existing.host.caseInsensitiveCompare(candidate.host) == .orderedSame
                    && existing.port == candidate.port
                    && existing.username == candidate.username
            case .localShell:
                return existing.shellPath == candidate.shellPath
                    && existing.workingDirectory == candidate.workingDirectory
            }
        }
    }
}
