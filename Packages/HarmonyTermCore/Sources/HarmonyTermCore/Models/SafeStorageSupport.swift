import Darwin
import Foundation

/// 配置文件存储安全错误。
public enum SafeStorageError: Error, LocalizedError, Equatable, Sendable {
    case writeLocked(fileName: String, backupPath: String?)

    public var errorDescription: String? {
        switch self {
        case let .writeLocked(fileName, backupPath):
            if let backupPath {
                return "配置文件 \(fileName) 上次加载解析失败，已备份至 \(backupPath) 并暂停写入以防覆盖原数据；请修复或移除损坏文件后重启。"
            }
            return "配置文件 \(fileName) 上次加载解析失败，已暂停写入以防覆盖原数据。"
        }
    }
}

/// 单个列表型配置文件的容错加载结果。
public struct SafeStoreLoadResult<Element: Sendable>: Sendable {
    public let items: [Element]
    public let droppedCount: Int
    public let backupURL: URL?
    public let writeLocked: Bool
    public let warningMessage: String?

    public init(
        items: [Element],
        droppedCount: Int = 0,
        backupURL: URL? = nil,
        writeLocked: Bool = false,
        warningMessage: String? = nil
    ) {
        self.items = items
        self.droppedCount = droppedCount
        self.backupURL = backupURL
        self.writeLocked = writeLocked
        self.warningMessage = warningMessage
    }
}

/// 容错解码数组元素：跳过单个结构损坏条目（兼容对象、数组、数字、字符串、布尔、null），避免整个列表丢失或解析死循环。
public struct LossyCodableArray<Element: Decodable>: Decodable {
    private struct AnyCodingKey: CodingKey {
        let stringValue: String
        let intValue: Int?
        init?(stringValue: String) {
            self.stringValue = stringValue
            self.intValue = Int(stringValue)
        }
        init?(intValue: Int) {
            self.stringValue = String(intValue)
            self.intValue = intValue
        }
    }

    private struct AnyJSONSkipper: Decodable {
        init(from decoder: Decoder) throws {
            if var unkeyed = try? decoder.unkeyedContainer() {
                while !unkeyed.isAtEnd {
                    _ = try unkeyed.decode(AnyJSONSkipper.self)
                }
                return
            }
            if let keyed = try? decoder.container(keyedBy: AnyCodingKey.self) {
                for key in keyed.allKeys {
                    _ = try keyed.decode(AnyJSONSkipper.self, forKey: key)
                }
                return
            }
            let single = try decoder.singleValueContainer()
            if single.decodeNil() { return }
            if (try? single.decode(Bool.self)) != nil { return }
            if (try? single.decode(Int64.self)) != nil { return }
            if (try? single.decode(Double.self)) != nil { return }
            if (try? single.decode(String.self)) != nil { return }
            throw DecodingError.dataCorruptedError(in: single, debugDescription: "Unsupported JSON value")
        }
    }

    public let elements: [Element]
    public let droppedCount: Int

    public init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [Element] = []
        var dropped = 0
        while !container.isAtEnd {
            let indexBefore = container.currentIndex
            do {
                let item = try container.decode(Element.self)
                decoded.append(item)
            } catch {
                dropped += 1
                _ = try? container.decode(AnyJSONSkipper.self)
                if container.currentIndex == indexBefore {
                    break
                }
            }
        }
        self.elements = decoded
        self.droppedCount = dropped
    }
}

/// 损坏配置文件自动归档备份、0600 原子写入、Time Machine 排除与列表去重工具。
public enum SafeJSONBackup {
    /// 对列表按 `id` 保留首次出现项，防止手工修改或同步冲突产生重复 UUID 触发崩溃。
    public static func deduplicateByID<T: Identifiable>(_ items: [T]) -> (items: [T], duplicateCount: Int) where T.ID: Hashable {
        var seen = Set<T.ID>()
        seen.reserveCapacity(items.count)
        var unique: [T] = []
        unique.reserveCapacity(items.count)
        var duplicates = 0
        for item in items {
            if seen.insert(item.id).inserted {
                unique.append(item)
            } else {
                duplicates += 1
            }
        }
        return (unique, duplicates)
    }

    /// 标记敏感文件或目录不纳入 Time Machine 外部备份（D13）。
    public static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    /// 以严格的 `0600` 权限创建同目录临时文件并原子重命名覆盖目标（避免 `0644 -> chmod 0600` 竞态窗口）。
    /// - Parameter restrictParentDirectory: 写入应用私有目录时传 `true`（默认）将父目录收紧为 `0700`；写入用户自选导出目录时传 `false`，避免修改桌面/主目录等用户目录权限。
    public static func writePrivateFileAtomically(
        data: Data,
        to targetURL: URL,
        excludeFromBackup shouldExclude: Bool = false,
        restrictParentDirectory: Bool = true
    ) throws {
        let dirURL = targetURL.deletingLastPathComponent()
        if restrictParentDirectory {
            try FileManager.default.createDirectory(
                at: dirURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dirURL.path)
        } else if !FileManager.default.fileExists(atPath: dirURL.path) {
            try FileManager.default.createDirectory(
                at: dirURL,
                withIntermediateDirectories: true
            )
        }

        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        let tempURL = dirURL.appendingPathComponent(".\(targetURL.lastPathComponent).tmp-\(suffix)", isDirectory: false)
        let fd = Darwin.open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var succeeded = false
        defer {
            Darwin.close(fd)
            if !succeeded {
                _ = Darwin.unlink(tempURL.path)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress, rawBuffer.count > 0 else { return }
            var written = 0
            while written < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                if n == 0 {
                    throw POSIXError(.EIO)
                }
                written += n
            }
        }
        _ = Darwin.fchmod(fd, 0o600)
        _ = Darwin.fsync(fd)

        if shouldExclude {
            excludeFromBackup(tempURL)
        }

        guard Darwin.rename(tempURL.path, targetURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        succeeded = true
        if shouldExclude {
            excludeFromBackup(targetURL)
        }
    }

    @discardableResult
    public static func backupCorruptedFile(at fileURL: URL) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path),
              let rawData = try? Data(contentsOf: fileURL) else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let dir = fileURL.deletingLastPathComponent()
        let baseName = fileURL.lastPathComponent
        var candidate = dir.appendingPathComponent("\(baseName).corrupt-\(stamp)", isDirectory: false)
        if fm.fileExists(atPath: candidate.path) {
            let suffix = String(UUID().uuidString.prefix(6)).lowercased()
            candidate = dir.appendingPathComponent("\(baseName).corrupt-\(stamp)-\(suffix)", isDirectory: false)
        }
        do {
            try writePrivateFileAtomically(data: rawData, to: candidate, excludeFromBackup: true)
            return candidate
        } catch {
            return nil
        }
    }
}
