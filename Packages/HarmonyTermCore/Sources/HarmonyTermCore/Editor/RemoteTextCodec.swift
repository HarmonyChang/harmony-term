import CoreFoundation
import Foundation

public enum TextFileEncoding: String, CaseIterable, Codable, Sendable, Identifiable {
    case utf8
    case gb18030
    case utf16LE
    case utf16BE
    case isoLatin1

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .utf8: return "UTF-8"
        case .gb18030: return "GBK / GB18030"
        case .utf16LE: return "UTF-16 LE"
        case .utf16BE: return "UTF-16 BE"
        case .isoLatin1: return "ISO Latin-1"
        }
    }

    public var stringEncoding: String.Encoding {
        switch self {
        case .utf8:
            return .utf8
        case .gb18030:
            let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
        case .utf16LE:
            return .utf16LittleEndian
        case .utf16BE:
            return .utf16BigEndian
        case .isoLatin1:
            return .isoLatin1
        }
    }

    public var bomBytes: Data? {
        switch self {
        case .utf8: return Data([0xEF, 0xBB, 0xBF])
        case .utf16LE: return Data([0xFF, 0xFE])
        case .utf16BE: return Data([0xFE, 0xFF])
        case .gb18030, .isoLatin1: return nil
        }
    }
}

public enum TextLineEnding: String, CaseIterable, Codable, Sendable, Identifiable {
    case lf
    case crlf
    case cr

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lf: return "LF (\\n)"
        case .crlf: return "CRLF (\\r\\n)"
        case .cr: return "CR (\\r)"
        }
    }

    public var sequence: String {
        switch self {
        case .lf: return "\n"
        case .crlf: return "\r\n"
        case .cr: return "\r"
        }
    }
}

public struct DecodedTextDocument: Sendable, Equatable {
    public let text: String
    public let encoding: TextFileEncoding
    public let hasBOM: Bool
    public let lineEnding: TextLineEnding

    public init(text: String, encoding: TextFileEncoding, hasBOM: Bool, lineEnding: TextLineEnding) {
        self.text = text
        self.encoding = encoding
        self.hasBOM = hasBOM
        self.lineEnding = lineEnding
    }
}

public enum TextCodecError: Error, LocalizedError, Sendable, Equatable {
    case fileTooLarge(actualBytes: Int, maxBytes: Int)
    case binaryFileDetected
    case encodingFailed(TextFileEncoding)

    public var errorDescription: String? {
        switch self {
        case let .fileTooLarge(actualBytes, maxBytes):
            let actualMB = String(format: "%.1f", Double(actualBytes) / (1024 * 1024))
            let limitMB = maxBytes / (1024 * 1024)
            return "文件大小 \(actualMB) MB 超过内置编辑器上限（\(limitMB) MB），请改用文件面板下载到本地查看"
        case .binaryFileDetected:
            return "检测到二进制文件内容，内置文本编辑器仅支持文本与配置文件"
        case let .encodingFailed(encoding):
            return "当前文本包含无法以 \(encoding.displayName) 无损编码的字符，请先切换为 UTF-8 后保存"
        }
    }
}

public enum RemoteTextCodec {
    public static let maxEditableBytes = 10 * 1024 * 1024

    public static func isBinaryData(_ data: Data) -> Bool {
        // 先拦截 UTF-32 BOM（FF FE 00 00 必须在 UTF-16 LE 的 FF FE 之前判断，避免误判截断）。
        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) || data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            return true
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return false
        }
        guard !data.isEmpty else { return false }

        // 全文扫描 NUL 字节，避免前 8KB 为脚本文本但尾部附带二进制负载的自解压文件被 isoLatin1 静默损坏。
        if data.contains(0x00) {
            return true
        }

        let sampleCount = min(data.count, 8192)
        var suspiciousControlCount = 0
        let sample = data.prefix(sampleCount)
        for byte in sample {
            if byte < 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0D && byte != 0x0C && byte != 0x1B {
                suspiciousControlCount += 1
            }
        }
        return suspiciousControlCount * 10 > sampleCount
    }

    public static func decode(_ data: Data, maxBytes: Int = maxEditableBytes) throws -> DecodedTextDocument {
        if data.count > maxBytes {
            throw TextCodecError.fileTooLarge(actualBytes: data.count, maxBytes: maxBytes)
        }

        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) || data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            throw TextCodecError.binaryFileDetected
        }

        let (bomEncoding, hasBOM, payload) = extractBOM(from: data)

        if bomEncoding == nil || bomEncoding == .utf8 {
            if isBinaryData(payload) {
                throw TextCodecError.binaryFileDetected
            }
        }

        let resolvedEncoding: TextFileEncoding
        let decodedString: String

        if let bomEncoding {
            guard let text = String(data: payload, encoding: bomEncoding.stringEncoding) else {
                throw TextCodecError.binaryFileDetected
            }
            resolvedEncoding = bomEncoding
            decodedString = text
        } else if let utf8Text = String(data: payload, encoding: .utf8) {
            resolvedEncoding = .utf8
            decodedString = utf8Text
        } else if let gbText = String(data: payload, encoding: TextFileEncoding.gb18030.stringEncoding) {
            resolvedEncoding = .gb18030
            decodedString = gbText
        } else if let latinText = String(data: payload, encoding: .isoLatin1) {
            resolvedEncoding = .isoLatin1
            decodedString = latinText
        } else {
            throw TextCodecError.binaryFileDetected
        }

        let detectedLineEnding = detectLineEnding(in: decodedString)
        let normalized = normalizeToLF(decodedString)
        return DecodedTextDocument(
            text: normalized,
            encoding: resolvedEncoding,
            hasBOM: hasBOM,
            lineEnding: detectedLineEnding
        )
    }

    public static func encode(
        _ text: String,
        encoding: TextFileEncoding,
        hasBOM: Bool,
        lineEnding: TextLineEnding
    ) throws -> Data {
        let lfText = normalizeToLF(text)
        let targetText: String
        switch lineEnding {
        case .lf:
            targetText = lfText
        case .crlf:
            targetText = lfText.replacingOccurrences(of: "\n", with: "\r\n")
        case .cr:
            targetText = lfText.replacingOccurrences(of: "\n", with: "\r")
        }

        guard let encodedBody = (targetText as NSString).data(
            using: encoding.stringEncoding.rawValue,
            allowLossyConversion: false
        ) else {
            throw TextCodecError.encodingFailed(encoding)
        }

        guard hasBOM, let bom = encoding.bomBytes else {
            return encodedBody
        }
        var output = Data(capacity: bom.count + encodedBody.count)
        output.append(bom)
        output.append(encodedBody)
        return output
    }

    public static func normalizeToLF(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func extractBOM(from data: Data) -> (encoding: TextFileEncoding?, hasBOM: Bool, payload: Data) {
        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) || data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            return (nil, false, data)
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return (.utf8, true, data.dropFirst(3))
        }
        if data.starts(with: [0xFF, 0xFE]) {
            return (.utf16LE, true, data.dropFirst(2))
        }
        if data.starts(with: [0xFE, 0xFF]) {
            return (.utf16BE, true, data.dropFirst(2))
        }
        return (nil, false, data)
    }

    private static func detectLineEnding(in text: String) -> TextLineEnding {
        var crlfCount = 0
        var lfCount = 0
        var crCount = 0

        let scalars = text.unicodeScalars
        var idx = scalars.startIndex
        while idx < scalars.endIndex {
            let scalar = scalars[idx]
            let nextIdx = scalars.index(after: idx)
            if scalar == "\r" {
                if nextIdx < scalars.endIndex && scalars[nextIdx] == "\n" {
                    crlfCount += 1
                    idx = scalars.index(after: nextIdx)
                    continue
                }
                crCount += 1
            } else if scalar == "\n" {
                lfCount += 1
            }
            idx = nextIdx
        }

        if crlfCount > 0 && crlfCount >= lfCount && crlfCount >= crCount {
            return .crlf
        }
        if crCount > lfCount && crCount > 0 {
            return .cr
        }
        return .lf
    }
}
