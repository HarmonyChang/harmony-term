import Darwin
import Foundation
import Security

/// OpenSSH askpass 提示分类。
public enum AskpassPromptKind: String, Codable, Equatable, Sendable {
    case confirm
    case notice
    case keyPassphrase
    case password
    case twoFactor
    /// 未知或非标准登录凭据提示（如 FIDO PIN、PKCS#11 PIN、改密旧密码等），强制人工交互且不自动填充、不保存。
    case interactive
}

/// askpass helper 发送给主应用的请求。
public struct AskpassRequest: Codable, Equatable, Sendable {
    public let token: String
    public let prompt: String
    public let promptMode: String?

    public init(token: String, prompt: String, promptMode: String?) {
        self.token = token
        self.prompt = prompt
        self.promptMode = promptMode
    }
}

/// 主应用返回给 askpass helper 的响应。
public struct AskpassResponse: Codable, Equatable, Sendable {
    public let approved: Bool
    public let secret: String?

    public init(approved: Bool, secret: String?) {
        self.approved = approved
        self.secret = secret
    }
}

/// 需交由界面弹窗向用户确认或输入的交互请求。
public struct AskpassInteractivePrompt: Identifiable, Sendable {
    public let id: UUID
    public let token: String
    public let sessionID: UUID
    public let sessionName: String
    public let sessionAddress: String
    public let kind: AskpassPromptKind
    public let promptText: String
    public let isRetry: Bool
    public let canOfferSave: Bool

    public init(
        id: UUID = UUID(),
        token: String,
        sessionID: UUID,
        sessionName: String,
        sessionAddress: String,
        kind: AskpassPromptKind,
        promptText: String,
        isRetry: Bool,
        canOfferSave: Bool
    ) {
        self.id = id
        self.token = token
        self.sessionID = sessionID
        self.sessionName = sessionName
        self.sessionAddress = sessionAddress
        self.kind = kind
        self.promptText = promptText
        self.isRetry = isRetry
        self.canOfferSave = canOfferSave
    }
}

/// 用户对交互弹窗的响应。
public struct AskpassInteractiveAnswer: Sendable {
    public let approved: Bool
    public let secret: String?
    public let shouldSave: Bool

    public init(approved: Bool, secret: String? = nil, shouldSave: Bool = false) {
        self.approved = approved
        self.secret = secret
        self.shouldSave = shouldSave
    }
}

/// 提示语分类与目标主机解析器（白名单匹配密码提示，防止跳板机串密与非登录提示误填）。
public enum AskpassPromptClassifier {
    private static func containsWholeWord(_ text: String, word: String) -> Bool {
        var searchRange = text.startIndex ..< text.endIndex
        while let range = text.range(of: word, range: searchRange) {
            let leftOK: Bool = {
                guard range.lowerBound > text.startIndex else { return true }
                let prev = text[text.index(before: range.lowerBound)]
                return !prev.isLetter && !prev.isNumber && prev != "-" && prev != "_"
            }()
            let rightOK: Bool = {
                guard range.upperBound < text.endIndex else { return true }
                let next = text[range.upperBound]
                return !next.isLetter && !next.isNumber && next != "-" && next != "_"
            }()
            if leftOK && rightOK {
                return true
            }
            searchRange = range.upperBound ..< text.endIndex
        }
        return false
    }

    public static func classify(prompt: String, promptMode: String?) -> AskpassPromptKind {
        let mode = promptMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if mode == "confirm" {
            return .confirm
        }
        if mode == "none" {
            return .notice
        }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("(yes/no") || lower.contains("are you sure you want to continue connecting") {
            return .confirm
        }
        if lower.contains("passphrase") {
            return .keyPassphrase
        }
        if lower.contains("verification code")
            || lower.contains("one-time")
            || containsWholeWord(lower, word: "otp")
            || lower.contains("authenticator")
            || containsWholeWord(lower, word: "2fa")
            || containsWholeWord(lower, word: "totp") {
            return .twoFactor
        }
        // 明确排除非 SSH 登录密码的敏感提示（FIDO/PKCS#11 PIN、改密流程等）
        let nonLoginKeywords = [
            "enter pin", "pin for", "pkcs#11", "pkcs11", "fido", "security key", "token pin",
            "old password", "current password", "new password", "retype", "confirm password",
            "unix password",
        ]
        if nonLoginKeywords.contains(where: { lower.contains($0) }) {
            return .interactive
        }
        // 白名单匹配标准 OpenSSH 登录密码提示
        let isStandardPasswordPrompt = lower == "password:"
            || lower == "password"
            || lower.hasSuffix("'s password:")
            || lower.hasSuffix(" password:")
            || lower.contains("password for ")
            || (lower.hasPrefix("(") && lower.contains("@") && lower.hasSuffix("password:"))
        if isStandardPasswordPrompt {
            return .password
        }
        return .interactive
    }

    /// 规范化从提示语中截取的裸主机字符串（兼容 IPv4、域名、带端口号 `host:22` 以及不带括号的 IPv6 地址如 `2001:db8::1`）。
    private static func normalizeExtractedHost(_ raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]'\"() \t\r\n"))
        while cleaned.hasSuffix(":") {
            cleaned.removeLast()
        }
        guard !cleaned.isEmpty else { return nil }

        // 仅当存在单个冒号且冒号后为纯数字端口（如 host:2222）时剥离端口；多个冒号说明是裸 IPv6 地址，完整保留。
        let colonIndices = cleaned.indices.filter { cleaned[$0] == ":" }
        if colonIndices.count == 1, let idx = colonIndices.first {
            let portPart = cleaned[cleaned.index(after: idx)...]
            if !portPart.isEmpty && portPart.allSatisfy(\.isNumber) {
                cleaned = String(cleaned[..<idx])
            }
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "[]'\"() "))
        return cleaned.isEmpty ? nil : cleaned.lowercased()
    }

    /// 从 OpenSSH 密码提示语中同时提取目标用户名（若存在）与主机名/IP（取最后一个 `@`，兼容含 `@` 的用户名与裸 IPv6）。
    public static func extractTargetUserAndHost(from prompt: String) -> (user: String?, host: String)? {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 优先匹配 `user@host` 形式（取最后一个 `@`，支持带括号及裸 IPv6）
        if let atRange = trimmed.range(of: "@", options: .backwards) {
            let beforeAt = trimmed[..<atRange.lowerBound]
            let userToken: String = {
                var raw = String(beforeAt)
                let lowerRaw = raw.lowercased()
                if let pf = lowerRaw.range(of: "password for ", options: .backwards) {
                    let start = raw.index(raw.startIndex, offsetBy: lowerRaw.distance(from: lowerRaw.startIndex, to: pf.upperBound))
                    raw = String(raw[start...])
                } else if let spaceIdx = raw.lastIndex(where: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }) {
                    raw = String(raw[raw.index(after: spaceIdx)...])
                }
                return raw.trimmingCharacters(in: CharacterSet(charactersIn: "('\" \t\r\n"))
            }()

            let afterAt = trimmed[atRange.upperBound...]
            var rawHost = ""
            if afterAt.first == "[" {
                if let closeIdx = afterAt.firstIndex(of: "]") {
                    rawHost = String(afterAt[afterAt.index(after: afterAt.startIndex) ..< closeIdx])
                }
            } else {
                for ch in afterAt {
                    if ch == "'" || ch == ")" || ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "\"" {
                        break
                    }
                    rawHost.append(ch)
                }
            }
            if let normalized = normalizeExtractedHost(rawHost) {
                return (userToken.isEmpty ? nil : userToken, normalized)
            }
        }

        // 兼容 `Password for host:`（无 `user@` 前缀）
        let lower = trimmed.lowercased()
        if let range = lower.range(of: "password for ") {
            let suffixStart = trimmed.index(trimmed.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: range.upperBound))
            let tail = trimmed[suffixStart...].trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
            var rawHost = ""
            if tail.first == "[" {
                if let closeIdx = tail.firstIndex(of: "]") {
                    rawHost = String(tail[tail.index(after: tail.startIndex) ..< closeIdx])
                }
            } else {
                for ch in tail {
                    if ch == "'" || ch == "\"" || ch == " " || ch == "\t" || ch == ")" || ch == "\n" || ch == "\r" {
                        break
                    }
                    rawHost.append(ch)
                }
            }
            if let normalized = normalizeExtractedHost(rawHost) {
                return (nil, normalized)
            }
        }

        return nil
    }

    /// 从 OpenSSH 密码提示语中提取目标主机名/IP（如 `user@host's password:`、`user@2001:db8::1's password:`、`Password for user@host:`、`(user@host) Password:`）。
    public static func extractTargetHost(from prompt: String) -> String? {
        extractTargetUserAndHost(from: prompt)?.host
    }

    /// 判定该密码提示是否明确归属于当前会话的目标主机与用户（ProxyJump 场景要求严格匹配目标主机或已知解析 HostName，防止把目标机密码喂给跳板机）。
    public static func doesPasswordPromptMatchSession(prompt: String, session: Session) -> Bool {
        let normalizedSessionHost = session.host
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        guard !normalizedSessionHost.isEmpty else { return false }

        let normalizedResolvedHost = session.resolvedHostName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()

        let hasProxyJump = !(session.proxyJump?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        guard let extracted = extractTargetUserAndHost(from: prompt) else {
            return !hasProxyJump
        }
        let hostMatches = extracted.host == normalizedSessionHost
            || (normalizedResolvedHost.map { !$0.isEmpty && extracted.host == $0 } ?? false)
        guard hostMatches else { return false }

        let trimmedSessionUser = session.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSessionUser.isEmpty, let extractedUser = extracted.user, !extractedUser.isEmpty {
            return extractedUser == trimmedSessionUser
        }
        return true
    }
}

/// 本地 Unix socket askpass 服务端（getpeereid 同用户校验 + 短期随机 token + 防死循环自动填入）。
public final class AskpassBridgeServer: @unchecked Sendable {
    public typealias InteractivePromptHandler = @Sendable (
        AskpassInteractivePrompt,
        @escaping @Sendable (AskpassInteractiveAnswer) -> Void
    ) -> Void

    public typealias SaveCandidateHandler = @Sendable (
        _ token: String,
        _ sessionID: UUID,
        _ kind: AskpassPromptKind,
        _ secret: String
    ) -> Void

    public typealias PromptObservedHandler = @Sendable (
        _ token: String,
        _ sessionID: UUID,
        _ kind: AskpassPromptKind
    ) -> Void

    private struct TicketState {
        let session: Session
        let expiresAt: Date
        var remainingRequests: Int
        var autoFillPasswordUsed: Bool = false
        var autoFillPassphraseUsed: Bool = false
    }

    private var _socketPath: String?
    public var socketPath: String? {
        lock.withLock { _socketPath }
    }

    private let vault: CredentialVault
    private let baseDirectory: URL?
    public let interactiveTimeout: TimeInterval
    private let lock = NSLock()
    private let acceptQueue = DispatchQueue(label: "com.harmonychang.harmonyterm.askpass.accept")
    private let workerQueue = DispatchQueue(label: "com.harmonychang.harmonyterm.askpass.worker", attributes: .concurrent)

    private final class WeakServerRef: @unchecked Sendable {
        weak var value: AskpassBridgeServer?
        init(_ value: AskpassBridgeServer) {
            self.value = value
        }
    }

    private var listenFD: Int32 = -1
    private var wakeWriteFD: Int32 = -1
    private var running = false
    private var tickets: [String: TicketState] = [:]

    private var _onInteractivePrompt: InteractivePromptHandler?
    private var _onSaveCandidate: SaveCandidateHandler?
    private var _onPromptObserved: PromptObservedHandler?
    private var _onPromptTimedOut: (@Sendable (UUID) -> Void)?

    public var onInteractivePrompt: InteractivePromptHandler? {
        get { lock.withLock { _onInteractivePrompt } }
        set { lock.withLock { _onInteractivePrompt = newValue } }
    }

    public var onSaveCandidate: SaveCandidateHandler? {
        get { lock.withLock { _onSaveCandidate } }
        set { lock.withLock { _onSaveCandidate = newValue } }
    }

    public var onPromptObserved: PromptObservedHandler? {
        get { lock.withLock { _onPromptObserved } }
        set { lock.withLock { _onPromptObserved = newValue } }
    }

    public var onPromptTimedOut: (@Sendable (UUID) -> Void)? {
        get { lock.withLock { _onPromptTimedOut } }
        set { lock.withLock { _onPromptTimedOut = newValue } }
    }

    public init(vault: CredentialVault, baseDirectory: URL? = nil, interactiveTimeout: TimeInterval = 120) {
        self.vault = vault
        self.baseDirectory = baseDirectory
        self.interactiveTimeout = max(0.05, interactiveTimeout)
    }

    deinit {
        stop()
    }

    /// 启动 Unix domain socket 监听，返回实际 socket 路径。
    @discardableResult
    public func start() throws -> String {
        try lock.withLock {
            if running, let currentPath = _socketPath {
                return currentPath
            }
            let path = try makeSocketPath()
            if FileManager.default.fileExists(atPath: path) {
                try? FileManager.default.removeItem(atPath: path)
            }

            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else {
                throw POSIXError(.EIO)
            }

            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(path.utf8CString)
            guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
                close(fd)
                throw POSIXError(.ENAMETOOLONG)
            }
            withUnsafeMutableBytes(of: &addr.sun_path) { ptr in
                for (index, byte) in pathBytes.enumerated() {
                    ptr[index] = UInt8(bitPattern: byte)
                }
            }

            let bindRes = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindRes == 0 else {
                let err = POSIXErrorCode(rawValue: errno) ?? .EIO
                close(fd)
                throw POSIXError(err)
            }

            chmod(path, 0o600)
            guard listen(fd, 16) == 0 else {
                let err = POSIXErrorCode(rawValue: errno) ?? .EIO
                close(fd)
                try? FileManager.default.removeItem(atPath: path)
                throw POSIXError(err)
            }

            var wakePipe: [Int32] = [-1, -1]
            guard Darwin.pipe(&wakePipe) == 0 else {
                let err = POSIXErrorCode(rawValue: errno) ?? .EIO
                close(fd)
                try? FileManager.default.removeItem(atPath: path)
                throw POSIXError(err)
            }
            let wakeReadFD = wakePipe[0]
            let wakeWrite = wakePipe[1]
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            _ = fcntl(wakeReadFD, F_SETFD, FD_CLOEXEC)
            _ = fcntl(wakeWrite, F_SETFD, FD_CLOEXEC)
            _ = fcntl(wakeReadFD, F_SETFL, O_NONBLOCK)
            _ = fcntl(wakeWrite, F_SETFL, O_NONBLOCK)

            listenFD = fd
            wakeWriteFD = wakeWrite
            _socketPath = path
            running = true

            let weakOwner = WeakServerRef(self)
            acceptQueue.async {
                defer {
                    Darwin.close(fd)
                    Darwin.close(wakeReadFD)
                }
                Self.runAcceptLoop(ownerRef: weakOwner, listenFD: fd, wakeReadFD: wakeReadFD)
            }
            return path
        }
    }

    /// 停止服务端、唤醒 accept 循环由其单点关闭 listenFD，并清理 socket 文件与全部 ticket（消除并发 close/accept FD 复用竞态）。
    public func stop() {
        let (wakeToClose, pathToRemove): (Int32, String?) = lock.withLock {
            running = false
            tickets.removeAll()
            let wake = wakeWriteFD
            let path = _socketPath
            listenFD = -1
            wakeWriteFD = -1
            _socketPath = nil
            return (wake, path)
        }
        if wakeToClose >= 0 {
            var byte: UInt8 = 1
            _ = Darwin.write(wakeToClose, &byte, 1)
            Darwin.close(wakeToClose)
        }
        if let pathToRemove, FileManager.default.fileExists(atPath: pathToRemove) {
            try? FileManager.default.removeItem(atPath: pathToRemove)
        }
    }

    private func pruneExpiredTicketsLocked(now: Date) {
        tickets = tickets.filter { _, state in
            state.expiresAt > now && state.remainingRequests > 0
        }
    }

    /// 为指定会话签发短期随机一次性凭证请求 ticket。
    public func issueTicket(
        for session: Session,
        ttl: TimeInterval = 180,
        maxRequests: Int = 10
    ) -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for i in bytes.indices {
                bytes[i] = UInt8.random(in: 0 ... 255)
            }
        }
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        let now = Date()
        let state = TicketState(
            session: session,
            expiresAt: now.addingTimeInterval(ttl),
            remainingRequests: max(1, maxRequests)
        )
        lock.withLock {
            pruneExpiredTicketsLocked(now: now)
            tickets[token] = state
        }
        return token
    }

    public func revokeTicket(token: String) {
        _ = lock.withLock {
            tickets.removeValue(forKey: token)
        }
    }

    // MARK: - 连接处理

    private static func runAcceptLoop(ownerRef: WeakServerRef, listenFD: Int32, wakeReadFD: Int32) {
        while true {
            guard let owner = ownerRef.value else { break }
            let isStillRunning = owner.lock.withLock { owner.running && owner.listenFD == listenFD }
            guard isStillRunning else { break }

            var pfds: [pollfd] = [
                pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: wakeReadFD, events: Int16(POLLIN), revents: 0),
            ]
            let pollResult = Darwin.poll(&pfds, nfds_t(pfds.count), 500)
            if pollResult < 0 {
                if errno == EINTR { continue }
                break
            }
            if pollResult == 0 {
                continue
            }
            if pfds[1].revents != 0 {
                break
            }
            guard (pfds[0].revents & Int16(POLLIN)) != 0 else {
                if (pfds[0].revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                    break
                }
                continue
            }

            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }

            guard let activeOwner = ownerRef.value else {
                Darwin.close(clientFD)
                break
            }
            activeOwner.workerQueue.async { [weak activeOwner] in
                guard let activeOwner else {
                    Darwin.close(clientFD)
                    return
                }
                activeOwner.handleClient(clientFD: clientFD)
            }
        }
    }

    private func handleClient(clientFD: Int32) {
        defer { close(clientFD) }
        var noSigPipe: Int32 = 1
        _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var rcvTimeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &rcvTimeout, socklen_t(MemoryLayout<timeval>.size))

        // 严格校验对端进程同用户身份
        var peerEUID: uid_t = 0
        var peerEGID: gid_t = 0
        guard getpeereid(clientFD, &peerEUID, &peerEGID) == 0, peerEUID == geteuid() else {
            return
        }

        guard let requestData = readRequestData(fd: clientFD),
              let request = try? JSONDecoder().decode(AskpassRequest.self, from: requestData) else {
            writeResponse(AskpassResponse(approved: false, secret: nil), to: clientFD)
            return
        }

        let response = processRequest(request)
        writeResponse(response, to: clientFD)
    }

    private func processRequest(_ request: AskpassRequest) -> AskpassResponse {
        enum Resolution {
            case denied
            case immediate(AskpassResponse, AskpassPromptKind, UUID)
            case interactive(AskpassInteractivePrompt, AskpassPromptKind)
        }

        let resolution: Resolution = lock.withLock {
            let now = Date()
            pruneExpiredTicketsLocked(now: now)
            guard var state = tickets[request.token],
                  now < state.expiresAt,
                  state.remainingRequests > 0 else {
                return .denied
            }
            state.remainingRequests -= 1

            let kind = AskpassPromptClassifier.classify(prompt: request.prompt, promptMode: request.promptMode)
            let session = state.session
            let passwordMatchesSession = (kind == .password)
                && AskpassPromptClassifier.doesPasswordPromptMatchSession(prompt: request.prompt, session: session)

            if kind == .keyPassphrase, !state.autoFillPassphraseUsed, vault.isUnlocked,
               let saved = try? vault.credentials(for: session.id)?.keyPassphrase,
               !saved.isEmpty {
                state.autoFillPassphraseUsed = true
                tickets[request.token] = state
                return .immediate(AskpassResponse(approved: true, secret: saved), kind, session.id)
            }

            if kind == .password, passwordMatchesSession, !state.autoFillPasswordUsed, vault.isUnlocked,
               let saved = try? vault.credentials(for: session.id)?.password,
               !saved.isEmpty {
                state.autoFillPasswordUsed = true
                tickets[request.token] = state
                return .immediate(AskpassResponse(approved: true, secret: saved), kind, session.id)
            }

            let isRetry: Bool
            switch kind {
            case .keyPassphrase:
                isRetry = state.autoFillPassphraseUsed
            case .password:
                isRetry = passwordMatchesSession && state.autoFillPasswordUsed
            default:
                isRetry = false
            }

            tickets[request.token] = state
            let canOfferSave = vault.isUnlocked && (
                kind == .keyPassphrase || (kind == .password && passwordMatchesSession)
            )
            let prompt = AskpassInteractivePrompt(
                token: request.token,
                sessionID: session.id,
                sessionName: session.name,
                sessionAddress: session.displayAddress,
                kind: kind,
                promptText: request.prompt,
                isRetry: isRetry,
                canOfferSave: canOfferSave
            )
            return .interactive(prompt, kind)
        }

        switch resolution {
        case .denied:
            return AskpassResponse(approved: false, secret: nil)

        case let .immediate(response, kind, sessionID):
            onPromptObserved?(request.token, sessionID, kind)
            return response

        case let .interactive(interactivePrompt, kind):
            onPromptObserved?(request.token, interactivePrompt.sessionID, kind)
            guard let handler = onInteractivePrompt else {
                return AskpassResponse(approved: false, secret: nil)
            }
            let semaphore = DispatchSemaphore(value: 0)
            final class Box: @unchecked Sendable {
                private let stateLock = NSLock()
                private var storedAnswer = AskpassInteractiveAnswer(approved: false)
                private var settled = false

                func resolve(with answer: AskpassInteractiveAnswer) -> Bool {
                    stateLock.lock()
                    defer { stateLock.unlock() }
                    guard !settled else { return false }
                    settled = true
                    storedAnswer = answer
                    return true
                }

                func expireAndRead() -> (timedOut: Bool, answer: AskpassInteractiveAnswer) {
                    stateLock.lock()
                    defer { stateLock.unlock() }
                    if !settled {
                        settled = true
                        storedAnswer = AskpassInteractiveAnswer(approved: false)
                        return (true, storedAnswer)
                    }
                    return (false, storedAnswer)
                }
            }
            let box = Box()
            handler(interactivePrompt) { answer in
                if box.resolve(with: answer) {
                    semaphore.signal()
                }
            }
            _ = semaphore.wait(timeout: .now() + interactiveTimeout)
            let outcome = box.expireAndRead()
            if outcome.timedOut {
                revokeTicket(token: request.token)
                onPromptTimedOut?(interactivePrompt.id)
                return AskpassResponse(approved: false, secret: nil)
            }

            let answer = outcome.answer
            guard answer.approved else {
                revokeTicket(token: request.token)
                return AskpassResponse(approved: false, secret: nil)
            }

            if kind == .confirm {
                let isModeConfirm = request.promptMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "confirm"
                return AskpassResponse(approved: true, secret: isModeConfirm ? nil : "yes")
            }

            if kind == .notice {
                return AskpassResponse(approved: true, secret: nil)
            }

            if answer.shouldSave,
               interactivePrompt.canOfferSave,
               vault.isUnlocked,
               let secret = answer.secret,
               !secret.isEmpty,
               (kind == .password || kind == .keyPassphrase) {
                onSaveCandidate?(request.token, interactivePrompt.sessionID, kind, secret)
            }

            return AskpassResponse(approved: true, secret: answer.secret ?? "")
        }
    }

    private func readRequestData(fd: Int32) -> Data? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < 16_384 {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n > 0 {
                buffer.append(chunk, count: n)
                if buffer.contains(0x0A) {
                    break
                }
            } else {
                break
            }
        }
        return buffer.isEmpty ? nil : buffer
    }

    private func writeResponse(_ response: AskpassResponse, to fd: Int32) {
        guard var data = try? JSONEncoder().encode(response) else { return }
        defer {
            data.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 {
                    _ = memset_s(base, ptr.count, 0, ptr.count)
                }
            }
        }
        data.append(0x0A)
        data.withUnsafeBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            var sent = 0
            while sent < ptr.count {
                let res = send(fd, base.advanced(by: sent), ptr.count - sent, 0)
                if res < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if res == 0 { break }
                sent += res
            }
        }
    }

    private func makeSocketPath() throws -> String {
        var randBytes = [UInt8](repeating: 0, count: 4)
        if SecRandomCopyBytes(kSecRandomDefault, randBytes.count, &randBytes) != errSecSuccess {
            for i in randBytes.indices {
                randBytes[i] = UInt8.random(in: 0 ... 255)
            }
        }
        let suffix = randBytes.map { String(format: "%02x", $0) }.joined()
        let fileName = "ap-\(getpid())-\(suffix).sock"

        let preferredDir = baseDirectory ?? ControlPathManager.defaultControlDirectory()
        let chosenDir = try ControlPathManager.resolveSafeSocketDirectory(
            preferred: preferredDir,
            fileName: fileName,
            ensureDirectory: true
        )
        cleanupStaleAskpassSockets(in: chosenDir)
        return chosenDir.appendingPathComponent(fileName, isDirectory: false).path
    }

    private func cleanupStaleAskpassSockets(in directory: URL) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsSubdirectoryDescendants]
        ) else {
            return
        }
        let currentPID = getpid()
        for url in entries {
            let name = url.lastPathComponent
            guard name.hasPrefix("ap-"), name.hasSuffix(".sock") else { continue }
            let parts = name.split(separator: "-")
            guard parts.count >= 3, let pidValue = Int32(parts[1]), pidValue > 0, pidValue != currentPID else {
                continue
            }
            if Darwin.kill(pidValue, 0) != 0 && errno == ESRCH {
                try? fm.removeItem(at: url)
            }
        }
    }
}
