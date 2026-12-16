import Foundation

public struct SemanticVersion: Comparable, Equatable, CustomStringConvertible, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(_ rawString: String) {
        var cleaned = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        if let dashIndex = cleaned.firstIndex(of: "-") {
            cleaned = String(cleaned[..<dashIndex])
        }
        if let plusIndex = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIndex])
        }
        let parts = cleaned.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        guard let maj = Int(parts[0]), let min = Int(parts[1]), maj >= 0, min >= 0 else {
            return nil
        }
        let pat: Int
        if parts.count == 3 {
            guard let parsed = Int(parts[2]), parsed >= 0 else { return nil }
            pat = parsed
        } else {
            pat = 0
        }
        self.major = maj
        self.minor = min
        self.patch = pat
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct GitHubReleasePayload: Codable, Equatable, Sendable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: String
    public let draft: Bool?
    public let prerelease: Bool?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
    }
}

public enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: SemanticVersion)
    case updateAvailable(current: SemanticVersion, latest: SemanticVersion, releaseURL: URL, releaseNotes: String?)
    case unconfigured(current: String)
    case failed(String)
}

public enum UpdateChecker {
    /// 校验发布链接仅允许 HTTPS 且指向 github.com（若指定 repository，标准化路径后须严格归属同一仓库路径且不含 `..`）。
    public static func isTrustedReleaseURL(_ url: URL, repository: String? = nil) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com",
              url.user == nil,
              url.password == nil else {
            return false
        }
        if let port = url.port, port != 443 {
            return false
        }
        if let repository {
            let trimmed = repository.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let rawSegments = url.path.split(separator: "/")
                guard !rawSegments.contains("..") else {
                    return false
                }
                let expectedPrefix = "/\(trimmed.lowercased())/"
                guard url.standardized.path.lowercased().hasPrefix(expectedPrefix) else {
                    return false
                }
            }
        }
        return true
    }

    public static func evaluate(
        currentVersionString: String,
        releaseJSONData: Data,
        repository: String? = nil
    ) throws -> UpdateCheckResult {
        guard let current = SemanticVersion(currentVersionString) else {
            return .failed("无法解析当前版本号：\(currentVersionString)")
        }
        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: releaseJSONData)
        if payload.draft == true || payload.prerelease == true {
            return .upToDate(current: current)
        }
        guard let latest = SemanticVersion(payload.tagName) else {
            return .failed("无法解析远程发布版本号：\(payload.tagName)")
        }
        if latest > current {
            guard let url = URL(string: payload.htmlURL),
                  isTrustedReleaseURL(url, repository: repository) else {
                return .failed("远程发布链接未通过安全域名校验")
            }
            return .updateAvailable(
                current: current,
                latest: latest,
                releaseURL: url,
                releaseNotes: payload.body
            )
        }
        return .upToDate(current: current)
    }

    public static func checkLatestRelease(
        currentVersionString: String,
        repository: String = HarmonyTermCore.githubRepository
    ) async -> UpdateCheckResult {
        let trimmedRepo = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRepo.isEmpty else {
            return .unconfigured(current: currentVersionString)
        }
        let segments = trimmedRepo.split(separator: "/", omittingEmptySubsequences: true)
        guard segments.count == 2,
              let url = URL(string: "https://api.github.com/repos/\(segments[0])/\(segments[1])/releases/latest") else {
            return .failed("仓库格式无效，请使用 owner/repo 格式（例如 \(HarmonyTermCore.githubRepository)）")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("\(HarmonyTermCore.appName)/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .failed("未收到有效的服务器响应")
            }
            guard http.statusCode == 200 else {
                if http.statusCode == 404 {
                    return .failed("未找到 Release 发布记录（HTTP 404）")
                }
                if http.statusCode == 403 || http.statusCode == 429 {
                    return .failed("GitHub API 请求过于频繁（HTTP \(http.statusCode)），请稍后再试或直接访问仓库页面")
                }
                return .failed("检查更新请求返回 HTTP \(http.statusCode)")
            }
            return try evaluate(
                currentVersionString: currentVersionString,
                releaseJSONData: data,
                repository: trimmedRepo
            )
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
