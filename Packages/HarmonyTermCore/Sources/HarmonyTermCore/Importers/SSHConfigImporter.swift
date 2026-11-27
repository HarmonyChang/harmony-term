import Darwin
import Foundation

/// 只读解析 OpenSSH ~/.ssh/config（支持 Include 递归防循环与 Host * 默认值合并）。
public enum SSHConfigImporter {
    private struct HostBlock {
        var patterns: [String]
        var options: [String: [String]] = [:]
    }

    public static func defaultConfigURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent(".ssh", isDirectory: true)
            .appendingPathComponent("config", isDirectory: false)
    }

    public static func parseDefaultConfig(
        existingSessions: [Session] = [],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> ImportScanResult {
        let url = defaultConfigURL(homeDirectory: homeDirectory)
        return try parse(fileURL: url, existingSessions: existingSessions, homeDirectory: homeDirectory)
    }

    public static func parse(
        fileURL: URL,
        existingSessions: [Session] = [],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> ImportScanResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return ImportScanResult(sourceURL: fileURL, candidates: [])
        }
        var visited = Set<String>()
        let blocks = try collectBlocks(
            fileURL: fileURL,
            homeDirectory: homeDirectory,
            visitedCanonicalPaths: &visited
        )

        // 第一遍收集全局默认项（包括写在文件末尾的 Host *，遵循 OpenSSH 首匹配优先）
        var globalDefaults: [String: [String]] = [:]
        for block in blocks where block.patterns.contains("*") {
            for (k, v) in block.options where globalDefaults[k] == nil {
                globalDefaults[k] = v
            }
        }

        // 第二遍提取具体 Host 别名并将全局默认项合并进去（具体配置覆盖默认配置）
        var concreteHosts: [(alias: String, options: [String: [String]])] = []
        var seenAliases = Set<String>()
        for block in blocks {
            for pattern in block.patterns {
                if pattern.contains("*") || pattern.contains("?") || pattern.hasPrefix("!") || pattern.hasPrefix("-") {
                    continue
                }
                if seenAliases.insert(pattern).inserted {
                    var merged = globalDefaults
                    for (k, v) in block.options {
                        merged[k] = v
                    }
                    concreteHosts.append((alias: pattern, options: merged))
                }
            }
        }

        let candidates: [ImportCandidate] = concreteHosts.map { entry in
            let opts = entry.options
            let hostName = opts["hostname"]?.first ?? entry.alias
            let user = opts["user"]?.first ?? ""
            let port = opts["port"]?.first.flatMap(Int.init).flatMap { (1 ... 65535).contains($0) ? $0 : nil } ?? 22
            let identity = opts["identityfile"]?.first
            let rawProxyJump = opts["proxyjump"]?.first?.trimmingCharacters(in: .whitespacesAndNewlines)
            let proxyJump = (rawProxyJump?.isEmpty == false && rawProxyJump?.lowercased() != "none") ? rawProxyJump : nil
            let authMethod: AuthMethod = identity != nil ? .privateKey : .agent

            let hostKeyPolicy: HostKeyPolicy
            switch opts["stricthostkeychecking"]?.first?.lowercased() {
            case "yes":
                hostKeyPolicy = .strict
            case "no", "off":
                hostKeyPolicy = .ignore
            default:
                hostKeyPolicy = .acceptNew
            }

            var keepAlive: KeepAliveConfig?
            let interval = opts["serveraliveinterval"]?.first.flatMap(Int.init)
            let countMax = opts["serveralivecountmax"]?.first.flatMap(Int.init)
            if interval != nil || countMax != nil {
                keepAlive = KeepAliveConfig(
                    serverAliveInterval: interval ?? 30,
                    serverAliveCountMax: countMax ?? 4
                )
            }

            var warnings: [String] = []
            if user.isEmpty {
                warnings.append("未指定用户名")
            }

            let session = Session(
                name: entry.alias,
                group: "SSH Config",
                protocolType: .ssh,
                host: hostName,
                port: port,
                username: user,
                authMethod: authMethod,
                identityFilePath: identity,
                hostKeyPolicy: hostKeyPolicy,
                proxyJump: proxyJump,
                keepAlive: keepAlive,
                importSource: "ssh_config",
                externalId: "ssh-config:\(entry.alias)"
            )
            let duplicate = WindTermImporter.isDuplicateSession(session, existingSessions: existingSessions)
            return ImportCandidate(
                session: session,
                selectedByDefault: !duplicate,
                warnings: warnings,
                isDuplicate: duplicate
            )
        }

        return ImportScanResult(sourceURL: fileURL, candidates: candidates)
    }

    private static func collectBlocks(
        fileURL: URL,
        homeDirectory: URL,
        visitedCanonicalPaths: inout Set<String>
    ) throws -> [HostBlock] {
        let canonical = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
        guard visitedCanonicalPaths.insert(canonical).inserted else {
            return []
        }
        guard FileManager.default.fileExists(atPath: canonical),
              let content = try? String(contentsOfFile: canonical, encoding: .utf8) else {
            return []
        }

        var blocks: [HostBlock] = []
        var currentBlock: HostBlock?
        var insideMatchBlock = false

        for rawLine in content.components(separatedBy: .newlines) {
            let line = stripComment(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            guard let (keyRaw, values) = parseDirective(line) else { continue }
            let key = keyRaw.lowercased()

            if key == "include" && currentBlock == nil {
                for pattern in values {
                    let includedURLs = expandIncludePattern(
                        pattern,
                        relativeTo: homeDirectory.appendingPathComponent(".ssh", isDirectory: true),
                        homeDirectory: homeDirectory
                    )
                    for incURL in includedURLs {
                        blocks += try collectBlocks(
                            fileURL: incURL,
                            homeDirectory: homeDirectory,
                            visitedCanonicalPaths: &visitedCanonicalPaths
                        )
                    }
                }
                continue
            }

            if key == "host" {
                if let finished = currentBlock {
                    blocks.append(finished)
                }
                insideMatchBlock = false
                currentBlock = HostBlock(patterns: values)
                continue
            }

            if key == "match" {
                if let finished = currentBlock {
                    blocks.append(finished)
                    currentBlock = nil
                }
                insideMatchBlock = true
                continue
            }

            guard !insideMatchBlock else { continue }
            if currentBlock == nil {
                currentBlock = HostBlock(patterns: ["*"])
            }
            if key == "include" {
                for pattern in values {
                    let includedURLs = expandIncludePattern(
                        pattern,
                        relativeTo: homeDirectory.appendingPathComponent(".ssh", isDirectory: true),
                        homeDirectory: homeDirectory
                    )
                    for incURL in includedURLs {
                        blocks += try collectBlocks(
                            fileURL: incURL,
                            homeDirectory: homeDirectory,
                            visitedCanonicalPaths: &visitedCanonicalPaths
                        )
                    }
                }
                continue
            }
            currentBlock?.options[key, default: []].append(contentsOf: values)
        }

        if let last = currentBlock {
            blocks.append(last)
        }
        return blocks
    }

    private static func stripComment(_ line: String) -> String {
        var inQuotes = false
        var result = ""
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "#" && !inQuotes {
                break
            }
            result.append(ch)
        }
        return result
    }

    private static func parseDirective(_ line: String) -> (String, [String])? {
        let tokens = tokenize(line)
        guard let first = tokens.first else { return nil }
        if let eqIndex = first.firstIndex(of: "=") {
            let key = String(first[..<eqIndex])
            let firstVal = String(first[first.index(after: eqIndex)...])
            var vals: [String] = []
            if !firstVal.isEmpty { vals.append(firstVal) }
            vals.append(contentsOf: tokens.dropFirst())
            return vals.isEmpty ? nil : (key, vals)
        }
        var rest = Array(tokens.dropFirst())
        if rest.first == "=" {
            rest.removeFirst()
        } else if let firstRest = rest.first, firstRest.hasPrefix("=") {
            rest[0] = String(firstRest.dropFirst())
        }
        let cleaned = rest.filter { !$0.isEmpty }
        return cleaned.isEmpty ? nil : (first, cleaned)
    }

    private static func tokenize(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuotes = false
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch.isWhitespace && !inQuotes {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func expandIncludePattern(
        _ pattern: String,
        relativeTo sshDir: URL,
        homeDirectory: URL
    ) -> [URL] {
        let expanded = SSHCommandBuilder.expandTilde(pattern, homePath: homeDirectory.path) ?? pattern
        let fullPattern: String
        if expanded.hasPrefix("/") {
            fullPattern = expanded
        } else {
            fullPattern = sshDir.appendingPathComponent(expanded).path
        }

        var globResult = glob_t()
        defer { globfree(&globResult) }
        let flags = GLOB_TILDE | GLOB_BRACE
        guard glob(fullPattern, flags, nil, &globResult) == 0 else {
            return []
        }
        var urls: [URL] = []
        for i in 0 ..< Int(globResult.gl_matchc) {
            if let cStr = globResult.gl_pathv[i] {
                urls.append(URL(fileURLWithPath: String(cString: cStr)))
            }
        }
        return urls.sorted { $0.path < $1.path }
    }
}
