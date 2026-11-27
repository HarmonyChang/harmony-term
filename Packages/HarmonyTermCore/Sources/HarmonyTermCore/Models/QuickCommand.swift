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

public final class QuickCommandStore: Sendable {
    private struct FileEnvelope: Codable {
        var version: Int
        var commands: [QuickCommand]
    }

    public static let builtInDefaults: [QuickCommand] = [
        QuickCommand(title: "查看系统负载与内存", command: "uptime && free -h", category: "系统监控"),
        QuickCommand(title: "查看磁盘占用", command: "df -hT", category: "系统监控"),
        QuickCommand(title: "查看 Docker 容器", command: "docker ps --format \"table {{.Names}}\\t{{.Status}}\\t{{.Ports}}\"", category: "容器"),
        QuickCommand(title: "检查监听端口", command: "ss -tulpn || netstat -tulpn", category: "网络"),
    ]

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
                .appendingPathComponent("quick-commands.json", isDirectory: false)
        }
    }

    public func load() throws -> [QuickCommand] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return Self.builtInDefaults
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(FileEnvelope.self, from: data)
        return envelope.commands
    }

    public func save(_ commands: [QuickCommand]) throws {
        let dirURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let envelope = FileEnvelope(version: 1, commands: commands)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(envelope)
        try data.write(to: fileURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
