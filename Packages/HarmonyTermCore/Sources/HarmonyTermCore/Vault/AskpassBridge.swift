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

/// 提示语分类器。
public enum AskpassPromptClassifier {
    public static func classify(prompt: String, promptMode: String?) -> AskpassPromptKind {
        let mode = promptMode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if mode == "confirm" {
            return .confirm
        }
        if mode == "none" {
            return .notice
        }
        let lower = prompt.lowercased()
        if lower.contains("(yes/no") || lower.contains("are you sure you want to continue connecting") {
            return .confirm
        }
        if lower.contains("passphrase") {
            return .keyPassphrase
        }
        if lower.contains("verification code")
            || lower.contains("one-time")
            || lower.contains("otp")
            || lower.contains("authenticator")
            || lower.contains("2fa") {
            return .twoFactor
        }
        return .password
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

    public private(set) var socketPath: String?

    private let vault: CredentialVault
    private let baseDirectory: URL?
    public let interactiveTimeout: TimeInterval
    private let lock = NSLock()
    private let acceptQueue = DispatchQueue(label: "com.harmonychang.harmonyterm.askpass.accept")
    private let workerQueue = DispatchQueue(label: "com.harmonychang.harmonyterm.askpass.worker", attributes: .concurrent)

    private var listenFD: Int32 = -1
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
            if running, let socketPath {
                return socketPath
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

            listenFD = fd
            socketPath = path
            running = true

            acceptQueue.async { [weak self] in
                self?.runAcceptLoop(listenFD: fd)
            }
            return path
        }
    }

    /// 停止服务端、关闭 socket 并清理文件与全部 ticket。
    public func stop() {
        let (fdToClose, pathToRemove): (Int32, String?) = lock.withLock {
            running = false
            tickets.removeAll()
            let fd = listenFD
            let path = socketPath
            listenFD = -1
            socketPath = nil
            return (fd, path)
        }
        if fdToClose >= 0 {
            close(fdToClose)
        }
        if let pathToRemove, FileManager.default.fileExists(atPath: pathToRemove) {
            try? FileManager.default.removeItem(atPath: pathToRemove)
        }
    }

    /// 为指定会话签发短期随机一次性凭证请求 ticket。
    public func issueTicket(
        for session: Session,
        ttl: TimeInterval = 180,
        maxRequests: Int = 10
    ) -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        let state = TicketState(
            session: session,
            expiresAt: Date().addingTimeInterval(ttl),
            remainingRequests: max(1, maxRequests)
        )
        lock.withLock {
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

    private func runAcceptLoop(listenFD: Int32) {
        while true {
            let isStillRunning = lock.withLock { running && self.listenFD == listenFD }
            guard isStillRunning else { break }

            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let pollResult = poll(&pfd, 1, 150)
            if pollResult < 0 {
                if errno == EINTR { continue }
                break
            }
            if pollResult == 0 {
                continue
            }

            let clientFD = accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }

            workerQueue.async { [weak self] in
                self?.handleClient(clientFD: clientFD)
            }
        }
    }

    private func handleClient(clientFD: Int32) {
        defer { close(clientFD) }
        var noSigPipe: Int32 = 1
        _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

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
            guard var state = tickets[request.token],
                  Date() < state.expiresAt,
                  state.remainingRequests > 0 else {
                return .denied
            }
            state.remainingRequests -= 1

            let kind = AskpassPromptClassifier.classify(prompt: request.prompt, promptMode: request.promptMode)
            let session = state.session

            if kind == .keyPassphrase, !state.autoFillPassphraseUsed, vault.isUnlocked,
               let saved = try? vault.credentials(for: session.id)?.keyPassphrase,
               !saved.isEmpty {
                state.autoFillPassphraseUsed = true
                tickets[request.token] = state
                return .immediate(AskpassResponse(approved: true, secret: saved), kind, session.id)
            }

            if kind == .password, !state.autoFillPasswordUsed, vault.isUnlocked,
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
                isRetry = state.autoFillPasswordUsed
            default:
                isRetry = false
            }

            tickets[request.token] = state
            let canOfferSave = vault.isUnlocked && (kind == .password || kind == .keyPassphrase)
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
        data.append(0x0A)
        data.withUnsafeBytes { ptr in
            var sent = 0
            while sent < ptr.count {
                let res = send(fd, ptr.baseAddress!.advanced(by: sent), ptr.count - sent, 0)
                if res <= 0 { break }
                sent += res
            }
        }
    }

    private func makeSocketPath() throws -> String {
        var randBytes = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, randBytes.count, &randBytes)
        let suffix = randBytes.map { String(format: "%02x", $0) }.joined()
        let fileName = "ap-\(getpid())-\(suffix).sock"

        let preferredDir = baseDirectory ?? ControlPathManager.defaultControlDirectory()
        let preferredPath = preferredDir.appendingPathComponent(fileName, isDirectory: false).path
        let chosenDir: URL
        if preferredPath.utf8.count <= ControlPathManager.maxSocketPathBytes {
            chosenDir = preferredDir
        } else {
            chosenDir = URL(fileURLWithPath: "/tmp/ht-\(getuid())", isDirectory: true)
        }

        try FileManager.default.createDirectory(
            at: chosenDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: chosenDir.path)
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
