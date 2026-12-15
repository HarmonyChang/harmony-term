import Foundation

public enum SyntaxLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case plainText
    case shell
    case yaml
    case json
    case ini
    case nginx
    case xml
    case properties

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .plainText: return "纯文本"
        case .shell: return "Shell"
        case .yaml: return "YAML"
        case .json: return "JSON"
        case .ini: return "INI / Conf"
        case .nginx: return "Nginx"
        case .xml: return "XML"
        case .properties: return "Properties"
        }
    }

    public static func detect(path: String, firstLine: String? = nil) -> SyntaxLanguage {
        let lowerPath = path.lowercased()
        let filename = (lowerPath as NSString).lastPathComponent
        let ext = (filename as NSString).pathExtension

        if filename == "nginx.conf" || lowerPath.contains("/nginx/") || lowerPath.contains("sites-enabled/") || lowerPath.contains("sites-available/") {
            return .nginx
        }

        if [".bashrc", ".bash_profile", ".zshrc", ".zprofile", ".profile", ".env"].contains(filename) || filename.hasSuffix(".sh") {
            return .shell
        }

        switch ext {
        case "sh", "bash", "zsh":
            return .shell
        case "yml", "yaml":
            return .yaml
        case "json", "jsonc":
            return .json
        case "ini", "cnf", "cfg", "toml", "service", "socket", "timer", "unit", "conf":
            return .ini
        case "xml", "plist", "html", "svg", "xhtml":
            return .xml
        case "properties", "env":
            return .properties
        default:
            break
        }

        if let shebang = firstLine?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           shebang.hasPrefix("#!") {
            if shebang.contains("sh") || shebang.contains("bash") || shebang.contains("zsh") {
                return .shell
            }
        }

        return .plainText
    }
}

public enum SyntaxTokenKind: Sendable, Equatable {
    case comment
    case keyword
    case string
    case number
    case key
    case variable
    case tag
    case punctuation
}

public struct SyntaxHighlightSpan: Sendable, Equatable {
    public let range: NSRange
    public let kind: SyntaxTokenKind

    public init(range: NSRange, kind: SyntaxTokenKind) {
        self.range = range
        self.kind = kind
    }
}

public enum SyntaxHighlighter {
    public static let maxHighlightUTF16Length = 500_000

    private struct CompiledRule: @unchecked Sendable {
        let regex: NSRegularExpression
        let kind: SyntaxTokenKind
        let captureGroup: Int
    }

    private static let compiledRulesByLanguage: [SyntaxLanguage: [CompiledRule]] = {
        var table: [SyntaxLanguage: [CompiledRule]] = [:]
        for lang in SyntaxLanguage.allCases {
            table[lang] = ruleDefinitions(for: lang).compactMap { def -> CompiledRule? in
                guard let regex = try? NSRegularExpression(pattern: def.pattern, options: def.options) else {
                    return nil
                }
                return CompiledRule(regex: regex, kind: def.kind, captureGroup: def.group)
            }
        }
        return table
    }()

    public static func highlight(text: String, language: SyntaxLanguage) -> [SyntaxHighlightSpan] {
        guard language != .plainText else { return [] }
        let nsText = text as NSString
        guard nsText.length > 0, nsText.length <= maxHighlightUTF16Length else {
            return []
        }

        let rules = compiledRulesByLanguage[language] ?? []
        guard !rules.isEmpty else { return [] }

        let fullRange = NSRange(location: 0, length: nsText.length)
        var spans: [SyntaxHighlightSpan] = []

        for rule in rules {
            rule.regex.enumerateMatches(in: text, options: [], range: fullRange) { match, _, _ in
                guard let match else { return }
                let groupIndex = rule.captureGroup < match.numberOfRanges ? rule.captureGroup : 0
                let targetRange = match.range(at: groupIndex)
                if targetRange.location != NSNotFound && targetRange.length > 0 {
                    spans.append(SyntaxHighlightSpan(range: targetRange, kind: rule.kind))
                }
            }
        }

        return spans
    }

    private static func ruleDefinitions(for language: SyntaxLanguage) -> [(pattern: String, options: NSRegularExpression.Options, kind: SyntaxTokenKind, group: Int)] {
        switch language {
        case .plainText:
            return []

        case .shell:
            return [
                (#"\b(if|then|else|elif|fi|for|while|until|do|done|case|esac|in|function|return|export|local|readonly|unset|source|exit|set|shift|true|false)\b"#, [], .keyword, 0),
                (#"\$\{?[A-Za-z_][A-Za-z0-9_]*\}?|\$[0-9@#?!*$]"#, [], .variable, 0),
                (#"\b-?[0-9]+(\.[0-9]+)?\b"#, [], .number, 0),
                (#""[^"\\\n]*(?:\\.[^"\\\n]*)*"|'[^'\n]*'"#, [], .string, 0),
                (#"(?m)#.*$"#, [], .comment, 0),
            ]

        case .yaml:
            return [
                (#"(?m)^[ \t]*(?:-[ \t]+)?([A-Za-z0-9_.\-/]+)[ \t]*:"#, [], .key, 1),
                (#"(?:\b(?:true|false|yes|no|on|off|null)\b|(?<=^|[ \t:])~(?=$|[ \t,#]))"#, [.caseInsensitive], .keyword, 0),
                (#"\b-?[0-9]+(\.[0-9]+)?\b"#, [], .number, 0),
                (#""[^"\\\n]*(?:\\.[^"\\\n]*)*"|'[^'\n]*'"#, [], .string, 0),
                (#"(?m)(^|\s)#.*$"#, [], .comment, 0),
            ]

        case .json:
            return [
                (#"([{}\[\],:])"#, [], .punctuation, 1),
                (#"\b(true|false|null)\b"#, [], .keyword, 0),
                (#"\b-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?\b"#, [], .number, 0),
                (#""[^"\\\n]*(?:\\.[^"\\\n]*)*""#, [], .string, 0),
                (#""[^"\\\n]*(?:\\.[^"\\\n]*)*"[ \t]*:"#, [], .key, 0),
            ]

        case .ini:
            return [
                (#"(?m)^[ \t]*\[[^\]]+\]"#, [], .tag, 0),
                (#"(?m)^[ \t]*([A-Za-z0-9_.\-]+)[ \t]*[=:]"#, [], .key, 1),
                (#"\b(true|false|yes|no|on|off)\b"#, [.caseInsensitive], .keyword, 0),
                (#"\b-?[0-9]+(\.[0-9]+)?\b"#, [], .number, 0),
                (#""[^"\\\n]*(?:\\.[^"\\\n]*)*"|'[^'\n]*'"#, [], .string, 0),
                (#"(?m)^[ \t]*[#;].*$|[ \t][#;].*$"#, [], .comment, 0),
            ]

        case .nginx:
            return [
                (#"\b(http|server|location|events|upstream|stream|mail|if|return|rewrite|proxy_pass|proxy_set_header|listen|server_name|root|index|ssl_certificate|ssl_certificate_key|include|try_files|error_page|access_log|error_log|gzip|keepalive_timeout|worker_processes|worker_connections)\b"#, [], .keyword, 0),
                (#"\$[A-Za-z_][A-Za-z0-9_]*"#, [], .variable, 0),
                (#"\b[0-9]+[kmgKMG]?\b"#, [], .number, 0),
                (#""[^"\\\n]*(?:\\.[^"\\\n]*)*"|'[^'\n]*'"#, [], .string, 0),
                (#"(?m)#.*$"#, [], .comment, 0),
            ]

        case .xml:
            return [
                (#"</?[A-Za-z_][A-Za-z0-9_.:-]*|\s*/?>"#, [], .tag, 0),
                (#"\s([A-Za-z_][A-Za-z0-9_.:-]*)\s*="#, [], .key, 1),
                (#""[^"]*"|'[^']*'"#, [], .string, 0),
                (#"<!--[\s\S]*?-->"#, [], .comment, 0),
            ]

        case .properties:
            return [
                (#"(?m)^\s*([A-Za-z0-9_.\-]+)\s*[=:]"#, [], .key, 1),
                (#"\b(true|false)\b"#, [.caseInsensitive], .keyword, 0),
                (#"\$\{[^}]+\}"#, [], .variable, 0),
                (#"\b-?[0-9]+(\.[0-9]+)?\b"#, [], .number, 0),
                (#"(?m)^\s*[#!].*$"#, [], .comment, 0),
            ]
        }
    }
}
