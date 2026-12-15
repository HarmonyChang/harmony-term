import Darwin
import Foundation

public enum TransferDirection: String, Sendable, Codable, Equatable {
    case upload
    case download

    public var displayTitle: String {
        switch self {
        case .upload: return "上传"
        case .download: return "下载"
        }
    }
}

public enum TransferConflictPolicy: String, Sendable, CaseIterable, Codable {
    case ask
    case overwrite
    case skip
    case resume
    case keepBoth

    public var displayName: String {
        switch self {
        case .ask: return "每次询问"
        case .overwrite: return "覆盖"
        case .skip: return "跳过"
        case .resume: return "断点续传"
        case .keepBoth: return "保留两者"
        }
    }
}

public enum TransferConflictAction: String, Sendable, Equatable {
    case overwrite
    case skip
    case resume
    case keepBoth

    public var displayName: String {
        switch self {
        case .overwrite: return "覆盖"
        case .skip: return "跳过"
        case .resume: return "断点续传"
        case .keepBoth: return "保留两者"
        }
    }
}

public enum TransferStatus: Sendable, Equatable {
    case queued
    case running
    case waitingConflict(localSize: UInt64?, remoteSize: UInt64?)
    case completed
    case failed(String)
    case cancelled
    case skipped

    public var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled, .skipped:
            return true
        case .queued, .running, .waitingConflict:
            return false
        }
    }

    public var isActive: Bool {
        !isTerminal
    }
}

public struct TransferItem: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let direction: TransferDirection
    public var localURL: URL
    public var remotePath: String
    public var totalBytes: UInt64
    public var transferredBytes: UInt64
    public var status: TransferStatus
    public var statusNote: String?
    public var conflictResolvedAction: TransferConflictAction?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        direction: TransferDirection,
        localURL: URL,
        remotePath: String,
        totalBytes: UInt64 = 0,
        transferredBytes: UInt64 = 0,
        status: TransferStatus = .queued,
        statusNote: String? = nil,
        conflictResolvedAction: TransferConflictAction? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.direction = direction
        self.localURL = localURL
        self.remotePath = remotePath
        self.totalBytes = totalBytes
        self.transferredBytes = transferredBytes
        self.status = status
        self.statusNote = statusNote
        self.conflictResolvedAction = conflictResolvedAction
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var displayName: String {
        localURL.lastPathComponent.isEmpty ? SFTPPath.lastComponent(of: remotePath) : localURL.lastPathComponent
    }

    public var fractionCompleted: Double {
        if case .completed = status {
            return 1.0
        }
        guard totalBytes > 0 else { return 0 }
        return min(1.0, Double(transferredBytes) / Double(totalBytes))
    }
}

public actor TransferEngine {
    public static let defaultMaxConcurrentTransfers = 2

    private let client: SFTPClient
    private let maxConcurrentTransfers: Int
    private var defaultConflictPolicy: TransferConflictPolicy
    private var sessionApplyAllAction: TransferConflictAction?

    private var items: [TransferItem] = []
    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var conflictWaiters: [UUID: CheckedContinuation<TransferConflictAction?, Never>] = [:]
    private var lastProgressNotifyAt: [UUID: Date] = [:]
    private var onChangeHandler: (@Sendable ([TransferItem]) -> Void)?

    public init(
        client: SFTPClient,
        maxConcurrentTransfers: Int = TransferEngine.defaultMaxConcurrentTransfers,
        defaultConflictPolicy: TransferConflictPolicy = .ask
    ) {
        self.client = client
        self.maxConcurrentTransfers = max(1, maxConcurrentTransfers)
        self.defaultConflictPolicy = defaultConflictPolicy
    }

    public func setOnChange(_ handler: (@Sendable ([TransferItem]) -> Void)?) {
        self.onChangeHandler = handler
        handler?(items)
    }

    public func setDefaultConflictPolicy(_ policy: TransferConflictPolicy) {
        self.defaultConflictPolicy = policy
        if policy == .ask {
            self.sessionApplyAllAction = nil
        }
    }

    public func itemsSnapshot() -> [TransferItem] {
        items
    }

    @discardableResult
    public func enqueueUpload(localURL: URL, toRemoteDirectory remoteDirectory: String) async throws -> [UUID] {
        var isDirObj: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: localURL.path, isDirectory: &isDirObj)
        guard exists else {
            throw SFTPError.localIO("本地路径不存在：\(localURL.path)")
        }

        let targetRoot = SFTPPath.joining(remoteDirectory, name: localURL.lastPathComponent)
        var enqueuedIDs: [UUID] = []

        if isSymbolicLinkLocal(localURL) {
            let skippedItem = TransferItem(
                direction: .upload,
                localURL: localURL,
                remotePath: targetRoot,
                status: .skipped,
                statusNote: "已跳过符号链接（防目录循环）"
            )
            items.append(skippedItem)
            notifyChange()
            return [skippedItem.id]
        }

        if !isDirObj.boolValue {
            let size = localFileSize(localURL) ?? 0
            let item = TransferItem(
                direction: .upload,
                localURL: localURL,
                remotePath: targetRoot,
                totalBytes: size
            )
            items.append(item)
            enqueuedIDs.append(item.id)
        } else {
            var visitedDirs = Set<String>()
            try await collectLocalDirectoryForUpload(
                localDir: localURL,
                remoteDir: targetRoot,
                visitedDirs: &visitedDirs,
                into: &enqueuedIDs
            )
        }

        notifyChange()
        scheduleNextTransfers()
        return enqueuedIDs
    }

    @discardableResult
    public func enqueueDownload(remoteEntry: SFTPDirectoryEntry, toLocalDirectory localDirectory: URL) async throws -> [UUID] {
        if remoteEntry.attributes.isSymlink {
            let targetLocal = (try? safeLocalTargetURL(name: remoteEntry.name, under: localDirectory))
                ?? localDirectory.appendingPathComponent(remoteEntry.name, isDirectory: false)
            let skippedItem = TransferItem(
                direction: .download,
                localURL: targetLocal,
                remotePath: remoteEntry.path,
                status: .skipped,
                statusNote: "已跳过符号链接（防目录循环）"
            )
            items.append(skippedItem)
            notifyChange()
            return [skippedItem.id]
        }

        let targetLocal = try safeLocalTargetURL(name: remoteEntry.name, under: localDirectory)
        var enqueuedIDs: [UUID] = []

        if !remoteEntry.attributes.isDirectory {
            let item = TransferItem(
                direction: .download,
                localURL: targetLocal,
                remotePath: remoteEntry.path,
                totalBytes: remoteEntry.fileSize
            )
            items.append(item)
            enqueuedIDs.append(item.id)
        } else {
            var visitedDirs = Set<String>()
            try await collectRemoteDirectoryForDownload(
                remoteDir: remoteEntry.path,
                localDir: targetLocal,
                visitedDirs: &visitedDirs,
                into: &enqueuedIDs
            )
        }

        notifyChange()
        scheduleNextTransfers()
        return enqueuedIDs
    }

    public func resolveConflict(itemID: UUID, action: TransferConflictAction, applyToAll: Bool) {
        if applyToAll {
            sessionApplyAllAction = action
        }

        if let cont = conflictWaiters.removeValue(forKey: itemID) {
            if let idx = items.firstIndex(where: { $0.id == itemID }) {
                items[idx].conflictResolvedAction = action
                items[idx].status = .running
                items[idx].updatedAt = Date()
            }
            cont.resume(returning: action)
        }

        if applyToAll {
            let waitingIDs = Array(conflictWaiters.keys)
            for otherID in waitingIDs {
                if let cont = conflictWaiters.removeValue(forKey: otherID) {
                    if let idx = items.firstIndex(where: { $0.id == otherID }) {
                        items[idx].conflictResolvedAction = action
                        items[idx].status = .running
                        items[idx].updatedAt = Date()
                    }
                    cont.resume(returning: action)
                }
            }
        }
        notifyChange()
    }

    public func cancel(id: UUID) {
        if let cont = conflictWaiters.removeValue(forKey: id) {
            cont.resume(returning: nil)
        }
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].status = .cancelled
            items[idx].updatedAt = Date()
            lastProgressNotifyAt.removeValue(forKey: id)
            notifyChange()
        }
        scheduleNextTransfers()
    }

    /// 取消全部排队中、传输中与冲突等待中的任务并释放所有 continuation（D6）。
    public func cancelAll(clearHandler: Bool = false) {
        let waiters = Array(conflictWaiters.values)
        conflictWaiters.removeAll()
        for cont in waiters {
            cont.resume(returning: nil)
        }
        let tasks = Array(activeTasks.values)
        activeTasks.removeAll()
        for task in tasks {
            task.cancel()
        }
        let now = Date()
        for idx in items.indices where items[idx].status.isActive {
            items[idx].status = .cancelled
            items[idx].updatedAt = now
        }
        lastProgressNotifyAt.removeAll()
        if clearHandler {
            onChangeHandler = nil
        } else {
            notifyChange()
        }
    }

    public func retry(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = .queued
        items[idx].transferredBytes = 0
        items[idx].conflictResolvedAction = nil
        items[idx].updatedAt = Date()
        notifyChange()
        scheduleNextTransfers()
    }

    public func clearFinished() {
        items.removeAll { $0.status.isTerminal }
        notifyChange()
    }

    public func waitUntilAllSettled() async {
        while items.contains(where: { $0.status.isActive }) {
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    // MARK: - Scheduling & Execution

    private func scheduleNextTransfers() {
        while activeTasks.count < maxConcurrentTransfers {
            guard let nextIndex = items.firstIndex(where: { $0.status == .queued }) else {
                break
            }
            let item = items[nextIndex]
            items[nextIndex].status = .running
            items[nextIndex].updatedAt = Date()

            let task = Task { [weak self] in
                guard let self else { return }
                await self.executeTransfer(itemID: item.id)
            }
            activeTasks[item.id] = task
        }
        notifyChange()
    }

    private func executeTransfer(itemID: UUID) async {
        defer {
            activeTasks.removeValue(forKey: itemID)
            scheduleNextTransfers()
        }

        guard let snapshot = items.first(where: { $0.id == itemID }) else { return }

        do {
            try Task.checkCancellation()

            switch snapshot.direction {
            case .upload:
                try await performUpload(item: snapshot)
            case .download:
                try await performDownload(item: snapshot)
            }
        } catch is CancellationError {
            updateStatus(id: itemID, status: .cancelled)
        } catch SFTPError.cancelled {
            updateStatus(id: itemID, status: .cancelled)
        } catch {
            if case .cancelled = items.first(where: { $0.id == itemID })?.status {
                return
            }
            updateStatus(id: itemID, status: .failed(error.localizedDescription))
        }
    }

    private func performUpload(item: TransferItem) async throws {
        var targetRemotePath = item.remotePath
        var resumeOffset: UInt64 = 0
        var usePartFile = true
        let localSize = localFileSize(item.localURL) ?? item.totalBytes

        let partRemotePath = SFTPClient.partPath(for: targetRemotePath)
        let existingPartAttrs = try? await client.stat(partRemotePath)
        let existingTargetAttrs = try? await client.stat(targetRemotePath)

        if let remoteAttrs = existingTargetAttrs {
            let action = try await resolveConflictAction(
                itemID: item.id,
                localSize: localSize,
                remoteSize: existingPartAttrs?.size ?? remoteAttrs.size
            )
            switch action {
            case .skip:
                updateStatus(id: item.id, status: .skipped)
                return
            case .overwrite:
                resumeOffset = 0
                usePartFile = true
            case .resume:
                if let pSize = existingPartAttrs?.size, pSize > 0, pSize < localSize {
                    resumeOffset = pSize
                    usePartFile = true
                } else if let rSize = remoteAttrs.size, rSize > 0, rSize < localSize {
                    resumeOffset = rSize
                    usePartFile = false
                } else if let rSize = remoteAttrs.size, rSize == localSize {
                    updateCompleted(id: item.id, totalBytes: localSize)
                    return
                } else {
                    resumeOffset = 0
                    usePartFile = true
                }
            case .keepBoth:
                targetRemotePath = try await uniqueRemotePath(for: targetRemotePath)
                updateRemotePath(id: item.id, remotePath: targetRemotePath)
                usePartFile = true
            }
        } else if let pSize = existingPartAttrs?.size, pSize > 0, pSize < localSize {
            resumeOffset = pSize
            usePartFile = true
        }

        try await client.uploadFile(
            localURL: item.localURL,
            to: targetRemotePath,
            resumeOffset: resumeOffset,
            usePartFile: usePartFile
        ) { [weak self] transferred, total in
            guard let self else { return }
            Task {
                await self.updateProgress(id: item.id, transferred: transferred, total: total)
            }
        }

        updateCompleted(id: item.id, totalBytes: localSize)
    }

    private func performDownload(item: TransferItem) async throws {
        var targetLocalURL = item.localURL
        var resumeOffset: UInt64 = 0
        var usePartFile = true
        let remoteAttrs = try await client.stat(item.remotePath)
        let remoteSize = remoteAttrs.size ?? item.totalBytes

        let partLocalURL = SFTPClient.localPartURL(for: targetLocalURL)
        let existingPartSize = FileManager.default.fileExists(atPath: partLocalURL.path) ? localFileSize(partLocalURL) : nil

        if FileManager.default.fileExists(atPath: targetLocalURL.path) {
            let existingLocalSize = localFileSize(targetLocalURL)
            let action = try await resolveConflictAction(
                itemID: item.id,
                localSize: existingPartSize ?? existingLocalSize,
                remoteSize: remoteSize
            )
            switch action {
            case .skip:
                updateStatus(id: item.id, status: .skipped)
                return
            case .overwrite:
                resumeOffset = 0
                usePartFile = true
            case .resume:
                if let pSize = existingPartSize, pSize > 0, pSize < remoteSize {
                    resumeOffset = pSize
                    usePartFile = true
                } else if let lSize = existingLocalSize, lSize > 0, lSize < remoteSize {
                    resumeOffset = lSize
                    usePartFile = false
                } else if let lSize = existingLocalSize, lSize == remoteSize {
                    updateCompleted(id: item.id, totalBytes: remoteSize)
                    return
                } else {
                    resumeOffset = 0
                    usePartFile = true
                }
            case .keepBoth:
                targetLocalURL = uniqueLocalURL(for: targetLocalURL)
                updateLocalURL(id: item.id, localURL: targetLocalURL)
                usePartFile = true
            }
        } else if let pSize = existingPartSize, pSize > 0, pSize < remoteSize {
            resumeOffset = pSize
            usePartFile = true
        }

        try await client.downloadFile(
            remotePath: item.remotePath,
            to: targetLocalURL,
            resumeOffset: resumeOffset,
            usePartFile: usePartFile
        ) { [weak self] transferred, total in
            guard let self else { return }
            Task {
                await self.updateProgress(id: item.id, transferred: transferred, total: total)
            }
        }

        updateCompleted(id: item.id, totalBytes: remoteSize)
    }

    private func resolveConflictAction(
        itemID: UUID,
        localSize: UInt64?,
        remoteSize: UInt64?
    ) async throws -> TransferConflictAction {
        if let resolved = items.first(where: { $0.id == itemID })?.conflictResolvedAction {
            return resolved
        }
        if let applyAll = sessionApplyAllAction {
            return applyAll
        }
        switch defaultConflictPolicy {
        case .overwrite: return .overwrite
        case .skip: return .skip
        case .resume: return .resume
        case .keepBoth: return .keepBoth
        case .ask:
            let selected = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if let idx = items.firstIndex(where: { $0.id == itemID }) {
                        items[idx].status = .waitingConflict(localSize: localSize, remoteSize: remoteSize)
                        items[idx].updatedAt = Date()
                    }
                    conflictWaiters[itemID] = continuation
                    notifyChange()
                }
            } onCancel: { [weak self] in
                guard let self else { return }
                Task {
                    await self.cancelConflictWaiter(id: itemID)
                }
            }
            try Task.checkCancellation()
            guard let selected else {
                throw CancellationError()
            }
            return selected
        }
    }

    private func cancelConflictWaiter(id: UUID) {
        if let cont = conflictWaiters.removeValue(forKey: id) {
            cont.resume(returning: nil)
        }
    }

    // MARK: - Directory Expansion Helpers

    private func collectLocalDirectoryForUpload(
        localDir: URL,
        remoteDir: String,
        visitedDirs: inout Set<String>,
        into enqueuedIDs: inout [UUID]
    ) async throws {
        let canonical = localDir.resolvingSymlinksInPath().path
        guard !visitedDirs.contains(canonical) else {
            return
        }
        visitedDirs.insert(canonical)

        try? await client.makeDirectory(remoteDir)

        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        let children = try FileManager.default.contentsOfDirectory(
            at: localDir,
            includingPropertiesForKeys: keys,
            options: []
        )

        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try? child.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true {
                let skipped = TransferItem(
                    direction: .upload,
                    localURL: child,
                    remotePath: SFTPPath.joining(remoteDir, name: child.lastPathComponent),
                    status: .skipped,
                    statusNote: "已跳过符号链接（防目录循环）"
                )
                items.append(skipped)
                enqueuedIDs.append(skipped.id)
                continue
            }
            let targetRemote = SFTPPath.joining(remoteDir, name: child.lastPathComponent)
            if values?.isDirectory == true {
                try await collectLocalDirectoryForUpload(
                    localDir: child,
                    remoteDir: targetRemote,
                    visitedDirs: &visitedDirs,
                    into: &enqueuedIDs
                )
            } else {
                let size = UInt64(max(0, values?.fileSize ?? 0))
                let item = TransferItem(
                    direction: .upload,
                    localURL: child,
                    remotePath: targetRemote,
                    totalBytes: size
                )
                items.append(item)
                enqueuedIDs.append(item.id)
            }
        }
    }

    private func collectRemoteDirectoryForDownload(
        remoteDir: String,
        localDir: URL,
        visitedDirs: inout Set<String>,
        into enqueuedIDs: inout [UUID]
    ) async throws {
        let canonical = (try? await client.realPath(remoteDir)) ?? SFTPPath.normalized(remoteDir)
        guard !visitedDirs.contains(canonical) else {
            return
        }
        visitedDirs.insert(canonical)

        try FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)

        let entries = try await client.listDirectory(remoteDir, resolveSymlinkTargets: false)
        for entry in entries.sorted(by: { $0.name < $1.name }) {
            if entry.attributes.isSymlink {
                let targetLocal = (try? safeLocalTargetURL(name: entry.name, under: localDir))
                    ?? localDir.appendingPathComponent(entry.name, isDirectory: false)
                let skipped = TransferItem(
                    direction: .download,
                    localURL: targetLocal,
                    remotePath: entry.path,
                    status: .skipped,
                    statusNote: "已跳过符号链接（防目录循环）"
                )
                items.append(skipped)
                enqueuedIDs.append(skipped.id)
                continue
            }
            let targetLocal = try safeLocalTargetURL(name: entry.name, under: localDir)
            if entry.attributes.isDirectory {
                try await collectRemoteDirectoryForDownload(
                    remoteDir: entry.path,
                    localDir: targetLocal,
                    visitedDirs: &visitedDirs,
                    into: &enqueuedIDs
                )
            } else {
                let item = TransferItem(
                    direction: .download,
                    localURL: targetLocal,
                    remotePath: entry.path,
                    totalBytes: entry.fileSize
                )
                items.append(item)
                enqueuedIDs.append(item.id)
            }
        }
    }

    private func safeLocalTargetURL(name: String, under directory: URL) throws -> URL {
        guard SFTPPath.isSafeSingleComponent(name) else {
            throw SFTPError.protocolViolation("远端文件名包含非法路径字符：\(name)")
        }
        let baseDir = directory.standardizedFileURL
        let candidate = baseDir.appendingPathComponent(name, isDirectory: false).standardizedFileURL
        let basePrefix = baseDir.path == "/" ? "/" : baseDir.path + "/"
        guard candidate.path.hasPrefix(basePrefix) else {
            throw SFTPError.protocolViolation("远端路径试图越界写入本地目录：\(name)")
        }
        return candidate
    }

    // MARK: - Path Disambiguation & State Updates

    private func uniqueRemotePath(for remotePath: String) async throws -> String {
        let dir = SFTPPath.parent(of: remotePath)
        let name = SFTPPath.lastComponent(of: remotePath)
        let (stem, ext) = splitExtension(name)

        for index in 1...999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let candidate = SFTPPath.joining(dir, name: candidateName)
            if (try? await client.stat(candidate)) == nil {
                return candidate
            }
        }
        return SFTPPath.joining(dir, name: "\(stem) (\(UUID().uuidString.prefix(6)))\(ext.isEmpty ? "" : ".\(ext)")")
    }

    private func uniqueLocalURL(for url: URL) -> URL {
        let dir = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        let (stem, ext) = splitExtension(name)

        for index in 1...999 {
            let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return dir.appendingPathComponent("\(stem) (\(UUID().uuidString.prefix(6)))\(ext.isEmpty ? "" : ".\(ext)")")
    }

    private func splitExtension(_ filename: String) -> (stem: String, ext: String) {
        if let dot = filename.lastIndex(of: "."), dot != filename.startIndex {
            return (String(filename[..<dot]), String(filename[filename.index(after: dot)...]))
        }
        return (filename, "")
    }

    private func updateProgress(id: UUID, transferred: UInt64, total: UInt64) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        guard !items[idx].status.isTerminal else { return }
        items[idx].transferredBytes = max(items[idx].transferredBytes, transferred)
        if total > 0 {
            items[idx].totalBytes = total
        }
        items[idx].updatedAt = Date()

        let now = Date()
        if let last = lastProgressNotifyAt[id], now.timeIntervalSince(last) < 0.08, transferred < total {
            return
        }
        lastProgressNotifyAt[id] = now
        notifyChange()
    }

    private func updateCompleted(id: UUID, totalBytes: UInt64) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].totalBytes = max(items[idx].totalBytes, totalBytes)
        items[idx].transferredBytes = items[idx].totalBytes
        items[idx].status = .completed
        items[idx].updatedAt = Date()
        lastProgressNotifyAt.removeValue(forKey: id)
        notifyChange()
    }

    private func updateStatus(id: UUID, status: TransferStatus) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = status
        items[idx].updatedAt = Date()
        lastProgressNotifyAt.removeValue(forKey: id)
        notifyChange()
    }

    private func updateRemotePath(id: UUID, remotePath: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].remotePath = remotePath
        items[idx].updatedAt = Date()
        notifyChange()
    }

    private func updateLocalURL(id: UUID, localURL: URL) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].localURL = localURL
        items[idx].updatedAt = Date()
        notifyChange()
    }

    private func notifyChange() {
        onChangeHandler?(items)
    }

    private func isSymbolicLinkLocal(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) ?? false
    }

    private func localFileSize(_ url: URL) -> UInt64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attrs[.size] as? NSNumber else {
            return nil
        }
        return number.uint64Value
    }
}
