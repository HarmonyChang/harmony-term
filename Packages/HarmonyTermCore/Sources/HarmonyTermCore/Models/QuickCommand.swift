import Foundation

public struct QuickCommand: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var command: String
    public var category: String
    public var appendNewline: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        command: String,
        category: String = "常用",
        appendNewline: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.command = command
        self.category = category
        self.appendNewline = appendNewline
        self.createdAt = createdAt
    }

    public var payloadToSend: String {
        appendNewline ? command + "\n" : command
    }
}

public final class QuickCommandStore: @unchecked Sendable {
    private struct FileEnvelope: Codable {
        var version: Int
        var commands: [QuickCommand]
    }

    private struct LossyFileEnvelope: Decodable {
        var version: Int?
        var commands: LossyCodableArray<QuickCommand>
    }

    public static let builtInDefaults: [QuickCommand] = [
        QuickCommand(title: "查看系统负载与内存", command: "uptime && free -h", category: "系统监控"),
        QuickCommand(title: "查看磁盘占用", command: "df -hT", category: "系统监控"),
        QuickCommand(title: "查看 Docker 容器", command: "docker ps --format \"table {{.Names}}\\t{{.Status}}\\t{{.Ports}}\"", category: "容器"),
        QuickCommand(title: "检查监听端口", command: "ss -tulpn || netstat -tulpn", category: "网络"),
    ]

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
                .appendingPathComponent("quick-commands.json", isDirectory: false)
        }
    }

    public func load() throws -> [QuickCommand] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            lock.withLock { writeLockedFlag = false; lastCorruptBackupPath = nil }
            return Self.builtInDefaults
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(FileEnvelope.self, from: data)
        lock.withLock { writeLockedFlag = false; lastCorruptBackupPath = nil }
        return SafeJSONBackup.deduplicateByID(envelope.commands).items
    }

    public func loadSafely() -> SafeStoreLoadResult<QuickCommand> {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            lock.withLock { writeLockedFlag = false; lastCorruptBackupPath = nil }
            return SafeStoreLoadResult(items: Self.builtInDefaults)
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let strict = try? decoder.decode(FileEnvelope.self, from: data) {
                let dedup = SafeJSONBackup.deduplicateByID(strict.commands)
                lock.withLock { writeLockedFlag = false; lastCorruptBackupPath = nil }
                let duplicateWarning = dedup.duplicateCount > 0
                    ? "快捷命令文件存在 \(dedup.duplicateCount) 条重复 ID 记录，已自动去重。"
                    : nil
                return SafeStoreLoadResult(
                    items: dedup.items,
                    droppedCount: dedup.duplicateCount,
                    warningMessage: duplicateWarning
                )
            }
            let lossy = try decoder.decode(LossyFileEnvelope.self, from: data)
            let dedup = SafeJSONBackup.deduplicateByID(lossy.commands.elements)
            let backupURL = SafeJSONBackup.backupCorruptedFile(at: fileURL)
            let allDropped = dedup.items.isEmpty && lossy.commands.droppedCount > 0
            lock.withLock { writeLockedFlag = allDropped; lastCorruptBackupPath = backupURL?.path }
            return SafeStoreLoadResult(
                items: allDropped ? Self.builtInDefaults : dedup.items,
                droppedCount: lossy.commands.droppedCount + dedup.duplicateCount,
                backupURL: backupURL,
                writeLocked: allDropped,
                warningMessage: allDropped
                    ? "快捷命令文件中全部 \(lossy.commands.droppedCount) 条记录均损坏，已备份原文件并暂停覆盖保存。"
                    : "快捷命令文件存在 \(lossy.commands.droppedCount) 条损坏记录，已备份原文件并保留有效记录。"
            )
        } catch {
            let backupURL = SafeJSONBackup.backupCorruptedFile(at: fileURL)
            lock.withLock { writeLockedFlag = true; lastCorruptBackupPath = backupURL?.path }
            return SafeStoreLoadResult(
                items: Self.builtInDefaults,
                backupURL: backupURL,
                writeLocked: true,
                warningMessage: "快捷命令文件解析失败，已备份至 \(backupURL?.lastPathComponent ?? "原目录") 并暂停覆盖保存。"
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

    public func save(_ commands: [QuickCommand]) throws {
        let dedup = SafeJSONBackup.deduplicateByID(commands).items
        let envelope = FileEnvelope(version: 1, commands: dedup)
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
}
