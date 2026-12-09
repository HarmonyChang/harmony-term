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
        case .corruptedFile:
            return "保险库文件损坏或格式不兼容"
        case .cryptoFailure:
            return "加密或密钥派生失败"
        }
    }
}

/// 保险库文件头元信息（便于测试验证文件结构）。
public struct VaultFileHeader: Equatable, Sendable {
    public static let magicBytes: [UInt8] = Array("HTV1".utf8)
    public static let currentVersion: UInt16 = 1
    public static let defaultIterations: UInt32 = 600_000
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
        let sealedBox = try AES.GCM.seal(Data(masterPasswordBytes), using: symmetricKey)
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
            if var bytes = keyBytes {
                bytes.withUnsafeMutableBytes { ptr in
                    if let base = ptr.baseAddress, ptr.count > 0 {
                        memset_s(base, ptr.count, 0, ptr.count)
                    }
                }
                keyBytes = nil
            }
            combinedCiphertext = nil
        }
    }

    fileprivate func open() throws -> [UInt8] {
        try lock.withLock {
            guard let keyBytes, let combinedCiphertext else {
                throw VaultError.locked
            }
            let key = SymmetricKey(data: keyBytes)
            let box = try AES.GCM.SealedBox(combined: combinedCiphertext)
            let plainData = try AES.GCM.open(box, using: key)
            return Array(plainData)
        }
    }
}

/// 主密码加密的凭据保险库（PBKDF2-SHA256 + AES-GCM）。
public final class CredentialVault: @unchecked Sendable {
    private struct VaultEnvelope: Codable {
        var version: Int
        var credentials: [String: SessionCredentials]
    }

    public let fileURL: URL
    public let iterations: UInt32

    private let lockObject = NSLock()
    private var unlockedFlag = false
    private var masterPasswordBytes: [UInt8]?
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
        zeroizeMasterPassword()
    }

    public var vaultExists: Bool {
        FileManager.default.fileExists(atPath: fileURL.path)
    }

    public var isUnlocked: Bool {
        lockObject.withLock { unlockedFlag }
    }

    /// 首次设置主密码（创建空保险库并保持解锁状态）。
    public func setupMasterPassword(_ password: String) throws {
        guard !password.isEmpty else {
            throw VaultError.emptyPassword
        }
        try lockObject.withLock {
            let passwordBytes = Array(password.utf8)
            let emptyMap: [String: SessionCredentials] = [:]
            try writeLockedVault(credentials: emptyMap, passwordBytes: passwordBytes, iterations: iterations)
            zeroizeMasterPasswordLocked()
            masterPasswordBytes = passwordBytes
            cachedCredentials = emptyMap
            unlockedFlag = true
        }
    }

    /// 使用主密码解锁现有保险库。
    public func unlock(masterPassword: String) throws {
        guard !masterPassword.isEmpty else {
            throw VaultError.emptyPassword
        }
        try lockObject.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw VaultError.notInitialized
            }
            let passwordBytes = Array(masterPassword.utf8)
            let loaded = try readVault(passwordBytes: passwordBytes)
            zeroizeMasterPasswordLocked()
            masterPasswordBytes = passwordBytes
            cachedCredentials = loaded
            unlockedFlag = true
        }
    }

    /// 锁定保险库并清零内存中的敏感缓冲。
    public func lock() {
        lockObject.withLock {
            unlockedFlag = false
            cachedCredentials.removeAll(keepingCapacity: false)
            zeroizeMasterPasswordLocked()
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
        defer {
            decryptedBytes.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 {
                    memset_s(base, ptr.count, 0, ptr.count)
                }
            }
        }
        guard !decryptedBytes.isEmpty else {
            throw VaultError.emptyPassword
        }
        try lockObject.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw VaultError.notInitialized
            }
            let loaded = try readVault(passwordBytes: decryptedBytes)
            zeroizeMasterPasswordLocked()
            masterPasswordBytes = Array(decryptedBytes)
            cachedCredentials = loaded
            unlockedFlag = true
        }
    }

    /// 修改主密码（验证旧密码后用全新 salt / nonce 重新加密全部凭据）。
    public func changeMasterPassword(current: String, new: String) throws {
        guard !current.isEmpty, !new.isEmpty else {
            throw VaultError.emptyPassword
        }
        try lockObject.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw VaultError.notInitialized
            }
            let currentBytes = Array(current.utf8)
            let loaded = try readVault(passwordBytes: currentBytes)
            let newBytes = Array(new.utf8)
            try writeLockedVault(credentials: loaded, passwordBytes: newBytes, iterations: iterations)
            zeroizeMasterPasswordLocked()
            masterPasswordBytes = newBytes
            cachedCredentials = loaded
            unlockedFlag = true
        }
    }

    /// 重置保险库（先锁定再删除 vault.bin，保留会话配置）。
    public func resetVault() throws {
        try lockObject.withLock {
            unlockedFlag = false
            cachedCredentials.removeAll(keepingCapacity: false)
            zeroizeMasterPasswordLocked()
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }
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

    /// 写入或清除指定会话的凭据（每次写入都会生成全新 salt 与 nonce）。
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
            try writeLockedVault(credentials: next, passwordBytes: passwordBytes, iterations: iterations)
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
            try writeLockedVault(credentials: next, passwordBytes: passwordBytes, iterations: iterations)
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

    /// 读取文件头信息（无需解锁，用于格式校验与测试）。
    public func readHeader() throws -> VaultFileHeader {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw VaultError.notInitialized
        }
        let data = try Data(contentsOf: fileURL)
        return try Self.parseHeader(from: data)
    }

    // MARK: - 内部实现

    private func zeroizeMasterPassword() {
        lockObject.withLock {
            zeroizeMasterPasswordLocked()
        }
    }

    private func zeroizeMasterPasswordLocked() {
        if var bytes = masterPasswordBytes {
            bytes.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress, ptr.count > 0 {
                    memset_s(base, ptr.count, 0, ptr.count)
                }
            }
            masterPasswordBytes = nil
        }
    }

    private func readVault(passwordBytes: [UInt8]) throws -> [String: SessionCredentials] {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw VaultError.corruptedFile
        }
        let header = try Self.parseHeader(from: data)
        let bodyLength = data.count - VaultFileHeader.headerByteCount
        // 至少包含 16 字节 GCM authentication tag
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

        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(sealedBox, using: key, authenticating: headerData)
        } catch CryptoKitError.authenticationFailure {
            throw VaultError.invalidPassword
        } catch {
            throw VaultError.corruptedFile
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

    private func writeLockedVault(
        credentials: [String: SessionCredentials],
        passwordBytes: [UInt8],
        iterations: UInt32
    ) throws {
        let dirURL = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dirURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        var saltBytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, saltBytes.count, &saltBytes) == errSecSuccess else {
            throw VaultError.cryptoFailure
        }
        let salt = Data(saltBytes)
        let nonce = AES.GCM.Nonce()
        let nonceData = Data(nonce)
        guard nonceData.count == 12 else {
            throw VaultError.cryptoFailure
        }

        var headerData = Data(capacity: VaultFileHeader.headerByteCount)
        headerData.append(contentsOf: VaultFileHeader.magicBytes)
        var versionBE = VaultFileHeader.currentVersion.bigEndian
        withUnsafeBytes(of: &versionBE) { headerData.append(contentsOf: $0) }
        var iterBE = iterations.bigEndian
        withUnsafeBytes(of: &iterBE) { headerData.append(contentsOf: $0) }
        headerData.append(salt)
        headerData.append(nonceData)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let plaintext = try encoder.encode(VaultEnvelope(version: 1, credentials: credentials))

        let key = try deriveKey(passwordBytes: passwordBytes, salt: salt, iterations: iterations)
        let sealedBox = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: headerData)

        var fileData = Data(capacity: headerData.count + sealedBox.ciphertext.count + sealedBox.tag.count)
        fileData.append(headerData)
        fileData.append(sealedBox.ciphertext)
        fileData.append(sealedBox.tag)

        try fileData.write(to: fileURL, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    private func deriveKey(passwordBytes: [UInt8], salt: Data, iterations: UInt32) throws -> SymmetricKey {
        var derived = [UInt8](repeating: 0, count: 32)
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
        let key = SymmetricKey(data: derived)
        derived.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress, ptr.count > 0 {
                memset_s(base, ptr.count, 0, ptr.count)
            }
        }
        return key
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
        guard iterations > 0 else {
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
