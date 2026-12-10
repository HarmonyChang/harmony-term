import Foundation

public enum SFTPPacketType: UInt8, Sendable, Equatable {
    case `init` = 1
    case version = 2
    case open = 3
    case close = 4
    case read = 5
    case write = 6
    case lstat = 7
    case fstat = 8
    case setstat = 9
    case fsetstat = 10
    case opendir = 11
    case readdir = 12
    case remove = 13
    case mkdir = 14
    case rmdir = 15
    case realpath = 16
    case stat = 17
    case rename = 18
    case readlink = 19
    case symlink = 20
    case status = 101
    case handle = 102
    case data = 103
    case name = 104
    case attrs = 105
    case extended = 200
    case extendedReply = 201
}

public enum SFTPStatusCode: UInt32, Sendable, Equatable {
    case ok = 0
    case eof = 1
    case noSuchFile = 2
    case permissionDenied = 3
    case failure = 4
    case badMessage = 5
    case noConnection = 6
    case connectionLost = 7
    case opUnsupported = 8

    public init(rawStatus: UInt32) {
        self = SFTPStatusCode(rawValue: rawStatus) ?? .failure
    }
}

public struct SFTPOpenFlags: OptionSet, Sendable, Equatable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let read = SFTPOpenFlags(rawValue: 0x0000_0001)
    public static let write = SFTPOpenFlags(rawValue: 0x0000_0002)
    public static let append = SFTPOpenFlags(rawValue: 0x0000_0004)
    public static let creat = SFTPOpenFlags(rawValue: 0x0000_0008)
    public static let trunc = SFTPOpenFlags(rawValue: 0x0000_0010)
    public static let excl = SFTPOpenFlags(rawValue: 0x0000_0020)
}

public struct SFTPAttributeFlags: OptionSet, Sendable, Equatable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let size = SFTPAttributeFlags(rawValue: 0x0000_0001)
    public static let uidgid = SFTPAttributeFlags(rawValue: 0x0000_0002)
    public static let permissions = SFTPAttributeFlags(rawValue: 0x0000_0004)
    public static let acmodtime = SFTPAttributeFlags(rawValue: 0x0000_0008)
    public static let extended = SFTPAttributeFlags(rawValue: 0x8000_0000)
}

public enum SFTPFileType: String, Sendable, Equatable, Hashable {
    case regular
    case directory
    case symlink
    case fifo
    case socket
    case charDevice
    case blockDevice
    case unknown
}

public struct SFTPFileAttributes: Sendable, Equatable, Hashable {
    public var size: UInt64?
    public var uid: UInt32?
    public var gid: UInt32?
    public var permissions: UInt32?
    public var accessTime: UInt32?
    public var modificationTime: UInt32?
    public var extended: [SFTPExtendedAttribute]

    public init(
        size: UInt64? = nil,
        uid: UInt32? = nil,
        gid: UInt32? = nil,
        permissions: UInt32? = nil,
        accessTime: UInt32? = nil,
        modificationTime: UInt32? = nil,
        extended: [SFTPExtendedAttribute] = []
    ) {
        self.size = size
        self.uid = uid
        self.gid = gid
        self.permissions = permissions
        self.accessTime = accessTime
        self.modificationTime = modificationTime
        self.extended = extended
    }

    public var fileType: SFTPFileType {
        guard let permissions else { return .unknown }
        switch permissions & 0o170000 {
        case 0o100000:
            return .regular
        case 0o040000:
            return .directory
        case 0o120000:
            return .symlink
        case 0o010000:
            return .fifo
        case 0o140000:
            return .socket
        case 0o020000:
            return .charDevice
        case 0o060000:
            return .blockDevice
        default:
            return .unknown
        }
    }

    public var isDirectory: Bool { fileType == .directory }
    public var isSymlink: Bool { fileType == .symlink }
    public var isRegularFile: Bool { fileType == .regular }

    public var unixMode: UInt32? {
        permissions.map { $0 & 0o7777 }
    }

    public var permissionsOctalString: String {
        guard let unixMode else { return "---" }
        return String(format: "%04o", unixMode)
    }

    public var permissionsSymbolicString: String {
        guard let permissions else { return "----------" }
        let kind: Character = switch fileType {
        case .directory: "d"
        case .symlink: "l"
        case .fifo: "p"
        case .socket: "s"
        case .charDevice: "c"
        case .blockDevice: "b"
        case .regular, .unknown: "-"
        }
        let mode = permissions & 0o7777
        let rwx = [
            (mode & 0o400) != 0 ? "r" : "-",
            (mode & 0o200) != 0 ? "w" : "-",
            (mode & 0o100) != 0 ? ((mode & 0o4000) != 0 ? "s" : "x") : ((mode & 0o4000) != 0 ? "S" : "-"),
            (mode & 0o040) != 0 ? "r" : "-",
            (mode & 0o020) != 0 ? "w" : "-",
            (mode & 0o010) != 0 ? ((mode & 0o2000) != 0 ? "s" : "x") : ((mode & 0o2000) != 0 ? "S" : "-"),
            (mode & 0o004) != 0 ? "r" : "-",
            (mode & 0o002) != 0 ? "w" : "-",
            (mode & 0o001) != 0 ? ((mode & 0o1000) != 0 ? "t" : "x") : ((mode & 0o1000) != 0 ? "T" : "-"),
        ].joined()
        return "\(kind)\(rwx)"
    }

    public var modificationDate: Date? {
        modificationTime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    public func encode(to writer: inout SFTPBufferWriter) {
        var flags = SFTPAttributeFlags()
        if size != nil { flags.insert(.size) }
        if uid != nil || gid != nil { flags.insert(.uidgid) }
        if permissions != nil { flags.insert(.permissions) }
        if accessTime != nil || modificationTime != nil { flags.insert(.acmodtime) }
        if !extended.isEmpty { flags.insert(.extended) }

        writer.writeUInt32(flags.rawValue)
        if let size { writer.writeUInt64(size) }
        if uid != nil || gid != nil {
            writer.writeUInt32(uid ?? 0)
            writer.writeUInt32(gid ?? 0)
        }
        if let permissions { writer.writeUInt32(permissions) }
        if accessTime != nil || modificationTime != nil {
            writer.writeUInt32(accessTime ?? modificationTime ?? 0)
            writer.writeUInt32(modificationTime ?? accessTime ?? 0)
        }
        if !extended.isEmpty {
            writer.writeUInt32(UInt32(extended.count))
            for item in extended {
                writer.writeString(item.type)
                writer.writeString(item.data)
            }
        }
    }

    public static func decode(from reader: inout SFTPBufferReader) throws -> SFTPFileAttributes {
        let rawFlags = try reader.readUInt32()
        let flags = SFTPAttributeFlags(rawValue: rawFlags)

        var attrs = SFTPFileAttributes()
        if flags.contains(.size) {
            attrs.size = try reader.readUInt64()
        }
        if flags.contains(.uidgid) {
            attrs.uid = try reader.readUInt32()
            attrs.gid = try reader.readUInt32()
        }
        if flags.contains(.permissions) {
            attrs.permissions = try reader.readUInt32()
        }
        if flags.contains(.acmodtime) {
            attrs.accessTime = try reader.readUInt32()
            attrs.modificationTime = try reader.readUInt32()
        }
        if flags.contains(.extended) {
            let count = try reader.readUInt32()
            var ext: [SFTPExtendedAttribute] = []
            ext.reserveCapacity(Int(min(count, 256)))
            for _ in 0..<count {
                let type = try reader.readString()
                let data = try reader.readString()
                ext.append(SFTPExtendedAttribute(type: type, data: data))
            }
            attrs.extended = ext
        }
        return attrs
    }
}

public struct SFTPExtendedAttribute: Sendable, Equatable, Hashable {
    public var type: String
    public var data: String

    public init(type: String, data: String) {
        self.type = type
        self.data = data
    }
}

public struct SFTPDirectoryEntry: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let longName: String
    public let attributes: SFTPFileAttributes
    public var symlinkTarget: String?
    public var symlinkTargetIsDirectory: Bool

    public init(
        name: String,
        path: String,
        longName: String,
        attributes: SFTPFileAttributes,
        symlinkTarget: String? = nil,
        symlinkTargetIsDirectory: Bool = false
    ) {
        self.name = name
        self.path = path
        self.longName = longName
        self.attributes = attributes
        self.symlinkTarget = symlinkTarget
        self.symlinkTargetIsDirectory = symlinkTargetIsDirectory
    }

    public var isDirectory: Bool {
        attributes.isDirectory || (attributes.isSymlink && symlinkTargetIsDirectory)
    }

    public var isSymlink: Bool {
        attributes.isSymlink
    }

    public var fileSize: UInt64 {
        attributes.size ?? 0
    }

    public var ownerDisplayName: String {
        let parts = longName.split(whereSeparator: \.isWhitespace)
        if parts.count >= 4,
           parts[0].count >= 10,
           "-dlbcps".contains(parts[0].first ?? " ") {
            return String(parts[2])
        }
        return attributes.uid.map(String.init) ?? "--"
    }

    public var groupDisplayName: String {
        let parts = longName.split(whereSeparator: \.isWhitespace)
        if parts.count >= 4,
           parts[0].count >= 10,
           "-dlbcps".contains(parts[0].first ?? " ") {
            return String(parts[3])
        }
        return attributes.gid.map(String.init) ?? "--"
    }

    public var ownerGroupDisplay: String {
        let owner = ownerDisplayName
        let group = groupDisplayName
        if owner == "--" {
            return "--"
        }
        if group == "--" {
            return owner
        }
        return "\(owner):\(group)"
    }
}

public struct SFTPStatVFS: Sendable, Equatable {
    public let blockSize: UInt64
    public let fragmentSize: UInt64
    public let totalBlocks: UInt64
    public let freeBlocks: UInt64
    public let availableBlocks: UInt64
    public let totalFiles: UInt64
    public let freeFiles: UInt64
    public let availableFiles: UInt64
    public let filesystemID: UInt64
    public let flags: UInt64
    public let maxFilenameLength: UInt64

    public init(
        blockSize: UInt64,
        fragmentSize: UInt64,
        totalBlocks: UInt64,
        freeBlocks: UInt64,
        availableBlocks: UInt64,
        totalFiles: UInt64,
        freeFiles: UInt64,
        availableFiles: UInt64,
        filesystemID: UInt64,
        flags: UInt64,
        maxFilenameLength: UInt64
    ) {
        self.blockSize = blockSize
        self.fragmentSize = fragmentSize
        self.totalBlocks = totalBlocks
        self.freeBlocks = freeBlocks
        self.availableBlocks = availableBlocks
        self.totalFiles = totalFiles
        self.freeFiles = freeFiles
        self.availableFiles = availableFiles
        self.filesystemID = filesystemID
        self.flags = flags
        self.maxFilenameLength = maxFilenameLength
    }

    public var effectiveBlockSize: UInt64 {
        fragmentSize > 0 ? fragmentSize : blockSize
    }

    public var totalBytes: UInt64 {
        totalBlocks.multipliedReportingOverflow(by: effectiveBlockSize).partialValue
    }

    public var availableBytes: UInt64 {
        availableBlocks.multipliedReportingOverflow(by: effectiveBlockSize).partialValue
    }

    public var usedBytes: UInt64 {
        let free = freeBlocks.multipliedReportingOverflow(by: effectiveBlockSize).partialValue
        return totalBytes >= free ? totalBytes - free : 0
    }
}

public enum SFTPError: Error, LocalizedError, Sendable, Equatable {
    case notConnected
    case alreadyConnected
    case connectionClosed(String)
    case protocolViolation(String)
    case unsupportedVersion(UInt32)
    case status(code: SFTPStatusCode, message: String, languageTag: String)
    case localIO(String)
    case cancelled
    case fileTooLarge(actual: UInt64, limit: Int)

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "SFTP 会话尚未连接"
        case .alreadyConnected:
            return "SFTP 会话已连接"
        case .connectionClosed(let detail):
            return detail.isEmpty ? "SFTP 连接已关闭" : "SFTP 连接已关闭：\(detail)"
        case .protocolViolation(let detail):
            return "SFTP 协议解析错误：\(detail)"
        case .unsupportedVersion(let version):
            return "不支持的 SFTP 协议版本：\(version)"
        case .status(let code, let message, _):
            return message.isEmpty ? "SFTP 错误（\(code.rawValue)）" : message
        case .localIO(let detail):
            return "本地文件读写失败：\(detail)"
        case .cancelled:
            return "操作已取消"
        case let .fileTooLarge(actual, limit):
            let actualMB = String(format: "%.1f", Double(actual) / (1024 * 1024))
            let limitMB = limit / (1024 * 1024)
            return "文件大小 \(actualMB) MB 超过限制（\(limitMB) MB）"
        }
    }
}

public struct SFTPBufferWriter: Sendable {
    public private(set) var data = Data()

    public init(capacity: Int = 128) {
        data.reserveCapacity(capacity)
    }

    public mutating func writeUInt8(_ value: UInt8) {
        data.append(value)
    }

    public mutating func writeUInt32(_ value: UInt32) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }

    public mutating func writeUInt64(_ value: UInt64) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }

    public mutating func writeData(_ bytes: Data) {
        writeUInt32(UInt32(bytes.count))
        data.append(bytes)
    }

    public mutating func writeString(_ string: String) {
        writeData(Data(string.utf8))
    }

    public mutating func writeRaw(_ bytes: Data) {
        data.append(bytes)
    }

    public static func frame(type: SFTPPacketType, payload: Data = Data()) -> Data {
        let packetLength = UInt32(1 + payload.count)
        var writer = SFTPBufferWriter(capacity: 5 + payload.count)
        writer.writeUInt32(packetLength)
        writer.writeUInt8(type.rawValue)
        writer.writeRaw(payload)
        return writer.data
    }
}

public struct SFTPBufferReader: Sendable {
    private let data: Data
    private var offset: Int

    public init(data: Data) {
        self.data = data
        self.offset = data.startIndex
    }

    public var remainingBytes: Int {
        data.endIndex - offset
    }

    public mutating func readUInt8() throws -> UInt8 {
        guard offset < data.endIndex else {
            throw SFTPError.protocolViolation("Unexpected EOF while reading UInt8")
        }
        let value = data[offset]
        offset = data.index(after: offset)
        return value
    }

    public mutating func readUInt32() throws -> UInt32 {
        guard offset + 4 <= data.endIndex else {
            throw SFTPError.protocolViolation("Unexpected EOF while reading UInt32")
        }
        var value: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &value) { dest in
            data.copyBytes(to: dest, from: offset..<(offset + 4))
        }
        offset += 4
        return UInt32(bigEndian: value)
    }

    public mutating func readUInt64() throws -> UInt64 {
        guard offset + 8 <= data.endIndex else {
            throw SFTPError.protocolViolation("Unexpected EOF while reading UInt64")
        }
        var value: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &value) { dest in
            data.copyBytes(to: dest, from: offset..<(offset + 8))
        }
        offset += 8
        return UInt64(bigEndian: value)
    }

    public mutating func readData() throws -> Data {
        let count = Int(try readUInt32())
        guard count >= 0, offset + count <= data.endIndex else {
            throw SFTPError.protocolViolation("Invalid length prefix \(count)")
        }
        let slice = data[offset..<(offset + count)]
        offset += count
        return Data(slice)
    }

    public mutating func readString() throws -> String {
        let bytes = try readData()
        return String(decoding: bytes, as: UTF8.self)
    }
}

public enum SFTPPath {
    public static func isSafeSingleComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    public static func normalized(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }
        var components: [String] = []
        let isAbsolute = trimmed.hasPrefix("/")
        for part in trimmed.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if !components.isEmpty {
                    components.removeLast()
                }
                continue
            }
            components.append(String(part))
        }
        if isAbsolute {
            return "/" + components.joined(separator: "/")
        }
        return components.isEmpty ? "." : components.joined(separator: "/")
    }

    public static func joining(_ directory: String, name: String) -> String {
        if name.hasPrefix("/") {
            return normalized(name)
        }
        let cleanDir = normalized(directory)
        let cleanName = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanName.isEmpty else { return cleanDir }
        if cleanDir == "/" {
            return "/" + cleanName
        }
        return cleanDir + "/" + cleanName
    }

    public static func parent(of path: String) -> String {
        let clean = normalized(path)
        if clean == "/" { return "/" }
        guard let slash = clean.lastIndex(of: "/") else { return "." }
        if slash == clean.startIndex { return "/" }
        return String(clean[..<slash])
    }

    public static func lastComponent(of path: String) -> String {
        let clean = normalized(path)
        if clean == "/" { return "/" }
        return clean.split(separator: "/").last.map(String.init) ?? clean
    }

    public static func breadcrumbs(for path: String) -> [(name: String, path: String)] {
        let clean = normalized(path)
        if clean == "/" {
            return [("/", "/")]
        }
        var items: [(name: String, path: String)] = [("/", "/")]
        var running = ""
        for part in clean.split(separator: "/", omittingEmptySubsequences: true) {
            running += "/\(part)"
            items.append((String(part), running))
        }
        return items
    }
}

public enum OSC7PathParser {
    public static func parse(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("/") {
            return SFTPPath.normalized(trimmed)
        }

        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "file" else {
            return nil
        }

        let decodedPath = url.path
        guard !decodedPath.isEmpty else { return nil }
        return SFTPPath.normalized(decodedPath)
    }
}
