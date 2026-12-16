import CommonCrypto
import CryptoKit
import Foundation
import Security

/// 单个会话在保险库中保存的敏感凭据。
public struct SessionCredentials: Codable, Equatable, Sendable {
    public var password: String?
    public var keyPassphrase: String?
    public var updatedAt: Date

    public init(
        password: String? = nil,
        keyPassphrase: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.password = password
        self.keyPassphrase = keyPassphrase
        self.updatedAt = updatedAt
    }

    public var isEmpty: Bool {
        let pwdEmpty = password?.isEmpty ?? true
        let keyEmpty = keyPassphrase?.isEmpty ?? true
        return pwdEmpty && keyEmpty
    }
}

/// 凭据保险库错误类型。
public enum VaultError: Error, Equatable, LocalizedError, Sendable {
    case notInitialized
    case locked
    case invalidPassword
    case emptyPassword
    case invalidRecoveryKey
    case emptyRecoveryKey
    case recoveryKeyNotConfigured
    case corruptedFile
    case cryptoFailure

    public var errorDescription: String? {
        switch self {
        case .notInitialized:
            return "尚未设置主密码"
        case .locked:
            return "凭据保险库已锁定"
        case .invalidPassword:
            return "主密码不正确"
        case .emptyPassword:
            return "主密码不能为空"
        case .invalidRecoveryKey:
            return "恢复密钥不正确"
        case .emptyRecoveryKey:
            return "恢复密钥不能为空"
        case .recoveryKeyNotConfigured:
            return "当前保险库尚未配置恢复密钥"
        case .corruptedFile:
            return "保险库文件损坏或格式不兼容"
        case .cryptoFailure:
            return "加密或密钥派生失败"
        }
    }
}

/// 恢复密钥编解码与规范化工具（Crockford Base32，120-bit 随机熵）。
public enum RecoveryKeyCodec: Sendable {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let charMap: [Character: Int] = {
        var map: [Character: Int] = [:]
        for (idx, ch) in alphabet.enumerated() {
            map[ch] = idx
        }
        return map
    }()

    /// 生成随机 120-bit 恢复密钥并格式化为 `HTRK-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX`。
    public static func generate() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 15)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw VaultError.cryptoFailure
        }
        defer {
            bytes.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 {
                    memset_s(base, ptr.count, 0, ptr.count)
                }
            }
        }

        var encoded = [Character]()
        encoded.reserveCapacity(24)
        for chunkStart in stride(from: 0, to: bytes.count, by: 5) {
            let b0 = UInt64(bytes[chunkStart])
            let b1 = UInt64(bytes[chunkStart + 1])
            let b2 = UInt64(bytes[chunkStart + 2])
            let b3 = UInt64(bytes[chunkStart + 3])
            let b4 = UInt64(bytes[chunkStart + 4])
            let val40 = (b0 << 32) | (b1 << 24) | (b2 << 16) | (b3 << 8) | b4
            for shift in stride(from: 35, through: 0, by: -5) {
                let idx = Int((val40 >> shift) & 0x1F)
                encoded.append(alphabet[idx])
            }
        }
        return formatGrouped(String(encoded))
    }

    /// 规范化用户输入的恢复密钥（去空白与分隔符、忽略可选 `HTRK` 前缀、转大写、`O->0`、`I/L->1`）；不合法返回空字符串。
    public static func normalize(_ raw: String) -> String {
        var stripped = ""
        stripped.reserveCapacity(raw.count)
        for ch in raw.uppercased() {
            if ch.isWhitespace || ch == "-" || ch == "_" {
                continue
            }
            switch ch {
            case "O":
                stripped.append("0")
            case "I", "L":
                stripped.append("1")
            default:
                stripped.append(ch)
            }
        }
        if stripped.hasPrefix("HTRK") {
            stripped.removeFirst(4)
        }
        guard stripped.count == 24 else {
            return ""
        }
        for ch in stripped where charMap[ch] == nil {
            return ""
        }
        return stripped
    }

    private static func formatGrouped(_ raw24: String) -> String {
        let chars = Array(raw24)
        var groups = ["HTRK"]
        for i in stride(from: 0, to: chars.count, by: 4) {
            groups.append(String(chars[i ..< min(i + 4, chars.count)]))
        }
        return groups.joined(separator: "-")
    }
}

/// 保险库文件头元信息（便于测试验证文件结构）。
public struct VaultFileHeader: Equatable, Sendable {
    public static let magicBytes: [UInt8] = Array("HTV1".utf8)
    public static let v2MagicBytes: [UInt8] = Array("HTV2".utf8)
    public static let currentVersion: UInt16 = 1
    public static let defaultIterations: UInt32 = 600_000
    public static let maxAllowedIterations: UInt32 = 2_000_000
    public static let headerByteCount = 54

    public let version: UInt16
    public let iterations: UInt32
    public let salt: Data
    public let nonce: Data
}

/// 仅驻留内存的会话临时密封密钥（Touch ID 锁屏快速解屏专用，绝不落盘或序列化）。
public final class SealedSessionSecret: @unchecked Sendable {
    private let lock = NSLock()
    private var keyBytes: [UInt8]?
    private var combinedCiphertext: Data?

    fileprivate init(masterPasswordBytes: [UInt8]) throws {
        let symmetricKey = SymmetricKey(size: .bits256)
        let keyData = symmetricKey.withUnsafeBytes { Array($0) }
        var plainData = Data(masterPasswordBytes)
        defer {
            plainData.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 {
                    memset_s(base, ptr.count, 0, ptr.count)
                }
            }
        }
        let sealedBox = try AES.GCM.seal(plainData, using: symmetricKey)
        guard let combined = sealedBox.combined else {
            throw VaultError.cryptoFailure
        }
        self.keyBytes = keyData
        self.combinedCiphertext = combined
    }

    deinit {
        clear()
    }

    public var isValid: Bool {
        lock.withLock { keyBytes != nil && combinedCiphertext != nil }
    }

    public func clear() {
        lock.withLock {
            // D10: 原地清零，避免 `if var bytes = keyBytes` 触发 Swift CoW 仅清零副本。
            if keyBytes != nil {
                keyBytes!.withUnsafeMutableBytes { ptr in
                    if let base = ptr.baseAddress, ptr.count > 0 {
                        memset_s(base, ptr.count, 0, ptr.count)
                    }
                }
                keyBytes = nil
            }
            if combinedCiphertext != nil {
                combinedCiphertext!.withUnsafeMutableBytes { ptr in
                    if let base = ptr.baseAddress, ptr.count > 0 {
                        memset_s(base, ptr.count, 0, ptr.count)
                    }
                }
                combinedCiphertext = nil
            }
        }
    }

    fileprivate func open() throws -> [UInt8] {
        try lock.withLock {
            guard let keyBytes, let combinedCiphertext else {
                throw VaultError.locked
            }
            let key = SymmetricKey(data: keyBytes)
            let box = try AES.GCM.SealedBox(combined: combinedCiphertext)
            var plainData = try AES.GCM.open(box, using: key)
            defer {
                plainData.withUnsafeMutableBytes { ptr in
                    if let base = ptr.baseAddress, ptr.count > 0 {
                        memset_s(base, ptr.count, 0, ptr.count)
                    }
                }
            }
            return Array(plainData)
        }
    }
}

/// 主密码加密的凭据保险库（PBKDF2-SHA256 + AES-GCM，支持 HTV2 双层密钥封装、恢复密钥与加密归档备份）。
public final class CredentialVault: @unchecked Sendable {
    private struct VaultEnvelope: Codable {
        var version: Int
        var credentials: [String: SessionCredentials]
    }

    private struct WrappedKeySlot: Codable {
        var salt: Data
        var iterations: UInt32
        var nonce: Data
        var wrappedDEK: Data
    }

    private struct VaultV2File: Codable {
        var version: Int
        var masterSlot: WrappedKeySlot
        var recoverySlot: WrappedKeySlot?
        var payloadNonce: Data
        var payloadCiphertext: Data
    }

    private struct LoadedVaultState {
        var credentials: [String: SessionCredentials]
        var dekBytes: [UInt8]?
        var masterSlot: WrappedKeySlot?
        var recoverySlot: WrappedKeySlot?
    }

    public let fileURL: URL
    public let iterations: UInt32

    private let lockObject = NSLock()
    private var unlockedFlag = false
    private var masterPasswordBytes: [UInt8]?
    private var cachedDEKBytes: [UInt8]?
    private var cachedMasterSlot: WrappedKeySlot?
    private var cachedRecoverySlot: WrappedKeySlot?
    private var cachedCredentials: [String: SessionCredentials] = [:]

    public init(
        fileURL: URL? = nil,
        iterations: UInt32 = VaultFileHeader.defaultIterations
    ) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first!
            self.fileURL = appSupport
                .appendingPathComponent(HarmonyTermCore.appSupportDirectoryName, isDirectory: true)
                .appendingPathComponent("vault.bin", isDirectory: false)
        }
        self.iterations = max(1, iterations)
    }

    deinit {
        zeroizeSensitiveBuffers()
    }

    public var vaultExists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    public var backupDirectoryURL: URL {
        fileURL.deletingLastPathComponent()
            .appendingPathComponent("vault-backups", isDirectory: true)
    }

    public var isUnlocked: Bool {
        lockObject.withLock { unlockedFlag }
    }

    /// 无需解锁即可读取当前保险库是否已配置恢复密钥（HTV1 旧文件返回 false）。
    public var hasRecoveryKey: Bool {
        lockObject.withLock {
            if unlockedFlag {
                return cachedRecoverySlot != nil
            }
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let data = try? Data(contentsOf: fileURL),
                  let v2 = try? Self.parseV2File(from: data) else {
                return false
            }
            return v2.recoverySlot != nil
        }
    }

    /// 当前已解锁状态下保存的会话凭据条目数（锁定时返回 0）。
    public var savedCredentialCount: Int {
        lockObject.withLock {
            guard unlockedFlag else { return 0 }
            return cachedCredentials.values.filter { !$0.isEmpty }.count
        }
    }

    /// 首次设置主密码（创建含双层密钥封装与恢复密钥的 HTV2 空保险库并保持解锁状态，返回格式化恢复密钥）。
    @discardableResult
    public func setupMasterPassword(_ password: String) throws -> String {
        guard !password.isEmpty else {
            throw VaultError.emptyPassword
        }
        return try lockObject.withLock {
            var passwordBytes = Array(password.utf8)
            var dekBytes = try generateRandomDEKBytes()
            var transferredOwnership = false
            defer {
                if !transferredOwnership {
                    zeroizeBytes(&passwordBytes)
                    zeroizeBytes(&dekBytes)
                }
            }
            let formattedRecoveryKey = try RecoveryKeyCodec.generate()
            let normalizedRecoveryKey = RecoveryKeyCodec.normalize(formattedRecoveryKey)
            var recoveryInputBytes = Array(normalizedRecoveryKey.utf8)
            defer { zeroizeBytes(&recoveryInputBytes) }

            let recoverySlot = try wrapDEK(
                dekBytes: dekBytes,
                keyInputBytes: recoveryInputBytes,
                slotKind: "recovery",
                iterations: iterations
            )
            let emptyMap: [String: SessionCredentials] = [:]
            let masterSlot = try writeLockedVaultV2(
                credentials: emptyMap,
                passwordBytes: passwordBytes,
                dekBytes: dekBytes,
                recoverySlot: recoverySlot,
                iterations: iterations
            )
            zeroizeSensitiveBuffersLocked()
            masterPasswordBytes = passwordBytes
            cachedDEKBytes = dekBytes
            transferredOwnership = true
            cachedMasterSlot = masterSlot
            cachedRecoverySlot = recoverySlot
            cachedCredentials = emptyMap
            unlockedFlag = true
            return formattedRecoveryKey
        }
    }

    /// 使用主密码解锁现有保险库（兼容读取 HTV1 与 HTV2）。
    public func unlock(masterPassword: String) throws {
        guard !masterPassword.isEmpty else {
            throw VaultError.emptyPassword
        }
        try lockObject.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw VaultError.notInitialized
            }
            var passwordBytes = Array(masterPassword.utf8)
            var transferredOwnership = false
            defer {
                if !transferredOwnership {
                    zeroizeBytes(&passwordBytes)
                }
            }
            let state = try readVault(from: fileURL, passwordBytes: passwordBytes)
            zeroizeSensitiveBuffersLocked()
            masterPasswordBytes = passwordBytes
            transferredOwnership = true
            cachedDEKBytes = state.dekBytes
            cachedMasterSlot = state.masterSlot
            cachedRecoverySlot = state.recoverySlot
            cachedCredentials = state.credentials
            unlockedFlag = true
        }
    }

    /// 校验主密码是否正确（不改变当前锁定状态或覆盖缓存）。
    public func verifyMasterPassword(_ password: String) throws {
        guard !password.isEmpty else {
            throw VaultError.emptyPassword
        }
        try lockObject.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw VaultError.notInitialized
            }
            var passwordBytes = Array(password.utf8)
            defer { zeroizeBytes(&passwordBytes) }
            var state = try readVault(from: fileURL, passwordBytes: passwordBytes)
            if state.dekBytes != nil {
                zeroizeBytes(&state.dekBytes!)
            }
        }
    }

    /// 锁定保险库并清零内存中的敏感缓冲。
    public func lock() {
        lockObject.withLock {
            unlockedFlag = false
            cachedCredentials.removeAll(keepingCapacity: false)
            zeroizeSensitiveBuffersLocked()
        }
    }

    /// 导出仅存内存的临时密封密钥，供锁定期间经 Touch ID 快速恢复使用。
    public func exportSealedSessionSecret() -> SealedSessionSecret? {
        lockObject.withLock {
            guard unlockedFlag, let passwordBytes = masterPasswordBytes else {
                return nil
            }
            return try? SealedSessionSecret(masterPasswordBytes: passwordBytes)
        }
    }

    /// 使用内存临时密封密钥重新解锁保险库，并在验证后清理临时副本。
    public func unlock(using sealed: SealedSessionSecret) throws {
        var decryptedBytes = try sealed.open()
        defer { zeroizeBytes(&decryptedBytes) }
        guard !decryptedBytes.isEmpty else {
            throw VaultError.emptyPassword
        }
        try lockObject.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw VaultError.notInitialized
            }
            let state = try readVault(from: fileURL, passwordBytes: decryptedBytes)
            zeroizeSensitiveBuffersLocked()
            masterPasswordBytes = Array(decryptedBytes)
            cachedDEKBytes = state.dekBytes
            cachedMasterSlot = state.masterSlot
            cachedRecoverySlot = state.recoverySlot
            cachedCredentials = state.credentials
            unlockedFlag = true
        }
    }

    /// 修改主密码（验证旧密码后刷新主密码封装并重新加密全部凭据，若存在恢复密钥则保持其持续有效）。
    public func changeMasterPassword(current: String, new: String) throws {
        guard !current.isEmpty, !new.isEmpty else {
            throw VaultError.emptyPassword
        }
        try lockObject.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw VaultError.notInitialized
            }
            var currentBytes = Array(current.utf8)
            defer { zeroizeBytes(&currentBytes) }
            var state = try readVault(from: fileURL, passwordBytes: currentBytes)
            // 无恢复密钥槽位时顺带轮换全新 DEK；存在恢复密钥槽位时保留原 DEK 以保持已打印的恢复密钥持续有效。
            var dekBytes: [UInt8]
            if state.recoverySlot == nil {
                if state.dekBytes != nil {
                    zeroizeBytes(&state.dekBytes!)
                    state.dekBytes = nil
                }
                dekBytes = try generateRandomDEKBytes()
            } else {
                dekBytes = try state.dekBytes ?? generateRandomDEKBytes()
            }
            var newBytes = Array(new.utf8)
            var transferredOwnership = false
            defer {
                if !transferredOwnership {
                    zeroizeBytes(&newBytes)
                    zeroizeBytes(&dekBytes)
                }
            }
            let newMasterSlot = try writeLockedVaultV2(
                credentials: state.credentials,
                passwordBytes: newBytes,
                dekBytes: dekBytes,
                recoverySlot: state.recoverySlot,
                iterations: iterations
            )
            zeroizeSensitiveBuffersLocked()
            masterPasswordBytes = newBytes
            cachedDEKBytes = dekBytes
            transferredOwnership = true
            cachedMasterSlot = newMasterSlot
            cachedRecoverySlot = state.recoverySlot
            cachedCredentials = state.credentials
            unlockedFlag = true
        }
    }

    /// 验证当前主密码后生成（或重新生成）恢复密钥，并无缝将旧 HTV1 保险库升级为 HTV2。
    public func generateRecoveryKey(currentMasterPassword: String) throws -> String {
        guard !currentMasterPassword.isEmpty else {
            throw VaultError.emptyPassword
        }
        return try lockObject.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw VaultError.notInitialized
            }
            var currentBytes = Array(currentMasterPassword.utf8)
            var dekBytes: [UInt8] = []
            var transferredOwnership = false
            defer {
                if !transferredOwnership {
                    zeroizeBytes(&currentBytes)
                    zeroizeBytes(&dekBytes)
                }
            }
            let state = try readVault(from: fileURL, passwordBytes: currentBytes)
            dekBytes = try state.dekBytes ?? generateRandomDEKBytes()

            let formattedRecoveryKey = try RecoveryKeyCodec.generate()
            let normalizedRecoveryKey = RecoveryKeyCodec.normalize(formattedRecoveryKey)
            var recoveryInputBytes = Array(normalizedRecoveryKey.utf8)
            defer { zeroizeBytes(&recoveryInputBytes) }

            let newRecoverySlot = try wrapDEK(
                dekBytes: dekBytes,
                keyInputBytes: recoveryInputBytes,
                slotKind: "recovery",
                iterations: iterations
            )
            let masterSlot = try writeLockedVaultV2(
                credentials: state.credentials,
                passwordBytes: currentBytes,
                dekBytes: dekBytes,
                recoverySlot: newRecoverySlot,
                iterations: iterations
            )
            zeroizeSensitiveBuffersLocked()
            masterPasswordBytes = currentBytes
            cachedDEKBytes = dekBytes
            transferredOwnership = true
            cachedMasterSlot = masterSlot
            cachedRecoverySlot = newRecoverySlot
            cachedCredentials = state.credentials
            unlockedFlag = true
            return formattedRecoveryKey
        }
    }

    /// 使用恢复密钥无损重设主密码（轮换全新 DEK 与全新恢复密钥，保留全部已保存凭据并立即解锁）。
    @discardableResult
    public func recoverMasterPassword(recoveryKey: String, newMasterPassword: String) throws -> String {
        guard !newMasterPassword.isEmpty else {
            throw VaultError.emptyPassword
        }
        let trimmedRecovery = recoveryKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRecovery.isEmpty else {
            throw VaultError.emptyRecoveryKey
        }
        let normalizedRecovery = RecoveryKeyCodec.normalize(trimmedRecovery)
        guard !normalizedRecovery.isEmpty else {
            throw VaultError.invalidRecoveryKey
        }

        return try lockObject.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw VaultError.notInitialized
            }
            let data: Data
            do {
                data = try Data(contentsOf: fileURL)
            } catch {
                throw VaultError.corruptedFile
            }
            guard let v2 = try Self.parseV2File(from: data) else {
                // HTV1 文件无 recoverySlot
                throw VaultError.recoveryKeyNotConfigured
            }
            guard let oldRecoverySlot = v2.recoverySlot else {
                throw VaultError.recoveryKeyNotConfigured
            }

            var oldRecoveryBytes = Array(normalizedRecovery.utf8)
            defer { zeroizeBytes(&oldRecoveryBytes) }

            var oldDEKBytes = try unwrapDEK(
                slot: oldRecoverySlot,
                keyInputBytes: oldRecoveryBytes,
                slotKind: "recovery",
                failureError: .invalidRecoveryKey
            )
            defer { zeroizeBytes(&oldDEKBytes) }

            let credentials = try decryptV2Payload(
                nonceData: v2.payloadNonce,
                ciphertextAndTag: v2.payloadCiphertext,
                dekBytes: oldDEKBytes
            )

            var newDEKBytes = try generateRandomDEKBytes()
            var newPasswordBytes = Array(newMasterPassword.utf8)
            var transferredOwnership = false
            defer {
                if !transferredOwnership {
                    zeroizeBytes(&newDEKBytes)
                    zeroizeBytes(&newPasswordBytes)
                }
            }
            let newFormattedRecovery = try RecoveryKeyCodec.generate()
            let newNormalizedRecovery = RecoveryKeyCodec.normalize(newFormattedRecovery)
            var newRecoveryInputBytes = Array(newNormalizedRecovery.utf8)
            defer { zeroizeBytes(&newRecoveryInputBytes) }

            let newRecoverySlot = try wrapDEK(
                dekBytes: newDEKBytes,
                keyInputBytes: newRecoveryInputBytes,
                slotKind: "recovery",
                iterations: iterations
            )
            let newMasterSlot = try writeLockedVaultV2(
                credentials: credentials,
                passwordBytes: newPasswordBytes,
                dekBytes: newDEKBytes,
                recoverySlot: newRecoverySlot,
                iterations: iterations
            )

            zeroizeSensitiveBuffersLocked()
            masterPasswordBytes = newPasswordBytes
            cachedDEKBytes = newDEKBytes
            transferredOwnership = true
            cachedMasterSlot = newMasterSlot
            cachedRecoverySlot = newRecoverySlot
            cachedCredentials = credentials
            unlockedFlag = true
            return newFormattedRecovery
        }
    }

    /// 安全重置保险库：先锁定清零并自动将原加密 vault.bin 归档至 `vault-backups/`，再移除当前主文件。
    @discardableResult
    public func resetVaultWithBackup() throws -> URL? {
        try lockObject.withLock {
            unlockedFlag = false
            cachedCredentials.removeAll(keepingCapacity: false)
            zeroizeSensitiveBuffersLocked()
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return nil
            }
            let backupURL = try archiveExistingVaultLocked()
            try FileManager.default.removeItem(at: fileURL)
            return backupURL
        }
    }

    /// 兼容调用入口：统一走自动归档备份重置流程。
    public func resetVault() throws {
        _ = try resetVaultWithBackup()
    }

    /// 列出加密备份目录下可用的 `.bak` 归档文件（按修改时间倒序）。
    public func listVaultBackups() -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: backupDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items
            .filter { $0.pathExtension == "bak" }
            .sorted { lhs, rhs in
                let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return lDate > rDate
            }
    }

    /// 仅校验指定加密备份文件与原主密码是否可成功解密（不修改当前磁盘或内存状态）。
    public func verifyBackup(at backupURL: URL, masterPassword: String) throws {
        guard !masterPassword.isEmpty else {
            throw VaultError.emptyPassword
        }
        try lockObject.withLock {
            var passwordBytes = Array(masterPassword.utf8)
            defer { zeroizeBytes(&passwordBytes) }
            var state = try readVault(from: backupURL, passwordBytes: passwordBytes)
            if state.dekBytes != nil {
                zeroizeBytes(&state.dekBytes!)
                state.dekBytes = nil
            }
        }
    }

    /// 从指定的加密 `.bak` 文件验证原主密码后无损恢复保险库（兼容 HTV1 与 HTV2；若当前已有 vault.bin 先自动归档）。
    public func restoreVaultFromBackup(backupURL: URL, masterPassword: String) throws {
        guard !masterPassword.isEmpty else {
            throw VaultError.emptyPassword
        }
        try lockObject.withLock {
            var passwordBytes = Array(masterPassword.utf8)
            var dekBytes: [UInt8] = []
            var transferredOwnership = false
            defer {
                if !transferredOwnership {
                    zeroizeBytes(&passwordBytes)
                    zeroizeBytes(&dekBytes)
                }
            }
            let state = try readVault(from: backupURL, passwordBytes: passwordBytes)
            dekBytes = try state.dekBytes ?? generateRandomDEKBytes()

            if FileManager.default.fileExists(atPath: fileURL.path),
               backupURL.standardizedFileURL != fileURL.standardizedFileURL {
                _ = try archiveExistingVaultLocked()
            }

            let restoredMasterSlot = try writeLockedVaultV2(
                credentials: state.credentials,
                passwordBytes: passwordBytes,
                dekBytes: dekBytes,
                recoverySlot: state.recoverySlot,
                iterations: iterations
            )
            zeroizeSensitiveBuffersLocked()
            masterPasswordBytes = passwordBytes
            cachedDEKBytes = dekBytes
            transferredOwnership = true
            cachedMasterSlot = restoredMasterSlot
            cachedRecoverySlot = state.recoverySlot
            cachedCredentials = state.credentials
            unlockedFlag = true
        }
    }

    /// 读取指定会话的凭据（未解锁时抛出 .locked）。
    public func credentials(for sessionID: UUID) throws -> SessionCredentials? {
        try lockObject.withLock {
            guard unlockedFlag else {
                throw VaultError.locked
            }
            return cachedCredentials[sessionID.uuidString]
        }
    }

    /// 写入或清除指定会话的凭据（HTV2 下复用已缓存 DEK 与主密码槽位，仅生成新 payload nonce，避免日常写入重跑 PBKDF2）。
    public func setCredentials(_ credentials: SessionCredentials?, for sessionID: UUID) throws {
        try lockObject.withLock {
            guard unlockedFlag, let passwordBytes = masterPasswordBytes else {
                throw VaultError.locked
            }
            var next = cachedCredentials
            if let credentials, !credentials.isEmpty {
                var normalized = credentials
                normalized.updatedAt = Date()
                next[sessionID.uuidString] = normalized
            } else {
                next.removeValue(forKey: sessionID.uuidString)
            }
            if let dekBytes = cachedDEKBytes, let masterSlot = cachedMasterSlot {
                try writeLockedVaultV2(
                    credentials: next,
                    dekBytes: dekBytes,
                    masterSlot: masterSlot,
                    recoverySlot: cachedRecoverySlot
                )
            } else {
                let dekBytes = try cachedDEKBytes ?? generateRandomDEKBytes()
                let newMasterSlot = try writeLockedVaultV2(
                    credentials: next,
                    passwordBytes: passwordBytes,
                    dekBytes: dekBytes,
                    recoverySlot: cachedRecoverySlot,
                    iterations: iterations
                )
                cachedDEKBytes = dekBytes
                cachedMasterSlot = newMasterSlot
            }
            cachedCredentials = next
        }
    }

    /// 将源会话在保险库中保存的凭据原子复制到目标会话（锁定时抛出 .locked；源会话无已保存凭据时返回 false）。
    @discardableResult
    public func copyCredentials(from sourceID: UUID, to targetID: UUID) throws -> Bool {
        try lockObject.withLock {
            guard unlockedFlag, let passwordBytes = masterPasswordBytes else {
                throw VaultError.locked
            }
            guard var existing = cachedCredentials[sourceID.uuidString], !existing.isEmpty else {
                return false
            }
            existing.updatedAt = Date()
            var next = cachedCredentials
            next[targetID.uuidString] = existing
            if let dekBytes = cachedDEKBytes, let masterSlot = cachedMasterSlot {
                try writeLockedVaultV2(
                    credentials: next,
                    dekBytes: dekBytes,
                    masterSlot: masterSlot,
                    recoverySlot: cachedRecoverySlot
                )
            } else {
                let dekBytes = try cachedDEKBytes ?? generateRandomDEKBytes()
                let newMasterSlot = try writeLockedVaultV2(
                    credentials: next,
                    passwordBytes: passwordBytes,
                    dekBytes: dekBytes,
                    recoverySlot: cachedRecoverySlot,
                    iterations: iterations
                )
                cachedDEKBytes = dekBytes
                cachedMasterSlot = newMasterSlot
            }
            cachedCredentials = next
            return true
        }
    }

    /// 当前会话是否在保险库中存有非空凭据（锁定时返回 false）。
    public func hasSavedCredentials(for sessionID: UUID) -> Bool {
        lockObject.withLock {
            guard unlockedFlag else { return false }
            guard let item = cachedCredentials[sessionID.uuidString] else { return false }
            return !item.isEmpty
        }
    }

    /// 读取文件头信息（无需解锁，兼容 HTV1 与 HTV2）。
    public func readHeader() throws -> VaultFileHeader {
        try lockObject.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw VaultError.notInitialized
            }
            let data = try Data(contentsOf: fileURL)
            if let v2 = try Self.parseV2File(from: data) {
                return VaultFileHeader(
                    version: 2,
                    iterations: v2.masterSlot.iterations,
                    salt: v2.masterSlot.salt,
                    nonce: v2.masterSlot.nonce
                )
            }
            return try Self.parseHeader(from: data)
        }
    }

    // MARK: - 内部实现

    private func zeroizeSensitiveBuffers() {
        lockObject.withLock {
            zeroizeSensitiveBuffersLocked()
        }
    }

    private func zeroizeSensitiveBuffersLocked() {
        if masterPasswordBytes != nil {
            zeroizeBytes(&masterPasswordBytes!)
            masterPasswordBytes = nil
        }
        if cachedDEKBytes != nil {
            zeroizeBytes(&cachedDEKBytes!)
            cachedDEKBytes = nil
        }
        cachedMasterSlot = nil
        cachedRecoverySlot = nil
    }

    private func zeroizeBytes(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress, ptr.count > 0 {
                memset_s(base, ptr.count, 0, ptr.count)
            }
        }
    }

    private func zeroizeData(_ data: inout Data) {
        data.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress, ptr.count > 0 {
                memset_s(base, ptr.count, 0, ptr.count)
            }
        }
    }

    private func generateRandomDEKBytes() throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw VaultError.cryptoFailure
        }
        return bytes
    }

    private func slotAAD(kind: String, salt: Data, iterations: UInt32) -> Data {
        Data("HTV2|\(kind)|\(salt.base64EncodedString())|\(iterations)".utf8)
    }

    private static let payloadV2AAD = Data("HTV2|payload|v2".utf8)

    private func wrapDEK(
        dekBytes: [UInt8],
        keyInputBytes: [UInt8],
        slotKind: String,
        iterations: UInt32
    ) throws -> WrappedKeySlot {
        var saltBytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes) == errSecSuccess else {
            throw VaultError.cryptoFailure
        }
        let salt = Data(saltBytes)
        let kek = try deriveKey(passwordBytes: keyInputBytes, salt: salt, iterations: iterations)
        let nonce = AES.GCM.Nonce()
        let nonceData = Data(nonce)
        guard nonceData.count == 12 else {
            throw VaultError.cryptoFailure
        }
        let aad = slotAAD(kind: slotKind, salt: salt, iterations: iterations)
        var dekData = Data(dekBytes)
        defer { zeroizeData(&dekData) }
        let sealedBox = try AES.GCM.seal(dekData, using: kek, nonce: nonce, authenticating: aad)
        var combined = Data(capacity: sealedBox.ciphertext.count + sealedBox.tag.count)
        combined.append(sealedBox.ciphertext)
        combined.append(sealedBox.tag)
        return WrappedKeySlot(salt: salt, iterations: iterations, nonce: nonceData, wrappedDEK: combined)
    }

    private func unwrapDEK(
        slot: WrappedKeySlot,
        keyInputBytes: [UInt8],
        slotKind: String,
        failureError: VaultError
    ) throws -> [UInt8] {
        guard slot.iterations > 0,
              slot.iterations <= VaultFileHeader.maxAllowedIterations,
              slot.wrappedDEK.count == 48,
              slot.salt.count == 32 else {
            throw VaultError.corruptedFile
        }
        let gcmNonce: AES.GCM.Nonce
        do {
            gcmNonce = try AES.GCM.Nonce(data: slot.nonce)
        } catch {
            throw VaultError.corruptedFile
        }
        let ciphertext = slot.wrappedDEK.dropLast(16)
        let tag = slot.wrappedDEK.suffix(16)
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
        } catch {
            throw VaultError.corruptedFile
        }
        let kek = try deriveKey(passwordBytes: keyInputBytes, salt: slot.salt, iterations: slot.iterations)
        let aad = slotAAD(kind: slotKind, salt: slot.salt, iterations: slot.iterations)
        do {
            var plainDEK = try AES.GCM.open(sealedBox, using: kek, authenticating: aad)
            defer { zeroizeData(&plainDEK) }
            guard plainDEK.count == 32 else {
                throw VaultError.corruptedFile
            }
            return Array(plainDEK)
        } catch CryptoKitError.authenticationFailure {
            throw failureError
        } catch let err as VaultError {
            throw err
        } catch {
            throw VaultError.corruptedFile
        }
    }

    private func decryptV2Payload(
        nonceData: Data,
        ciphertextAndTag: Data,
        dekBytes: [UInt8]
    ) throws -> [String: SessionCredentials] {
        guard ciphertextAndTag.count >= 16, dekBytes.count == 32 else {
            throw VaultError.corruptedFile
        }
        let gcmNonce: AES.GCM.Nonce
        do {
            gcmNonce = try AES.GCM.Nonce(data: nonceData)
        } catch {
            throw VaultError.corruptedFile
        }
        let ciphertext = ciphertextAndTag.dropLast(16)
        let tag = ciphertextAndTag.suffix(16)
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
        } catch {
            throw VaultError.corruptedFile
        }
        let dek = SymmetricKey(data: dekBytes)
        var plaintext: Data
        do {
            plaintext = try AES.GCM.open(sealedBox, using: dek, authenticating: Self.payloadV2AAD)
        } catch {
            throw VaultError.corruptedFile
        }
        defer {
            plaintext.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 {
                    memset_s(base, ptr.count, 0, ptr.count)
                }
            }
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let envelope = try decoder.decode(VaultEnvelope.self, from: plaintext)
            return envelope.credentials
        } catch {
            throw VaultError.corruptedFile
        }
    }

    private func readVault(from sourceURL: URL, passwordBytes: [UInt8]) throws -> LoadedVaultState {
        let data: Data
        do {
            data = try Data(contentsOf: sourceURL)
        } catch {
            throw VaultError.corruptedFile
        }

        if let v2 = try Self.parseV2File(from: data) {
            let dekBytes = try unwrapDEK(
                slot: v2.masterSlot,
                keyInputBytes: passwordBytes,
                slotKind: "master",
                failureError: .invalidPassword
            )
            let credentials = try decryptV2Payload(
                nonceData: v2.payloadNonce,
                ciphertextAndTag: v2.payloadCiphertext,
                dekBytes: dekBytes
            )
            return LoadedVaultState(
                credentials: credentials,
                dekBytes: dekBytes,
                masterSlot: v2.masterSlot,
                recoverySlot: v2.recoverySlot
            )
        }

        let header = try Self.parseHeader(from: data)
        let bodyLength = data.count - VaultFileHeader.headerByteCount
        guard bodyLength >= 16 else {
            throw VaultError.corruptedFile
        }

        let headerData = data.prefix(VaultFileHeader.headerByteCount)
        let ciphertextAndTag = data.dropFirst(VaultFileHeader.headerByteCount)
        let ciphertext = ciphertextAndTag.dropLast(16)
        let tag = ciphertextAndTag.suffix(16)

        let key = try deriveKey(passwordBytes: passwordBytes, salt: header.salt, iterations: header.iterations)
        let gcmNonce: AES.GCM.Nonce
        do {
            gcmNonce = try AES.GCM.Nonce(data: header.nonce)
        } catch {
            throw VaultError.corruptedFile
        }

        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
        } catch {
            throw VaultError.corruptedFile
        }

        var plaintext: Data
        do {
            plaintext = try AES.GCM.open(sealedBox, using: key, authenticating: headerData)
        } catch CryptoKitError.authenticationFailure {
            throw VaultError.invalidPassword
        } catch {
            throw VaultError.corruptedFile
        }
        defer { zeroizeData(&plaintext) }

        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let envelope = try decoder.decode(VaultEnvelope.self, from: plaintext)
            return LoadedVaultState(credentials: envelope.credentials, dekBytes: nil, masterSlot: nil, recoverySlot: nil)
        } catch {
            throw VaultError.corruptedFile
        }
    }

    @discardableResult
    private func writeLockedVaultV2(
        credentials: [String: SessionCredentials],
        passwordBytes: [UInt8],
        dekBytes: [UInt8],
        recoverySlot: WrappedKeySlot?,
        iterations: UInt32
    ) throws -> WrappedKeySlot {
        let masterSlot = try wrapDEK(
            dekBytes: dekBytes,
            keyInputBytes: passwordBytes,
            slotKind: "master",
            iterations: iterations
        )
        try writeLockedVaultV2(
            credentials: credentials,
            dekBytes: dekBytes,
            masterSlot: masterSlot,
            recoverySlot: recoverySlot
        )
        return masterSlot
    }

    private func writeLockedVaultV2(
        credentials: [String: SessionCredentials],
        dekBytes: [UInt8],
        masterSlot: WrappedKeySlot,
        recoverySlot: WrappedKeySlot?
    ) throws {
        guard dekBytes.count == 32 else {
            throw VaultError.cryptoFailure
        }
        let dirURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dirURL.path)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var plaintext = try encoder.encode(VaultEnvelope(version: 2, credentials: credentials))
        defer {
            plaintext.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 {
                    memset_s(base, ptr.count, 0, ptr.count)
                }
            }
        }

        let payloadNonce = AES.GCM.Nonce()
        let payloadNonceData = Data(payloadNonce)
        guard payloadNonceData.count == 12 else {
            throw VaultError.cryptoFailure
        }
        let dek = SymmetricKey(data: dekBytes)
        let sealedPayload = try AES.GCM.seal(plaintext, using: dek, nonce: payloadNonce, authenticating: Self.payloadV2AAD)
        var payloadCiphertext = Data(capacity: sealedPayload.ciphertext.count + sealedPayload.tag.count)
        payloadCiphertext.append(sealedPayload.ciphertext)
        payloadCiphertext.append(sealedPayload.tag)

        let v2File = VaultV2File(
            version: 2,
            masterSlot: masterSlot,
            recoverySlot: recoverySlot,
            payloadNonce: payloadNonceData,
            payloadCiphertext: payloadCiphertext
        )
        let jsonData = try encoder.encode(v2File)
        var fileData = Data(capacity: VaultFileHeader.v2MagicBytes.count + jsonData.count)
        fileData.append(contentsOf: VaultFileHeader.v2MagicBytes)
        fileData.append(jsonData)

        try SafeJSONBackup.writePrivateFileAtomically(data: fileData, to: fileURL, excludeFromBackup: true)
    }

    private func archiveExistingVaultLocked() throws -> URL {
        try FileManager.default.createDirectory(
            at: backupDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupDirectoryURL.path)
        SafeJSONBackup.excludeFromBackup(backupDirectoryURL)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        var candidateURL = backupDirectoryURL.appendingPathComponent("vault-\(stamp).bin.bak", isDirectory: false)
        if FileManager.default.fileExists(atPath: candidateURL.path) {
            let shortID = String(UUID().uuidString.prefix(6)).lowercased()
            candidateURL = backupDirectoryURL.appendingPathComponent("vault-\(stamp)-\(shortID).bin.bak", isDirectory: false)
        }
        try FileManager.default.copyItem(at: fileURL, to: candidateURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: candidateURL.path)
        return candidateURL
    }

    private func deriveKey(passwordBytes: [UInt8], salt: Data, iterations: UInt32) throws -> SymmetricKey {
        var derived = [UInt8](repeating: 0, count: 32)
        defer { zeroizeBytes(&derived) }
        let status: Int32 = salt.withUnsafeBytes { saltPtr in
            passwordBytes.withUnsafeBytes { pwdPtr in
                let pwdBase = pwdPtr.bindMemory(to: Int8.self).baseAddress
                let saltBase = saltPtr.bindMemory(to: UInt8.self).baseAddress
                return CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwdBase,
                    passwordBytes.count,
                    saltBase,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations,
                    &derived,
                    derived.count
                )
            }
        }
        guard status == kCCSuccess else {
            throw VaultError.cryptoFailure
        }
        return SymmetricKey(data: derived)
    }

    private static func parseV2File(from data: Data) throws -> VaultV2File? {
        guard data.count >= 4 else { return nil }
        guard Array(data[0 ..< 4]) == VaultFileHeader.v2MagicBytes else {
            return nil
        }
        let jsonData = data.dropFirst(4)
        do {
            let v2 = try JSONDecoder().decode(VaultV2File.self, from: jsonData)
            guard v2.version == 2 else {
                throw VaultError.corruptedFile
            }
            return v2
        } catch {
            throw VaultError.corruptedFile
        }
    }

    private static func parseHeader(from data: Data) throws -> VaultFileHeader {
        guard data.count >= VaultFileHeader.headerByteCount else {
            throw VaultFileHeaderError.corrupted
        }
        let magic = Array(data[0 ..< 4])
        guard magic == VaultFileHeader.magicBytes else {
            throw VaultError.corruptedFile
        }
        let version = (UInt16(data[4]) << 8) | UInt16(data[5])
        guard version == VaultFileHeader.currentVersion else {
            throw VaultError.corruptedFile
        }
        let iterations = (UInt32(data[6]) << 24)
            | (UInt32(data[7]) << 16)
            | (UInt32(data[8]) << 8)
            | UInt32(data[9])
        guard iterations > 0, iterations <= VaultFileHeader.maxAllowedIterations else {
            throw VaultError.corruptedFile
        }
        let salt = Data(data[10 ..< 42])
        let nonce = Data(data[42 ..< 54])
        return VaultFileHeader(version: version, iterations: iterations, salt: salt, nonce: nonce)
    }

    private enum VaultFileHeaderError {
        static let corrupted = VaultError.corruptedFile
    }
}
