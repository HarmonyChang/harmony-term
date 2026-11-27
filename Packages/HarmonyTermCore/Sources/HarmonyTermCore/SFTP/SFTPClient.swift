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
    private var connected = false
    private var closed = false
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
        let (already, currentConfig) = stateLock.withLock { (connected, configuration) }
        if already {
            throw SFTPError.alreadyConnected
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

        stateLock.withLock {
            self.process = proc
            self.stdinWriteHandle = stdinWrite
            self.stdoutReadHandle = stdoutRead
            self.stderrReadHandle = stderrRead
            self.stderrBuffer = Data()
            self.closed = false
            self.connected = false
            self.serverExtensions = [:]
        }

        stderrRead.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            self?.appendStderr(chunk)
        }

        startReadLoop(stdoutRead: stdoutRead)

        var initPayload = SFTPBufferWriter(capacity: 4)
        initPayload.writeUInt32(3)
        let initFrame = SFTPBufferWriter.frame(type: .`init`, payload: initPayload.data)

        let versionPacket: SFTPRawPacket
        do {
            versionPacket = try await withCheckedThrowingContinuation { continuation in
                let shouldWrite: Bool = stateLock.withLock {
                    if closed {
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
                    self?.failAllPending(with: error)
                })
            }
        } catch {
            await close()
            throw error
        }

        guard versionPacket.typeRaw == SFTPPacketType.version.rawValue else {
            await close()
            throw SFTPError.protocolViolation("Expected SSH_FXP_VERSION, got packet type \(versionPacket.typeRaw)")
        }

        var reader = SFTPBufferReader(data: versionPacket.payload)
        let serverVersion = try reader.readUInt32()
        guard serverVersion >= 3 else {
            await close()
            throw SFTPError.unsupportedVersion(serverVersion)
        }

        var parsedExtensions: [String: String] = [:]
        while reader.remainingBytes > 0 {
            let name = try reader.readString()
            let value = try reader.readString()
            parsedExtensions[name] = value
        }

        stateLock.withLock {
            self.serverExtensions = parsedExtensions
            self.connected = true
        }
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

        var result: [SFTPDirectoryEntry] = []
        result.reserveCapacity(rawItems.count)
        for item in rawItems {
            let fullPath = SFTPPath.joining(normalizedDir, name: item.name)
            var symlinkTarget: String?
            var targetIsDir = false
            if resolveSymlinkTargets, item.attrs.isSymlink {
                symlinkTarget = try? await readLink(fullPath)
                if let targetAttrs = try? await stat(fullPath) {
                    targetIsDir = targetAttrs.isDirectory
                }
            }
            result.append(
                SFTPDirectoryEntry(
                    name: item.name,
                    path: fullPath,
                    longName: item.longName,
                    attributes: item.attrs,
                    symlinkTarget: symlinkTarget,
                    symlinkTargetIsDirectory: targetIsDir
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

    public func writeInPlace(data: Data, to path: String, permissions: UInt32? = nil) async throws {
        let maskedMode = permissions.map { $0 & 0o7777 }
        let handle = try await openFile(path, flags: [.write, .creat, .trunc], permissions: maskedMode)
        do {
            if !data.isEmpty {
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
            try await closeHandle(handle)
            if let maskedMode {
                try? await setPermissions(maskedMode, at: path)
            }
        } catch {
            try? await closeHandle(handle)
            throw error
        }
    }

    public func downloadFile(
        remotePath: String,
        to localURL: URL,
        resumeOffset: UInt64 = 0,
        chunkSize: Int = SFTPClient.defaultChunkSize,
        maxInFlight: Int = SFTPClient.defaultMaxInFlight,
        progress: (@Sendable (UInt64, UInt64) -> Void)? = nil
    ) async throws {
        let effectiveChunk = max(4096, chunkSize)
        let effectiveWindow = max(1, min(256, maxInFlight))

        let handle = try await openFile(remotePath, flags: [.read])
        var localFD: Int32 = -1
        do {
            let attrs = try await fstatHandle(handle)
            let parentDir = localURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

            let openFlags: Int32 = resumeOffset > 0 ? (O_WRONLY | O_CREAT) : (O_WRONLY | O_CREAT | O_TRUNC)
            localFD = Darwin.open(localURL.path, openFlags, mode_t(0o644))
            guard localFD >= 0 else {
                let errText = String(cString: strerror(errno))
                throw SFTPError.localIO("无法打开本地文件写入：\(errText)")
            }

            let totalSize = attrs.size ?? 0
            if resumeOffset > 0, totalSize > 0, resumeOffset >= totalSize {
                Darwin.close(localFD)
                localFD = -1
                try await closeHandle(handle)
                progress?(totalSize, totalSize)
                return
            }

            if let exactSize = attrs.size {
                if exactSize == resumeOffset {
                    Darwin.close(localFD)
                    localFD = -1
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

            Darwin.close(localFD)
            localFD = -1
            try await closeHandle(handle)
        } catch {
            if localFD >= 0 {
                Darwin.close(localFD)
            }
            try? await closeHandle(handle)
            throw error
        }
    }

    public func uploadFile(
        localURL: URL,
        to remotePath: String,
        resumeOffset: UInt64 = 0,
        chunkSize: Int = SFTPClient.defaultChunkSize,
        maxInFlight: Int = SFTPClient.defaultMaxInFlight,
        progress: (@Sendable (UInt64, UInt64) -> Void)? = nil
    ) async throws {
        let effectiveChunk = max(4096, chunkSize)
        let effectiveWindow = max(1, min(256, maxInFlight))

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
        let permissions = UInt32(st.st_mode & 0o777)

        let flags: SFTPOpenFlags = resumeOffset > 0 ? [.write, .creat] : [.write, .creat, .trunc]
        var handle: Data?
        let fd = localFD
        do {
            let openedHandle = try await openFile(remotePath, flags: flags, permissions: permissions == 0 ? 0o644 : permissions)
            handle = openedHandle

            if resumeOffset >= totalSize {
                try await closeHandle(openedHandle)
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

            try await closeHandle(openedHandle)
        } catch {
            if let openedHandle = handle {
                try? await closeHandle(openedHandle)
            }
            throw error
        }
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
                break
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
        writeQueue.async {
            let fd = handle.fileDescriptor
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

    private func startReadLoop(stdoutRead: FileHandle) {
        readQueue.async { [weak self] in
            defer {
                try? stdoutRead.close()
            }
            let fd = stdoutRead.fileDescriptor
            while let self {
                guard let lengthBytes = self.readExact(fd: fd, count: 4) else {
                    self.failAllPending(with: SFTPError.connectionClosed(self.stderrText()))
                    return
                }
                var lengthReader = SFTPBufferReader(data: lengthBytes)
                guard let packetLength = try? lengthReader.readUInt32(),
                      packetLength >= 1,
                      packetLength <= 16 * 1024 * 1024 else {
                    self.failAllPending(with: SFTPError.protocolViolation("Invalid packet length"))
                    return
                }

                guard let body = self.readExact(fd: fd, count: Int(packetLength)) else {
                    self.failAllPending(with: SFTPError.connectionClosed(self.stderrText()))
                    return
                }

                let typeRaw = body[body.startIndex]
                let payload = Data(body.dropFirst())
                let packet = SFTPRawPacket(typeRaw: typeRaw, payload: payload)
                self.dispatchPacket(packet)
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

    private func dispatchPacket(_ packet: SFTPRawPacket) {
        if packet.typeRaw == SFTPPacketType.version.rawValue {
            let continuation: CheckedContinuation<SFTPRawPacket, Error>? = stateLock.withLock {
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
            pendingRequests.removeValue(forKey: reqID)
        }
        continuation?.resume(returning: packet)
    }

    private func failPendingRequest(id: UInt32, error: Error) {
        let continuation: CheckedContinuation<SFTPRawPacket, Error>? = stateLock.withLock {
            pendingRequests.removeValue(forKey: id)
        }
        continuation?.resume(throwing: error)
    }

    private func failAllPending(with error: Error) {
        let (initCont, pending) = stateLock.withLock { () -> (CheckedContinuation<SFTPRawPacket, Error>?, [CheckedContinuation<SFTPRawPacket, Error>]) in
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

    private func appendStderr(_ chunk: Data) {
        stateLock.withLock {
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

    private func terminateImmediately() {
        let resources = stateLock.withLock { () -> (Process?, FileHandle?, FileHandle?, FileHandle?, CheckedContinuation<SFTPRawPacket, Error>?, [CheckedContinuation<SFTPRawPacket, Error>]) in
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
            connected = false
            closed = true
            return (proc, inH, outH, errH, ic, pending)
        }

        resources.3?.readabilityHandler = nil
        try? resources.1?.close()
        if let proc = resources.0, proc.isRunning {
            proc.terminate()
        }
        // stdoutRead (resources.2) is owned and closed by startReadLoop's defer once EOF/exit occurs.
        try? resources.3?.close()

        let err = SFTPError.connectionClosed("")
        resources.4?.resume(throwing: err)
        for cont in resources.5 {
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
    private let total: UInt64
    private let callback: (@Sendable (UInt64, UInt64) -> Void)?

    init(initialCompleted: UInt64, total: UInt64, callback: (@Sendable (UInt64, UInt64) -> Void)?) {
        self.completed = initialCompleted
        self.total = total
        self.callback = callback
    }

    func notifyInitial() {
        callback?(completed, total)
    }

    func advance(by delta: UInt64) {
        guard let callback else { return }
        let snapshot = lock.withLock { () -> UInt64 in
            completed += delta
            return completed
        }
        callback(min(snapshot, total), total)
    }
}
