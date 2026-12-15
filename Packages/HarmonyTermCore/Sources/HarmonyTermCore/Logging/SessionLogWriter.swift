import Darwin
import Foundation

public enum ANSIEscapeStripper {
    // 扩展 CSI 参数字节范围至 RFC/ECMA-48 完整 0x30-0x3F ([0-9:;<=>?])，正确剥离 24-bit Truecolor 分号/冒号序列（D27）。
    private static let ansiPattern = try! NSRegularExpression(
        pattern: #"\x1B(?:\[[0-9:;<=>?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|P[^\x1B]*\x1B\\|[@-Z\\-_]|[@-~])"#,
        options: []
    )

    public static func strip(_ input: String) -> String {
        let nsInput = input as NSString
        let range = NSRange(location: 0, length: nsInput.length)
        let withoutEscapes = ansiPattern.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
        return withoutEscapes
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }
}

public final class SessionLogWriter: @unchecked Sendable {
    public let fileURL: URL
    public let stripANSI: Bool
    public var onWriteError: (@Sendable (Error) -> Void)? {
        get { lock.withLock { _onWriteError } }
        set { lock.withLock { _onWriteError = newValue } }
    }

    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var closed = false
    private var hasReportedWriteError = false
    private var _onWriteError: (@Sendable (Error) -> Void)?

    public static func defaultLogsDirectory() -> URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!
        return appSupport
            .appendingPathComponent(HarmonyTermCore.appSupportDirectoryName, isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
    }

    public init(
        sessionName: String,
        sessionAddress: String,
        directory: URL? = nil,
        stripANSI: Bool = true
    ) throws {
        let logsDir = directory ?? Self.defaultLogsDirectory()
        try FileManager.default.createDirectory(
            at: logsDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: logsDir.path)
        SafeJSONBackup.excludeFromBackup(logsDir)

        let now = Date()
        let timestamp = Self.formatFilenameTimestamp(now)
        let suffix = String(format: "%04x", UInt16.random(in: 0...UInt16.max))
        let safeName = Self.sanitizeFilename(sessionName.isEmpty ? "session" : sessionName)
        let targetURL = logsDir.appendingPathComponent("\(safeName)_\(timestamp)-\(suffix).log", isDirectory: false)

        // D27: 使用 O_CREAT|O_EXCL|O_WRONLY|O_NOFOLLOW 与 0o600 原子建文件，消除 0644 权限窗口与符号链接风险。
        let fd = Darwin.open(targetURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        _ = Darwin.fchmod(fd, 0o600)
        SafeJSONBackup.excludeFromBackup(targetURL)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)

        self.fileURL = targetURL
        self.stripANSI = stripANSI
        self.fileHandle = handle

        let header = """
        ============================================================
        HarmonyTerm 会话日志
        会话名称：\(sessionName)
        目标地址：\(sessionAddress)
        开始时间：\(Self.formatHeaderDate(now))
        ============================================================

        """
        if let headerData = header.data(using: .utf8) {
            try handle.write(contentsOf: headerData)
        }
    }

    deinit {
        stop()
    }

    public var isActive: Bool {
        lock.withLock { !closed && fileHandle != nil }
    }

    public func append(slice: ArraySlice<UInt8>) {
        guard !slice.isEmpty else { return }
        let rawText = String(decoding: slice, as: UTF8.self)
        append(text: rawText)
    }

    public func append(text: String) {
        let processed = stripANSI ? ANSIEscapeStripper.strip(text) : text
        guard !processed.isEmpty, let data = processed.data(using: .utf8) else { return }
        let writeFailure: (Error, (@Sendable (Error) -> Void)?)? = lock.withLock {
            guard !closed, let handle = fileHandle else { return nil }
            do {
                try handle.write(contentsOf: data)
                return nil
            } catch {
                if !hasReportedWriteError {
                    hasReportedWriteError = true
                    return (error, _onWriteError)
                }
                return nil
            }
        }
        if let (error, callback) = writeFailure {
            callback?(error)
        }
    }

    public func stop() {
        lock.withLock {
            guard !closed else { return }
            closed = true
            if let handle = fileHandle {
                let footer = "\n\n================ 会话日志结束：\(Self.formatHeaderDate(Date())) ================\n"
                if let footerData = footer.data(using: .utf8) {
                    try? handle.write(contentsOf: footerData)
                }
                try? handle.close()
                fileHandle = nil
            }
        }
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let scalars = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(scalars)
        return String(result.prefix(48))
    }

    private static let formatterLock = NSLock()

    private static let filenameFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return fmt
    }()

    private static let headerDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return fmt
    }()

    private static func formatFilenameTimestamp(_ date: Date) -> String {
        formatterLock.withLock { filenameFormatter.string(from: date) }
    }

    private static func formatHeaderDate(_ date: Date) -> String {
        formatterLock.withLock { headerDateFormatter.string(from: date) }
    }
}
