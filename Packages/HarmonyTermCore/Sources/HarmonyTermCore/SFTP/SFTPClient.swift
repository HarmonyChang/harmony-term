import Darwin
import Foundation

public struct SFTPLaunchConfiguration: Sendable, Equatable {
    public let executablePath: String
    public let arguments: [String]
    public let environment: [String: String]
    public let workingDirectory: String?

    public init(
        executablePath: String = "/usr/libexec/sftp-server",
        arguments: [String] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        workingDirectory: String? = nil
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
    }

    public init(launchSpec: SSHLaunchSpec) {
        self.executablePath = launchSpec.executable
        self.arguments = launchSpec.arguments
        var envDict: [String: String] = [:]
        for entry in launchSpec.environment {
            if let eq = entry.firstIndex(of: "=") {
                let key = String(entry[..<eq])
                let val = String(entry[entry.index(after: eq)...])
                envDict[key] = val
            }
        }
        self.environment = envDict
        self.workingDirectory = launchSpec.workingDirectory
    }
}

private struct SFTPRawPacket: Sendable {
    let typeRaw: UInt8
    let payload: Data
}

public final class SFTPClient: @unchecked Sendable {
    public static let defaultChunkSize = 32_768
    public static let defaultMaxInFlight = 64

    private var configuration: SFTPLaunchConfiguration
    private let stateLock = NSLock()
    private let writeQueue = DispatchQueue(label: "com.harmonyterm.sftp.write")
    private let readQueue = DispatchQueue(label: "com.harmonyterm.sftp.read")

    private var process: Process?
    private var stdinWriteHandle: FileHandle?
    private var stdoutReadHandle: FileHandle?
    private var stderrReadHandle: FileHandle?
    private var stderrBuffer = Data()

    private var nextRequestIDValue: UInt32 = 1
    private var initContinuation: CheckedContinuation<SFTPRawPacket, Error>?
    private var pendingRequests: [UInt32: CheckedContinuation<SFTPRawPacket, Error>] = [:]
    private var connecting = false
    private var connected = false
    private var closed = false
    private var connectionGeneration: UInt64 = 0
    private var serverExtensions: [String: String] = [:]

    public init(configuration: SFTPLaunchConfiguration) {
        self.configuration = configuration
    }

    deinit {
        terminateImmediately()
    }

    public var isConnected: Bool {
        stateLock.withLock { connected && !closed }
    }

    public var extensions: [String: String] {
        stateLock.withLock { serverExtensions }
    }

    public func updateConfiguration(_ newConfiguration: SFTPLaunchConfiguration) {
        stateLock.withLock {
            self.configuration = newConfiguration
        }
    }

    public func connect() async throws {
        let (currentConfig, myGeneration): (SFTPLaunchConfiguration, UInt64) = try stateLock.withLock {
            if connected || connecting {
                throw SFTPError.alreadyConnected
            }
            connecting = true
            connectionGeneration &+= 1
            return (configuration, connectionGeneration)
        }
        var didCompleteConnect = false
        defer {
            if !didCompleteConnect {
                stateLock.withLock {
                    if connectionGeneration == myGeneration {
                        connecting = false
                    }
                }
            }
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: currentConfig.executablePath)
        proc.arguments = currentConfig.arguments
        proc.environment = currentConfig.environment
        if let workingDirectory = currentConfig.workingDirectory {
            proc.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
        }

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        do {
            try proc.run()
        } catch {
            throw SFTPError.localIO("无法启动 SFTP 进程：\(error.localizedDescription)")
        }

        // Close unused child pipe ends in parent so EOF propagates cleanly.
        try? stdinPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        let stdinWrite = stdinPipe.fileHandleForWriting
        let stdoutRead = stdoutPipe.fileHandleForReading
        let stderrRead = stderrPipe.fileHandleForReading
        _ = Darwin.fcntl(stdinWrite.fileDescriptor, F_SETNOSIGPIPE, 1)

        let installed: Bool = stateLock.withLock {
            guard connectionGeneration == myGeneration, connecting else {
                return false
            }
            self.process = proc
            self.stdinWriteHandle = stdinWrite
            self.stdoutReadHandle = stdoutRead
            self.stderrReadHandle = stderrRead
            self.stderrBuffer = Data()
            self.closed = false
            self.connected = false
            self.serverExtensions = [:]
            return true
        }
        if !installed {
            try? stdinWrite.close()
            try? stdoutRead.close()
            try? stderrRead.close()
            if proc.isRunning {
                proc.terminate()
            }
            throw SFTPError.connectionClosed("")
        }

        stderrRead.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self?.appendStderr(chunk, expectedGeneration: myGeneration)
        }

        startReadLoop(stdoutRead: stdoutRead, generation: myGeneration)

        var initPayload = SFTPBufferWriter(capacity: 4)
        initPayload.writeUInt32(3)
        let initFrame = SFTPBufferWriter.frame(type: .`init`, payload: initPayload.data)

        let versionPacket: SFTPRawPacket
        do {
            versionPacket = try await withCheckedThrowingContinuation { continuation in
                let shouldWrite: Bool = stateLock.withLock {
                    if closed || connectionGeneration != myGeneration {
                        return false
                    }
                    initContinuation = continuation
                    return true
                }
                if !shouldWrite {
                    continuation.resume(throwing: SFTPError.connectionClosed(stderrText()))
                    return
                }
                writeFrame(initFrame, via: stdinWrite, onFailure: { [weak self] error in
                    self?.failAllPending(with: error, expectedGeneration: myGeneration)
                })
            }
        } catch {
            terminateImmediately(expectedGeneration: myGeneration)
            throw error
        }

        guard versionPacket.typeRaw == SFTPPacketType.version.rawValue else {
            terminateImmediately(expectedGeneration: myGeneration)
            throw SFTPError.protocolViolation("Expected SSH_FXP_VERSION, got packet type \(versionPacket.typeRaw)")
        }

        let parsedExtensions: [String: String]
        do {
            var reader = SFTPBufferReader(data: versionPacket.payload)
            let serverVersion = try reader.readUInt32()
            guard serverVersion >= 3 else {
                throw SFTPError.unsupportedVersion(serverVersion)
            }

            var extMap: [String: String] = [:]
            while reader.remainingBytes > 0 {
                let name = try reader.readString()
                let value = try reader.readString()
                extMap[name] = value
            }
            parsedExtensions = extMap
        } catch {
            terminateImmediately(expectedGeneration: myGeneration)
            throw error
        }

        let finalized: Bool = stateLock.withLock {
            guard connectionGeneration == myGeneration, !closed else {
                return false
            }
            self.serverExtensions = parsedExtensions
            self.connected = true
            self.connecting = false
            return true
        }
        guard finalized else {
            throw SFTPError.connectionClosed(stderrText())
        }
        didCompleteConnect = true
    }

    public func close() async {
        terminateImmediately()
    }

    public func closeImmediately() {
        terminateImmediately()
    }

    // MARK: - Path & Metadata Operations

    public func realPath(_ path: String = ".") async throws -> String {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString(path)
        let packet = try await sendRequest(id: reqID, type: .realpath, payload: writer.data)
        let entries = try parseNamePacket(packet)
        guard let first = entries.first else {
            throw SFTPError.protocolViolation("Empty SSH_FXP_NAME response for realpath")
        }
        return first.name
    }

    public func stat(_ path: String) async throws -> SFTPFileAttributes {
        try await statRequest(type: .stat, path: path)
    }

    public func lstat(_ path: String) async throws -> SFTPFileAttributes {
        try await statRequest(type: .lstat, path: path)
    }

    public func readLink(_ path: String) async throws -> String {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString(path)
        let packet = try await sendRequest(id: reqID, type: .readlink, payload: writer.data)
        let entries = try parseNamePacket(packet)
        guard let first = entries.first else {
            throw SFTPError.protocolViolation("Empty SSH_FXP_NAME response for readlink")
        }
        return first.name
    }

    public func listDirectory(_ path: String, resolveSymlinkTargets: Bool = true) async throws -> [SFTPDirectoryEntry] {
        let normalizedDir = SFTPPath.normalized(path)
        let handle = try await openDirectory(normalizedDir)
        var rawItems: [(name: String, longName: String, attrs: SFTPFileAttributes)] = []

        do {
            while true {
                try Task.checkCancellation()
                var writer = SFTPBufferWriter()
                let reqID = allocateRequestID()
                writer.writeUInt32(reqID)
                writer.writeData(handle)
                let packet = try await sendRequest(id: reqID, type: .readdir, payload: writer.data)

                if packet.typeRaw == SFTPPacketType.status.rawValue {
                    let status = try parseStatusPacket(packet)
                    if status.code == .eof {
                        break
                    }
                    throw SFTPError.status(code: status.code, message: status.message, languageTag: status.language)
                }

                let entries = try parseNamePacket(packet)
                if entries.isEmpty {
                    break
                }
                for item in entries where SFTPPath.isSafeSingleComponent(item.name) {
                    rawItems.append(item)
                }
            }
            try await closeHandle(handle)
        } catch {
            try? await closeHandle(handle)
            throw error
        }

        var symlinkResolutions: [Int: (target: String?, targetIsDir: Bool)] = [:]
        if resolveSymlinkTargets {
            let symlinkIndices = rawItems.enumerated().compactMap { idx, item in
                item.attrs.isSymlink ? idx : nil
            }
            if !symlinkIndices.isEmpty {
                let maxConcurrent = 16
                symlinkResolutions = await withTaskGroup(of: (Int, String?, Bool).self) { group in
                    var nextIndex = 0
                    var inFlight = 0
                    var resolved: [Int: (String?, Bool)] = [:]
                    while nextIndex < symlinkIndices.count || inFlight > 0 {
                        while inFlight < maxConcurrent && nextIndex < symlinkIndices.count {
                            let idx = symlinkIndices[nextIndex]
                            let fullPath = SFTPPath.joining(normalizedDir, name: rawItems[idx].name)
                            nextIndex += 1
                            inFlight += 1
                            group.addTask {
                                let target = try? await self.readLink(fullPath)
                                let isDir = (try? await self.stat(fullPath).isDirectory) ?? false
                                return (idx, target, isDir)
                            }
                        }
                        if inFlight > 0, let item = await group.next() {
                            resolved[item.0] = (item.1, item.2)
                            inFlight -= 1
                        }
                    }
                    return resolved
                }
            }
        }

        var result: [SFTPDirectoryEntry] = []
        result.reserveCapacity(rawItems.count)
        for (idx, item) in rawItems.enumerated() {
            let fullPath = SFTPPath.joining(normalizedDir, name: item.name)
            let linkInfo = symlinkResolutions[idx]
            result.append(
                SFTPDirectoryEntry(
                    name: item.name,
                    path: fullPath,
                    longName: item.longName,
                    attributes: item.attrs,
                    symlinkTarget: linkInfo?.target,
                    symlinkTargetIsDirectory: linkInfo?.targetIsDir ?? false
                )
            )
        }
        return result
    }

    public func makeDirectory(_ path: String, permissions: UInt32 = 0o755) async throws {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString(path)
        let attrs = SFTPFileAttributes(permissions: permissions)
        attrs.encode(to: &writer)
        let packet = try await sendRequest(id: reqID, type: .mkdir, payload: writer.data)
        try expectOKStatus(packet)
    }

    public func rename(from oldPath: String, to newPath: String, usePOSIXExtension: Bool = true) async throws {
        if usePOSIXExtension, extensions["posix-rename@openssh.com"] != nil {
            var extWriter = SFTPBufferWriter()
            let extReqID = allocateRequestID()
            extWriter.writeUInt32(extReqID)
            extWriter.writeString("posix-rename@openssh.com")
            extWriter.writeString(oldPath)
            extWriter.writeString(newPath)
            let extPacket = try await sendRequest(id: extReqID, type: .extended, payload: extWriter.data)
            if extPacket.typeRaw == SFTPPacketType.status.rawValue {
                let status = try parseStatusPacket(extPacket)
                if status.code == .ok {
                    return
                }
                if status.code != .opUnsupported {
                    throw SFTPError.status(code: status.code, message: status.message, languageTag: status.language)
                }
            }
        }

        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString(oldPath)
        writer.writeString(newPath)
        let packet = try await sendRequest(id: reqID, type: .rename, payload: writer.data)
        try expectOKStatus(packet)
    }

    public func removeFile(_ path: String) async throws {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString(path)
        let packet = try await sendRequest(id: reqID, type: .remove, payload: writer.data)
        try expectOKStatus(packet)
    }

    public func removeDirectory(_ path: String) async throws {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString(path)
        let packet = try await sendRequest(id: reqID, type: .rmdir, payload: writer.data)
        try expectOKStatus(packet)
    }

    public func removeRecursively(_ path: String) async throws {
        let normalized = SFTPPath.normalized(path)
        // Crucial symlink safety: lstat first; symlinks are unlinked directly, never traversed.
        let attrs = try await lstat(normalized)
        if attrs.isSymlink || !attrs.isDirectory {
            try await removeFile(normalized)
            return
        }

        let children = try await listDirectory(normalized, resolveSymlinkTargets: false)
        let requiredPrefix = normalized == "/" ? "/" : normalized + "/"
        for child in children {
            try Task.checkCancellation()
            guard child.path.hasPrefix(requiredPrefix) else {
                throw SFTPError.protocolViolation("检测到异常远端条目路径，已中止删除：\(child.path)")
            }
            if child.attributes.isSymlink || !child.attributes.isDirectory {
                try await removeFile(child.path)
            } else {
                try await removeRecursively(child.path)
            }
        }
        try await removeDirectory(normalized)
    }

    public func setPermissions(_ mode: UInt32, at path: String) async throws {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString(path)
        let attrs = SFTPFileAttributes(permissions: mode & 0o7777)
        attrs.encode(to: &writer)
        let packet = try await sendRequest(id: reqID, type: .setstat, payload: writer.data)
        try expectOKStatus(packet)
    }

    public func statVFS(_ path: String) async throws -> SFTPStatVFS? {
        guard extensions["statvfs@openssh.com"] != nil else {
            return nil
        }
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString("statvfs@openssh.com")
        writer.writeString(path)
        let packet = try await sendRequest(id: reqID, type: .extended, payload: writer.data)
        if packet.typeRaw == SFTPPacketType.status.rawValue {
            let status = try parseStatusPacket(packet)
            if status.code == .opUnsupported {
                return nil
            }
            throw SFTPError.status(code: status.code, message: status.message, languageTag: status.language)
        }
        guard packet.typeRaw == SFTPPacketType.extendedReply.rawValue else {
            throw SFTPError.protocolViolation("Unexpected reply packet type \(packet.typeRaw) for statvfs")
        }
        var reader = SFTPBufferReader(data: packet.payload)
        _ = try reader.readUInt32() // request ID
        return SFTPStatVFS(
            blockSize: try reader.readUInt64(),
            fragmentSize: try reader.readUInt64(),
            totalBlocks: try reader.readUInt64(),
            freeBlocks: try reader.readUInt64(),
            availableBlocks: try reader.readUInt64(),
            totalFiles: try reader.readUInt64(),
            freeFiles: try reader.readUInt64(),
            availableFiles: try reader.readUInt64(),
            filesystemID: try reader.readUInt64(),
            flags: try reader.readUInt64(),
            maxFilenameLength: try reader.readUInt64()
        )
    }

    // MARK: - Small File & Pipelined File Transfers

    public func readSmallFile(_ path: String, maxBytes: Int = RemoteTextCodec.maxEditableBytes) async throws -> Data {
        let handle = try await openFile(path, flags: [.read])
        do {
            let attrs = try? await fstatHandle(handle)
            if let reportedSize = attrs?.size, reportedSize > UInt64(maxBytes) {
                throw SFTPError.fileTooLarge(actual: reportedSize, limit: maxBytes)
            }

            if let exactSize = attrs?.size, exactSize > UInt64(Self.defaultChunkSize * 2) {
                let totalCount = Int(exactSize)
                let chunks = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                    var nextOffset = 0
                    var inFlight = 0
                    var pieces: [(Int, Data)] = []
                    while nextOffset < totalCount || inFlight > 0 {
                        while inFlight < Self.defaultMaxInFlight && nextOffset < totalCount {
                            try Task.checkCancellation()
                            let start = nextOffset
                            let requestLen = min(Self.defaultChunkSize, totalCount - start)
                            nextOffset += requestLen
                            inFlight += 1

                            group.addTask {
                                var part = Data()
                                part.reserveCapacity(requestLen)
                                var cursor = start
                                var remaining = requestLen
                                while remaining > 0 {
                                    try Task.checkCancellation()
                                    guard let slice = try await self.readChunk(handle: handle, offset: UInt64(cursor), length: UInt32(remaining)),
                                          !slice.isEmpty else {
                                        break
                                    }
                                    part.append(slice)
                                    cursor += slice.count
                                    remaining -= min(remaining, slice.count)
                                }
                                return (start, part)
                            }
                        }

                        if inFlight > 0, let item = try await group.next() {
                            pieces.append(item)
                            inFlight -= 1
                        }
                    }
                    return pieces
                }

                try await closeHandle(handle)
                var result = Data(count: totalCount)
                var maxWrittenEnd = 0
                result.withUnsafeMutableBytes { rawDest in
                    guard let base = rawDest.baseAddress else { return }
                    for (offset, chunk) in chunks where !chunk.isEmpty {
                        let copyLen = min(chunk.count, totalCount - offset)
                        if copyLen > 0 {
                            _ = chunk.withUnsafeBytes { rawSrc in
                                memcpy(base.advanced(by: offset), rawSrc.baseAddress!, copyLen)
                            }
                            maxWrittenEnd = max(maxWrittenEnd, offset + copyLen)
                        }
                    }
                }
                if maxWrittenEnd < totalCount {
                    result.removeSubrange(maxWrittenEnd..<totalCount)
                }
                return result
            }

            var collected = Data()
            var offset: UInt64 = 0
            while true {
                try Task.checkCancellation()
                guard let chunk = try await readChunk(handle: handle, offset: offset, length: UInt32(Self.defaultChunkSize)) else {
                    break
                }
                if collected.count + chunk.count > maxBytes {
                    throw SFTPError.fileTooLarge(actual: UInt64(collected.count + chunk.count), limit: maxBytes)
                }
                collected.append(chunk)
                offset += UInt64(chunk.count)
            }
            try await closeHandle(handle)
            return collected
        } catch {
            try? await closeHandle(handle)
            throw error
        }
    }

    public static func partPath(for remotePath: String) -> String {
        let normalized = SFTPPath.normalized(remotePath)
        let parent = SFTPPath.parent(of: normalized)
        let name = SFTPPath.lastComponent(of: normalized)
        return SFTPPath.joining(parent, name: ".\(name).ht-part")
    }

    public static func localPartURL(for localURL: URL) -> URL {
        let standardized = localURL.standardizedFileURL
        let parent = standardized.deletingLastPathComponent()
        let name = standardized.lastPathComponent
        return parent.appendingPathComponent(".\(name).ht-part", isDirectory: false)
    }

    /// 原子安全写回远端文件：普通文件写同目录隐藏临时文件 → fsetstat 还原权限 → posix-rename 原子覆盖；
    /// 若目标为符号链接或父目录不可写，则回退原地写并按需先保存 `.bak` 备份。
    public func writeFileSafely(
        data: Data,
        to path: String,
        permissions: UInt32? = nil,
        fallbackBackupData: Data? = nil
    ) async throws {
        let normalized = SFTPPath.normalized(path)
        let existingLStat = try? await lstat(normalized)

        if existingLStat?.isSymlink == true {
            // V10: 先无截断探测写权限，避免目标不可写时留下孤儿 .bak 文件。
            let probeHandle = try await openFile(normalized, flags: [.write])
            try? await closeHandle(probeHandle)
            let targetStat = try? await stat(normalized)
            let targetMode = (permissions ?? targetStat?.unixMode).map { $0 & 0o7777 }
            if let backup = fallbackBackupData, !backup.isEmpty {
                try? await writeInPlace(data: backup, to: normalized + ".bak", permissions: targetMode)
            }
            try await writeInPlace(data: data, to: normalized, permissions: targetMode)
            return
        }

        if existingLStat != nil {
            // V10: 已存在的目标先无截断探测 O_WRONLY 可写性：防止同属主 0444 只读文件被 rename 静默绕过，也防止跨属主不可写回退时遗留孤儿 .bak。
            let probeHandle = try await openFile(normalized, flags: [.write])
            try? await closeHandle(probeHandle)
        }

        let effectiveMode = (permissions ?? existingLStat?.unixMode).map { $0 & 0o7777 }
        let parent = SFTPPath.parent(of: normalized)
        let name = SFTPPath.lastComponent(of: normalized)
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        let tempPath = SFTPPath.joining(parent, name: ".\(name).ht-tmp-\(suffix)")

        do {
            let ownershipPreserved = try await writeDataAtomicallyToTemp(
                data: data,
                tempPath: tempPath,
                permissions: effectiveMode,
                expectedOwner: existingLStat.flatMap { stat in
                    guard let uid = stat.uid, let gid = stat.gid else { return nil }
                    return (uid, gid)
                }
            )
            if !ownershipPreserved, existingLStat != nil {
                // 非 root 编辑他人所有但当前用户可写的文件时，rename 会改变属主/属组，回退原地写入以保留原属主与 inode。
                try? await removeFile(tempPath)
                if let backup = fallbackBackupData, !backup.isEmpty {
                    try? await writeInPlace(data: backup, to: normalized + ".bak", permissions: effectiveMode)
                }
                try await writeInPlace(data: data, to: normalized, permissions: effectiveMode)
                return
            }
            try await rename(from: tempPath, to: normalized)
        } catch let sftpErr as SFTPError {
            try? await removeFile(tempPath)
            let nonPOSIXRenameOverwriteFailure: Bool = {
                if case .status(let code, _, _) = sftpErr,
                   code == .failure,
                   extensions["posix-rename@openssh.com"] == nil {
                    return true
                }
                return false
            }()
            if existingLStat != nil,
               case let .status(code, _, _) = sftpErr,
               (code == .permissionDenied || code == .opUnsupported || nonPOSIXRenameOverwriteFailure) {
                if let backup = fallbackBackupData, !backup.isEmpty {
                    try? await writeInPlace(data: backup, to: normalized + ".bak", permissions: effectiveMode)
                }
                try await writeInPlace(data: data, to: normalized, permissions: effectiveMode)
                return
            }
            throw sftpErr
        } catch {
            try? await removeFile(tempPath)
            throw error
        }
    }

    /// 写入临时文件并尽量还原权限与属主/属组；返回是否与目标原属主/属组一致。
    private func writeDataAtomicallyToTemp(
        data: Data,
        tempPath: String,
        permissions: UInt32?,
        expectedOwner: (uid: UInt32, gid: UInt32)? = nil
    ) async throws -> Bool {
        let maskedMode = permissions.map { $0 & 0o7777 }
        let handle = try await openFile(tempPath, flags: [.write, .creat, .trunc, .excl], permissions: maskedMode)
        do {
            try await writeAllChunks(data: data, handle: handle)
            var ownershipMatches = true
            if let expectedOwner,
               let tempStat = try? await fstatHandle(handle),
               let tempUID = tempStat.uid,
               let tempGID = tempStat.gid,
               (tempUID != expectedOwner.uid || tempGID != expectedOwner.gid) {
                try? await fsetstatHandle(
                    handle,
                    attributes: SFTPFileAttributes(
                        uid: expectedOwner.uid,
                        gid: expectedOwner.gid,
                        permissions: maskedMode
                    )
                )
                if let postStat = try? await fstatHandle(handle),
                   let postUID = postStat.uid,
                   let postGID = postStat.gid {
                    ownershipMatches = (postUID == expectedOwner.uid && postGID == expectedOwner.gid)
                } else {
                    ownershipMatches = false
                }
            } else if let maskedMode {
                try? await fsetstatHandle(handle, attributes: SFTPFileAttributes(permissions: maskedMode))
            }
            try await closeHandle(handle)
            return ownershipMatches
        } catch {
            try? await closeHandle(handle)
            throw error
        }
    }

    public func writeInPlace(data: Data, to path: String, permissions: UInt32? = nil) async throws {
        let maskedMode = permissions.map { $0 & 0o7777 }
        let handle = try await openFile(path, flags: [.write, .creat, .trunc], permissions: maskedMode)
        do {
            try await writeAllChunks(data: data, handle: handle)
            if let maskedMode {
                try? await fsetstatHandle(handle, attributes: SFTPFileAttributes(permissions: maskedMode))
            }
            try await closeHandle(handle)
        } catch {
            try? await closeHandle(handle)
            throw error
        }
    }

    private func writeAllChunks(data: Data, handle: Data) async throws {
        guard !data.isEmpty else { return }
        let chunkSize = Self.defaultChunkSize
        if data.count <= chunkSize * 2 {
            var offset = 0
            while offset < data.count {
                try Task.checkCancellation()
                let end = min(offset + chunkSize, data.count)
                let chunk = data.subdata(in: offset..<end)
                try await writeChunk(handle: handle, offset: UInt64(offset), data: chunk)
                offset = end
            }
        } else {
            try await withThrowingTaskGroup(of: Void.self) { group in
                var nextOffset = 0
                var inFlight = 0
                while nextOffset < data.count || inFlight > 0 {
                    while inFlight < Self.defaultMaxInFlight && nextOffset < data.count {
                        try Task.checkCancellation()
                        let offset = nextOffset
                        let end = min(offset + chunkSize, data.count)
                        let chunk = data.subdata(in: offset..<end)
                        nextOffset = end
                        inFlight += 1

                        group.addTask {
                            try await self.writeChunk(handle: handle, offset: UInt64(offset), data: chunk)
                        }
                    }
                    if inFlight > 0 {
                        try await group.next()
                        inFlight -= 1
                    }
                }
            }
        }
    }

    public func downloadFile(
        remotePath: String,
        to localURL: URL,
        resumeOffset: UInt64 = 0,
        usePartFile: Bool = true,
        chunkSize: Int = SFTPClient.defaultChunkSize,
        maxInFlight: Int = SFTPClient.defaultMaxInFlight,
        progress: (@Sendable (UInt64, UInt64) -> Void)? = nil
    ) async throws {
        let effectiveChunk = max(4096, chunkSize)
        let effectiveWindow = max(1, min(256, maxInFlight))
        let targetURL = localURL.standardizedFileURL
        let writeURL = usePartFile ? Self.localPartURL(for: targetURL) : targetURL

        let handle = try await openFile(remotePath, flags: [.read])
        var localFD: Int32 = -1
        do {
            let attrs = try await fstatHandle(handle)
            let parentDir = targetURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

            let openFlags: Int32 = resumeOffset > 0 ? (O_WRONLY | O_CREAT) : (O_WRONLY | O_CREAT | O_TRUNC)
            let initialMode = mode_t((attrs.unixMode ?? 0o644) & 0o777)
            localFD = Darwin.open(writeURL.path, openFlags, initialMode == 0 ? mode_t(0o644) : initialMode)
            guard localFD >= 0 else {
                let errText = String(cString: strerror(errno))
                throw SFTPError.localIO("无法打开本地文件写入：\(errText)")
            }

            let totalSize = attrs.size ?? 0
            if resumeOffset > 0, let knownSize = attrs.size, resumeOffset > knownSize {
                throw SFTPError.localIO("断点续传偏移（\(resumeOffset)）超出远端文件当前大小（\(knownSize)），请重新下载")
            }
            if resumeOffset > 0, totalSize > 0, resumeOffset == totalSize {
                if let mode = attrs.unixMode {
                    _ = Darwin.fchmod(localFD, mode_t(mode & 0o777))
                }
                Darwin.close(localFD)
                localFD = -1
                if let mtime = attrs.modificationTime {
                    try? FileManager.default.setAttributes(
                        [.modificationDate: Date(timeIntervalSince1970: TimeInterval(mtime))],
                        ofItemAtPath: writeURL.path
                    )
                }
                if usePartFile {
                    try finalizeLocalPartFile(partURL: writeURL, targetURL: targetURL)
                }
                try await closeHandle(handle)
                progress?(totalSize, totalSize)
                return
            }

            if let exactSize = attrs.size {
                if exactSize == resumeOffset {
                    if let mode = attrs.unixMode {
                        _ = Darwin.fchmod(localFD, mode_t(mode & 0o777))
                    }
                    Darwin.close(localFD)
                    localFD = -1
                    if let mtime = attrs.modificationTime {
                        try? FileManager.default.setAttributes(
                            [.modificationDate: Date(timeIntervalSince1970: TimeInterval(mtime))],
                            ofItemAtPath: writeURL.path
                        )
                    }
                    if usePartFile {
                        try finalizeLocalPartFile(partURL: writeURL, targetURL: targetURL)
                    }
                    try await closeHandle(handle)
                    progress?(exactSize, exactSize)
                    return
                }
                let fd = localFD
                let tracker = TransferProgressTracker(initialCompleted: resumeOffset, total: exactSize, callback: progress)
                tracker.notifyInitial()

                var nextOffset = resumeOffset
                try await withThrowingTaskGroup(of: Void.self) { group in
                    var inFlight = 0
                    while nextOffset < exactSize || inFlight > 0 {
                        while inFlight < effectiveWindow && nextOffset < exactSize {
                            try Task.checkCancellation()
                            let offset = nextOffset
                            let len = UInt32(min(UInt64(effectiveChunk), exactSize - offset))
                            nextOffset += UInt64(len)
                            inFlight += 1

                            group.addTask {
                                try await self.downloadExactRange(
                                    handle: handle,
                                    localFD: fd,
                                    startOffset: offset,
                                    length: len,
                                    tracker: tracker
                                )
                            }
                        }

                        if inFlight > 0 {
                            try await group.next()
                            inFlight -= 1
                        }
                    }
                }

                let expectedWritten = exactSize - resumeOffset
                guard tracker.writtenDelta == expectedWritten else {
                    throw SFTPError.localIO("下载字节校验失败（预期 \(expectedWritten) 字节，实际写入 \(tracker.writtenDelta) 字节）")
                }
                if let postAttrs = try? await fstatHandle(handle),
                   let postSize = postAttrs.size,
                   postSize < exactSize {
                    throw SFTPError.localIO("远端文件在下载期间被截断（初始 \(exactSize) 字节，当前 \(postSize) 字节）")
                }
            } else {
                // Unknown size fallback: sequential stream until EOF.
                var offset = resumeOffset
                while true {
                    try Task.checkCancellation()
                    guard let chunk = try await readChunk(handle: handle, offset: offset, length: UInt32(effectiveChunk)) else {
                        break
                    }
                    try writeLocalFD(localFD, data: chunk, offset: offset)
                    offset += UInt64(chunk.count)
                    progress?(offset, offset)
                }
            }

            if let mode = attrs.unixMode {
                _ = Darwin.fchmod(localFD, mode_t(mode & 0o777))
            }
            Darwin.close(localFD)
            localFD = -1
            if let mtime = attrs.modificationTime {
                try? FileManager.default.setAttributes(
                    [.modificationDate: Date(timeIntervalSince1970: TimeInterval(mtime))],
                    ofItemAtPath: writeURL.path
                )
            }
            try await closeHandle(handle)
            if usePartFile {
                try finalizeLocalPartFile(partURL: writeURL, targetURL: targetURL)
            }
        } catch {
            if localFD >= 0 {
                Darwin.close(localFD)
            }
            try? await closeHandle(handle)
            if usePartFile && isExplicitCancellation(error) {
                try? FileManager.default.removeItem(at: writeURL)
            }
            throw error
        }
    }

    public func uploadFile(
        localURL: URL,
        to remotePath: String,
        resumeOffset: UInt64 = 0,
        usePartFile: Bool = true,
        chunkSize: Int = SFTPClient.defaultChunkSize,
        maxInFlight: Int = SFTPClient.defaultMaxInFlight,
        progress: (@Sendable (UInt64, UInt64) -> Void)? = nil
    ) async throws {
        let effectiveChunk = max(4096, chunkSize)
        let effectiveWindow = max(1, min(256, maxInFlight))
        let normalizedRemote = SFTPPath.normalized(remotePath)
        // 目标是符号链接时，不使用临时文件覆盖替换，改为穿透写入以保留符号链接本身。
        let targetIsSymlink: Bool
        if usePartFile {
            targetIsSymlink = (try? await lstat(normalizedRemote))?.isSymlink == true
        } else {
            targetIsSymlink = false
        }
        let effectiveUsePartFile = usePartFile && !targetIsSymlink
        let writePath = effectiveUsePartFile ? Self.partPath(for: normalizedRemote) : normalizedRemote

        var localFD = Darwin.open(localURL.path, O_RDONLY)
        guard localFD >= 0 else {
            let errText = String(cString: strerror(errno))
            throw SFTPError.localIO("无法打开本地文件读取：\(errText)")
        }
        defer {
            if localFD >= 0 {
                Darwin.close(localFD)
                localFD = -1
            }
        }

        var st = Darwin.stat()
        guard Darwin.fstat(localFD, &st) == 0 else {
            let errText = String(cString: strerror(errno))
            throw SFTPError.localIO("读取本地文件大小失败：\(errText)")
        }

        let totalSize = UInt64(max(0, st.st_size))
        let permissions = UInt32(st.st_mode & 0o7777)
        let effectivePermissions: UInt32 = (permissions & 0o777) == 0 ? 0o644 : permissions
        let atime = UInt32(clamping: max(0, st.st_atimespec.tv_sec))
        let mtime = UInt32(clamping: max(0, st.st_mtimespec.tv_sec))

        let flags: SFTPOpenFlags = resumeOffset > 0 ? [.write, .creat] : [.write, .creat, .trunc]
        var handle: Data?
        let fd = localFD
        do {
            let openedHandle = try await openFile(writePath, flags: flags, permissions: effectivePermissions)
            handle = openedHandle

            if resumeOffset >= totalSize {
                try? await fsetstatHandle(
                    openedHandle,
                    attributes: SFTPFileAttributes(permissions: effectivePermissions, accessTime: atime, modificationTime: mtime)
                )
                try await closeHandle(openedHandle)
                handle = nil
                if effectiveUsePartFile {
                    try await finalizeRemotePartFile(partPath: writePath, targetPath: normalizedRemote)
                }
                progress?(totalSize, totalSize)
                return
            }

            let tracker = TransferProgressTracker(initialCompleted: resumeOffset, total: totalSize, callback: progress)
            tracker.notifyInitial()

            var nextOffset = resumeOffset
            try await withThrowingTaskGroup(of: Void.self) { group in
                var inFlight = 0
                while nextOffset < totalSize || inFlight > 0 {
                    while inFlight < effectiveWindow && nextOffset < totalSize {
                        try Task.checkCancellation()
                        let offset = nextOffset
                        let readCount = Int(min(UInt64(effectiveChunk), totalSize - offset))
                        let chunk = try readLocalFD(fd, count: readCount, offset: offset)
                        guard !chunk.isEmpty else {
                            throw SFTPError.localIO("本地文件在上传期间发生截断或大小变化（偏移 \(offset) 处提前结束）")
                        }
                        nextOffset += UInt64(chunk.count)
                        inFlight += 1

                        group.addTask {
                            try await self.writeChunk(handle: openedHandle, offset: offset, data: chunk)
                            tracker.advance(by: UInt64(chunk.count))
                        }
                    }

                    if inFlight > 0 {
                        try await group.next()
                        inFlight -= 1
                    }
                }
            }

            try? await fsetstatHandle(
                openedHandle,
                attributes: SFTPFileAttributes(permissions: effectivePermissions, accessTime: atime, modificationTime: mtime)
            )
            try await closeHandle(openedHandle)
            handle = nil
            if effectiveUsePartFile {
                try await finalizeRemotePartFile(partPath: writePath, targetPath: normalizedRemote)
            }
        } catch {
            if let openedHandle = handle {
                try? await closeHandle(openedHandle)
            }
            if effectiveUsePartFile && isExplicitCancellation(error) {
                try? await removeFile(writePath)
            }
            throw error
        }
    }

    private func finalizeRemotePartFile(partPath: String, targetPath: String) async throws {
        do {
            try await rename(from: partPath, to: targetPath)
        } catch let sftpErr as SFTPError {
            if case .status(let code, _, _) = sftpErr,
               code == .failure,
               extensions["posix-rename@openssh.com"] == nil,
               let existing = try? await lstat(targetPath),
               !existing.isDirectory {
                // 不支持 posix-rename 时采用 3 步安全替换（旧目标先改名备份，新文件改名失败则回滚旧目标），避免先删后改导致数据丢失。
                let parent = SFTPPath.parent(of: targetPath)
                let name = SFTPPath.lastComponent(of: targetPath)
                let suffix = String(UUID().uuidString.prefix(8)).lowercased()
                let oldBackupPath = SFTPPath.joining(parent, name: ".\(name).ht-old-\(suffix)")
                try await rename(from: targetPath, to: oldBackupPath, usePOSIXExtension: false)
                do {
                    try await rename(from: partPath, to: targetPath, usePOSIXExtension: false)
                } catch {
                    try? await rename(from: oldBackupPath, to: targetPath, usePOSIXExtension: false)
                    throw error
                }
                try? await removeFile(oldBackupPath)
                return
            }
            throw sftpErr
        }
    }

    private func isExplicitCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let sftpErr = error as? SFTPError, case .cancelled = sftpErr {
            return true
        }
        return false
    }

    private func finalizeLocalPartFile(partURL: URL, targetURL: URL) throws {
        if Darwin.rename(partURL.path, targetURL.path) == 0 {
            return
        }
        let errText = String(cString: strerror(errno))
        throw SFTPError.localIO("完成下载重命名临时文件失败：\(errText)")
    }

    // MARK: - Low-Level Handle & Request Helpers

    private func statRequest(type: SFTPPacketType, path: String) async throws -> SFTPFileAttributes {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString(path)
        let packet = try await sendRequest(id: reqID, type: type, payload: writer.data)
        return try parseAttrsPacket(packet)
    }

    private func fstatHandle(_ handle: Data) async throws -> SFTPFileAttributes {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeData(handle)
        let packet = try await sendRequest(id: reqID, type: .fstat, payload: writer.data)
        return try parseAttrsPacket(packet)
    }

    private func fsetstatHandle(_ handle: Data, attributes: SFTPFileAttributes) async throws {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeData(handle)
        attributes.encode(to: &writer)
        let packet = try await sendRequest(id: reqID, type: .fsetstat, payload: writer.data)
        try expectOKStatus(packet)
    }

    private func openDirectory(_ path: String) async throws -> Data {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString(path)
        let packet = try await sendRequest(id: reqID, type: .opendir, payload: writer.data)
        return try parseHandlePacket(packet)
    }

    private func openFile(_ path: String, flags: SFTPOpenFlags, permissions: UInt32? = nil) async throws -> Data {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeString(path)
        writer.writeUInt32(flags.rawValue)
        let attrs = SFTPFileAttributes(permissions: permissions)
        attrs.encode(to: &writer)
        let packet = try await sendRequest(id: reqID, type: .open, payload: writer.data)
        return try parseHandlePacket(packet)
    }

    private func closeHandle(_ handle: Data) async throws {
        var writer = SFTPBufferWriter()
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeData(handle)
        let packet = try await sendRequest(id: reqID, type: .close, payload: writer.data)
        try expectOKStatus(packet)
    }

    private func readChunk(handle: Data, offset: UInt64, length: UInt32) async throws -> Data? {
        var writer = SFTPBufferWriter(capacity: 32)
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeData(handle)
        writer.writeUInt64(offset)
        writer.writeUInt32(length)
        let packet = try await sendRequest(id: reqID, type: .read, payload: writer.data)
        if packet.typeRaw == SFTPPacketType.status.rawValue {
            let status = try parseStatusPacket(packet)
            if status.code == .eof {
                return nil
            }
            throw SFTPError.status(code: status.code, message: status.message, languageTag: status.language)
        }
        guard packet.typeRaw == SFTPPacketType.data.rawValue else {
            throw SFTPError.protocolViolation("Expected SSH_FXP_DATA, got \(packet.typeRaw)")
        }
        var reader = SFTPBufferReader(data: packet.payload)
        _ = try reader.readUInt32()
        return try reader.readData()
    }

    private func downloadExactRange(
        handle: Data,
        localFD: Int32,
        startOffset: UInt64,
        length: UInt32,
        tracker: TransferProgressTracker
    ) async throws {
        var currentOffset = startOffset
        var remaining = length
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try await readChunk(handle: handle, offset: currentOffset, length: remaining),
                  !chunk.isEmpty else {
                throw SFTPError.localIO("远端文件在下载期间提前结束（偏移 \(currentOffset) 处预期剩余 \(remaining) 字节）")
            }
            try writeLocalFD(localFD, data: chunk, offset: currentOffset)
            tracker.advance(by: UInt64(chunk.count))
            currentOffset += UInt64(chunk.count)
            remaining -= UInt32(min(UInt64(remaining), UInt64(chunk.count)))
        }
    }

    private func writeChunk(handle: Data, offset: UInt64, data: Data) async throws {
        var writer = SFTPBufferWriter(capacity: 32 + data.count)
        let reqID = allocateRequestID()
        writer.writeUInt32(reqID)
        writer.writeData(handle)
        writer.writeUInt64(offset)
        writer.writeData(data)
        let packet = try await sendRequest(id: reqID, type: .write, payload: writer.data)
        try expectOKStatus(packet)
    }

    private func writeLocalFD(_ fd: Int32, data: Data, offset: UInt64) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < data.count {
                let n = Darwin.pwrite(fd, base.advanced(by: written), data.count - written, off_t(offset) + off_t(written))
                if n < 0 {
                    if errno == EINTR { continue }
                    let errText = String(cString: strerror(errno))
                    throw SFTPError.localIO("写入本地文件失败：\(errText)")
                }
                written += n
            }
        }
    }

    private func readLocalFD(_ fd: Int32, count: Int, offset: UInt64) throws -> Data {
        var buffer = Data(count: count)
        var totalRead = 0
        try buffer.withUnsafeMutableBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            while totalRead < count {
                let n = Darwin.pread(fd, base.advanced(by: totalRead), count - totalRead, off_t(offset) + off_t(totalRead))
                if n < 0 {
                    if errno == EINTR { continue }
                    let errText = String(cString: strerror(errno))
                    throw SFTPError.localIO("读取本地文件失败：\(errText)")
                }
                if n == 0 {
                    break
                }
                totalRead += n
            }
        }
        if totalRead < count {
            buffer.removeSubrange(totalRead..<count)
        }
        return buffer
    }

    // MARK: - Packet Framing & Dispatch

    private func allocateRequestID() -> UInt32 {
        stateLock.withLock {
            let current = nextRequestIDValue
            nextRequestIDValue &+= 1
            if nextRequestIDValue == 0 { nextRequestIDValue = 1 }
            return current
        }
    }

    private func sendRequest(id: UInt32, type: SFTPPacketType, payload: Data) async throws -> SFTPRawPacket {
        let frame = SFTPBufferWriter.frame(type: type, payload: payload)
        return try await withCheckedThrowingContinuation { continuation in
            let writeTarget: FileHandle? = stateLock.withLock {
                guard !closed, let handle = stdinWriteHandle else {
                    return nil
                }
                pendingRequests[id] = continuation
                return handle
            }

            guard let handle = writeTarget else {
                continuation.resume(throwing: SFTPError.notConnected)
                return
            }

            writeFrame(frame, via: handle) { [weak self] error in
                self?.failPendingRequest(id: id, error: error)
            }
        }
    }

    private func writeFrame(_ frame: Data, via handle: FileHandle, onFailure: @escaping @Sendable (Error) -> Void) {
        writeQueue.async { [weak self] in
            guard let self else { return }
            let stillActive = self.stateLock.withLock { !self.closed && self.stdinWriteHandle === handle }
            guard stillActive else {
                onFailure(SFTPError.connectionClosed(""))
                return
            }
            let fd = handle.fileDescriptor
            guard fd >= 0 else {
                onFailure(SFTPError.connectionClosed("Invalid stdin descriptor"))
                return
            }
            let writeError = frame.withUnsafeBytes { rawBuffer -> Error? in
                guard let base = rawBuffer.baseAddress else { return nil }
                var sent = 0
                while sent < frame.count {
                    let n = Darwin.write(fd, base.advanced(by: sent), frame.count - sent)
                    if n < 0 {
                        if errno == EINTR { continue }
                        let errText = String(cString: strerror(errno))
                        return SFTPError.connectionClosed(errText)
                    }
                    if n == 0 {
                        return SFTPError.connectionClosed("EOF on stdin")
                    }
                    sent += n
                }
                return nil
            }

            if let writeError {
                onFailure(writeError)
            }
        }
    }

    private func startReadLoop(stdoutRead: FileHandle, generation: UInt64) {
        readQueue.async { [weak self] in
            defer {
                try? stdoutRead.close()
            }
            let fd = stdoutRead.fileDescriptor
            while let self {
                guard let lengthBytes = self.readExact(fd: fd, count: 4) else {
                    self.failAllPending(with: SFTPError.connectionClosed(self.stderrText()), expectedGeneration: generation)
                    return
                }
                var lengthReader = SFTPBufferReader(data: lengthBytes)
                guard let packetLength = try? lengthReader.readUInt32(),
                      packetLength >= 1,
                      packetLength <= 16 * 1024 * 1024 else {
                    self.failAllPending(with: SFTPError.protocolViolation("Invalid packet length"), expectedGeneration: generation)
                    return
                }

                guard let body = self.readExact(fd: fd, count: Int(packetLength)) else {
                    self.failAllPending(with: SFTPError.connectionClosed(self.stderrText()), expectedGeneration: generation)
                    return
                }

                let typeRaw = body[body.startIndex]
                let payload = Data(body.dropFirst())
                let packet = SFTPRawPacket(typeRaw: typeRaw, payload: payload)
                self.dispatchPacket(packet, expectedGeneration: generation)
            }
        }
    }

    private func readExact(fd: Int32, count: Int) -> Data? {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        var received = 0
        let ok = data.withUnsafeMutableBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return false }
            while received < count {
                let n = Darwin.read(fd, base.advanced(by: received), count - received)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 {
                    return false
                }
                received += n
            }
            return true
        }
        return ok ? data : nil
    }

    private func dispatchPacket(_ packet: SFTPRawPacket, expectedGeneration: UInt64) {
        if packet.typeRaw == SFTPPacketType.version.rawValue {
            let continuation: CheckedContinuation<SFTPRawPacket, Error>? = stateLock.withLock {
                guard connectionGeneration == expectedGeneration else { return nil }
                let cont = initContinuation
                initContinuation = nil
                return cont
            }
            continuation?.resume(returning: packet)
            return
        }

        var reader = SFTPBufferReader(data: packet.payload)
        guard let reqID = try? reader.readUInt32() else {
            return
        }

        let continuation: CheckedContinuation<SFTPRawPacket, Error>? = stateLock.withLock {
            guard connectionGeneration == expectedGeneration else { return nil }
            return pendingRequests.removeValue(forKey: reqID)
        }
        continuation?.resume(returning: packet)
    }

    private func failPendingRequest(id: UInt32, error: Error) {
        let continuation: CheckedContinuation<SFTPRawPacket, Error>? = stateLock.withLock {
            pendingRequests.removeValue(forKey: id)
        }
        continuation?.resume(throwing: error)
    }

    private func failAllPending(with error: Error, expectedGeneration: UInt64? = nil) {
        let (initCont, pending) = stateLock.withLock { () -> (CheckedContinuation<SFTPRawPacket, Error>?, [CheckedContinuation<SFTPRawPacket, Error>]) in
            if let expectedGeneration, expectedGeneration != connectionGeneration {
                return (nil, [])
            }
            let ic = initContinuation
            initContinuation = nil
            let vals = Array(pendingRequests.values)
            pendingRequests.removeAll()
            connected = false
            return (ic, vals)
        }
        initCont?.resume(throwing: error)
        for cont in pending {
            cont.resume(throwing: error)
        }
    }

    private func appendStderr(_ chunk: Data, expectedGeneration: UInt64) {
        stateLock.withLock {
            guard connectionGeneration == expectedGeneration else { return }
            stderrBuffer.append(chunk)
            if stderrBuffer.count > 8192 {
                stderrBuffer.removeFirst(stderrBuffer.count - 8192)
            }
        }
    }

    private func stderrText() -> String {
        stateLock.withLock {
            String(decoding: stderrBuffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func terminateImmediately(expectedGeneration: UInt64? = nil) {
        let resources = stateLock.withLock { () -> (Bool, Process?, FileHandle?, FileHandle?, FileHandle?, CheckedContinuation<SFTPRawPacket, Error>?, [CheckedContinuation<SFTPRawPacket, Error>]) in
            if let expectedGeneration, expectedGeneration != connectionGeneration {
                return (false, nil, nil, nil, nil, nil, [])
            }
            connectionGeneration &+= 1
            let proc = process
            let inH = stdinWriteHandle
            let outH = stdoutReadHandle
            let errH = stderrReadHandle
            let ic = initContinuation
            let pending = Array(pendingRequests.values)

            process = nil
            stdinWriteHandle = nil
            stdoutReadHandle = nil
            stderrReadHandle = nil
            initContinuation = nil
            pendingRequests.removeAll()
            connecting = false
            connected = false
            closed = true
            return (true, proc, inH, outH, errH, ic, pending)
        }
        guard resources.0 else { return }

        resources.4?.readabilityHandler = nil
        // 将 stdinWriteHandle 关闭串行派发到 writeQueue，彻底消除与 writeFrame 并发 close/write 的 FD 复用竞态（D7）。
        if let inH = resources.2 {
            writeQueue.async {
                try? inH.close()
            }
        }
        if let proc = resources.1, proc.isRunning {
            proc.terminate()
            let pid = proc.processIdentifier
            if pid > 0 {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                    if proc.isRunning {
                        _ = Darwin.kill(pid, SIGKILL)
                    }
                }
            }
        }
        // stdoutRead (resources.3) is owned and closed by startReadLoop's defer once EOF/exit occurs.
        try? resources.4?.close()

        let err = SFTPError.connectionClosed("")
        resources.5?.resume(throwing: err)
        for cont in resources.6 {
            cont.resume(throwing: err)
        }
    }

    // MARK: - Packet Decoders

    private func parseStatusPacket(_ packet: SFTPRawPacket) throws -> (code: SFTPStatusCode, message: String, language: String) {
        guard packet.typeRaw == SFTPPacketType.status.rawValue else {
            throw SFTPError.protocolViolation("Expected SSH_FXP_STATUS, got \(packet.typeRaw)")
        }
        var reader = SFTPBufferReader(data: packet.payload)
        _ = try reader.readUInt32() // request ID
        let code = SFTPStatusCode(rawStatus: try reader.readUInt32())
        let message = (try? reader.readString()) ?? ""
        let language = (try? reader.readString()) ?? ""
        return (code, message, language)
    }

    private func expectOKStatus(_ packet: SFTPRawPacket) throws {
        let status = try parseStatusPacket(packet)
        guard status.code == .ok else {
            throw SFTPError.status(code: status.code, message: status.message, languageTag: status.language)
        }
    }

    private func parseHandlePacket(_ packet: SFTPRawPacket) throws -> Data {
        if packet.typeRaw == SFTPPacketType.status.rawValue {
            let status = try parseStatusPacket(packet)
            throw SFTPError.status(code: status.code, message: status.message, languageTag: status.language)
        }
        guard packet.typeRaw == SFTPPacketType.handle.rawValue else {
            throw SFTPError.protocolViolation("Expected SSH_FXP_HANDLE, got \(packet.typeRaw)")
        }
        var reader = SFTPBufferReader(data: packet.payload)
        _ = try reader.readUInt32()
        return try reader.readData()
    }

    private func parseAttrsPacket(_ packet: SFTPRawPacket) throws -> SFTPFileAttributes {
        if packet.typeRaw == SFTPPacketType.status.rawValue {
            let status = try parseStatusPacket(packet)
            throw SFTPError.status(code: status.code, message: status.message, languageTag: status.language)
        }
        guard packet.typeRaw == SFTPPacketType.attrs.rawValue else {
            throw SFTPError.protocolViolation("Expected SSH_FXP_ATTRS, got \(packet.typeRaw)")
        }
        var reader = SFTPBufferReader(data: packet.payload)
        _ = try reader.readUInt32()
        return try SFTPFileAttributes.decode(from: &reader)
    }

    private func parseNamePacket(_ packet: SFTPRawPacket) throws -> [(name: String, longName: String, attrs: SFTPFileAttributes)] {
        if packet.typeRaw == SFTPPacketType.status.rawValue {
            let status = try parseStatusPacket(packet)
            throw SFTPError.status(code: status.code, message: status.message, languageTag: status.language)
        }
        guard packet.typeRaw == SFTPPacketType.name.rawValue else {
            throw SFTPError.protocolViolation("Expected SSH_FXP_NAME, got \(packet.typeRaw)")
        }
        var reader = SFTPBufferReader(data: packet.payload)
        _ = try reader.readUInt32()
        let count = try reader.readUInt32()
        var results: [(String, String, SFTPFileAttributes)] = []
        results.reserveCapacity(Int(min(count, 4096)))
        for _ in 0..<count {
            let name = try reader.readString()
            let longName = try reader.readString()
            let attrs = try SFTPFileAttributes.decode(from: &reader)
            results.append((name, longName, attrs))
        }
        return results
    }
}

private final class TransferProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var completed: UInt64
    private var deltaWritten: UInt64 = 0
    private let total: UInt64
    private let callback: (@Sendable (UInt64, UInt64) -> Void)?

    init(initialCompleted: UInt64, total: UInt64, callback: (@Sendable (UInt64, UInt64) -> Void)?) {
        self.completed = initialCompleted
        self.total = total
        self.callback = callback
    }

    var writtenDelta: UInt64 {
        lock.withLock { deltaWritten }
    }

    func notifyInitial() {
        let initial = lock.withLock { completed }
        callback?(initial, total)
    }

    func advance(by delta: UInt64) {
        let snapshot = lock.withLock { () -> UInt64 in
            completed += delta
            deltaWritten += delta
            return completed
        }
        callback?(min(snapshot, total), total)
    }
}
