import AppKit
import Foundation
import HarmonyTermCore
import Observation

enum FileSortField: String, CaseIterable, Sendable {
    case name
    case size
    case modified

    var displayName: String {
        switch self {
        case .name: return "名称"
        case .size: return "大小"
        case .modified: return "修改时间"
        }
    }
}

struct LocalFileEntry: Identifiable, Hashable, Sendable {
    var id: URL { url }
    let url: URL
    let name: String
    let isDirectory: Bool
    let isSymlink: Bool
    let fileSize: UInt64
    let modifiedAt: Date?
    let permissionsOctal: String
    let ownerName: String
    let groupName: String

    var ownerGroupDisplay: String {
        if ownerName == "--" {
            return "--"
        }
        if groupName == "--" {
            return ownerName
        }
        return "\(ownerName):\(groupName)"
    }
}

@Observable
@MainActor
final class FileManagerModel {
    let sessionID: UUID
    var sessionTitle: String

    private let client: SFTPClient
    private let transferEngine: TransferEngine
    private let launchConfigProvider: @MainActor () -> (config: SFTPLaunchConfiguration, askpassToken: String?)?
    private let askpassTicketRevoker: (@MainActor (String, Bool) -> Void)?
    private let onAskpassConnectionSucceeded: (@MainActor (String) -> Void)?

    var remoteCurrentPath: String = "/"
    var remoteEntries: [SFTPDirectoryEntry] = []
    var remoteFilterText: String = ""
    var remoteSortField: FileSortField = .name
    var remoteSortAscending: Bool = true
    var selectedRemotePaths: Set<String> = []
    var isRemoteLoading: Bool = false
    var isConnected: Bool = false
    var remoteErrorMessage: String?
    var statVFS: SFTPStatVFS?
    var followTerminalDirectory: Bool = true

    var localCurrentURL: URL
    var localEntries: [LocalFileEntry] = []
    var localFilterText: String = ""
    var localSortField: FileSortField = .name
    var localSortAscending: Bool = true
    var selectedLocalURLs: Set<URL> = []
    var localErrorMessage: String?

    var transferItems: [TransferItem] = []
    var conflictPolicy: TransferConflictPolicy = .ask

    private var lastAppliedOSC7Path: String?
    private var isConnecting = false
    private(set) var lastConnectedAskpassToken: String?

    var isCurrentlyConnecting: Bool {
        isConnecting
    }

    init(
        sessionID: UUID,
        sessionTitle: String,
        initialConfiguration: SFTPLaunchConfiguration,
        initialConflictPolicy: TransferConflictPolicy = .ask,
        launchConfigProvider: @escaping @MainActor () -> (config: SFTPLaunchConfiguration, askpassToken: String?)?,
        askpassTicketRevoker: (@MainActor (String, Bool) -> Void)? = nil,
        onAskpassConnectionSucceeded: (@MainActor (String) -> Void)? = nil
    ) {
        self.sessionID = sessionID
        self.sessionTitle = sessionTitle
        let client = SFTPClient(configuration: initialConfiguration)
        self.client = client
        self.transferEngine = TransferEngine(client: client, defaultConflictPolicy: initialConflictPolicy)
        self.conflictPolicy = initialConflictPolicy
        self.launchConfigProvider = launchConfigProvider
        self.askpassTicketRevoker = askpassTicketRevoker
        self.onAskpassConnectionSucceeded = onAskpassConnectionSucceeded

        let fm = FileManager.default
        let downloads = fm.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
        if fm.fileExists(atPath: downloads.path) {
            self.localCurrentURL = downloads
        } else {
            self.localCurrentURL = fm.homeDirectoryForCurrentUser
        }

        Task { [weak self] in
            guard let self else { return }
            await self.transferEngine.setOnChange { [weak self] items in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let previousCompleted = self.transferItems.filter { $0.status == .completed }.count
                    self.transferItems = items
                    let newCompleted = items.filter { $0.status == .completed }.count
                    if newCompleted > previousCompleted {
                        self.refreshLocal()
                        await self.refreshRemote()
                    }
                }
            }
        }
        refreshLocal()
    }

    var activeConflictItem: TransferItem? {
        transferItems.first {
            if case .waitingConflict = $0.status { return true }
            return false
        }
    }

    var hasActiveTransfers: Bool {
        transferItems.contains { $0.status.isActive }
    }

    var filteredRemoteEntries: [SFTPDirectoryEntry] {
        let query = remoteFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty
            ? remoteEntries
            : remoteEntries.filter { $0.name.localizedCaseInsensitiveContains(query) }

        return matching.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let cmp: ComparisonResult
            switch remoteSortField {
            case .name:
                cmp = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                if lhs.fileSize == rhs.fileSize {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = lhs.fileSize < rhs.fileSize ? .orderedAscending : .orderedDescending
                }
            case .modified:
                let lDate = lhs.attributes.modificationTime ?? 0
                let rDate = rhs.attributes.modificationTime ?? 0
                if lDate == rDate {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = lDate < rDate ? .orderedAscending : .orderedDescending
                }
            }
            return remoteSortAscending ? (cmp != .orderedDescending) : (cmp == .orderedDescending)
        }
    }

    var filteredLocalEntries: [LocalFileEntry] {
        let query = localFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty
            ? localEntries
            : localEntries.filter { $0.name.localizedCaseInsensitiveContains(query) }

        return matching.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let cmp: ComparisonResult
            switch localSortField {
            case .name:
                cmp = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                if lhs.fileSize == rhs.fileSize {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = lhs.fileSize < rhs.fileSize ? .orderedAscending : .orderedDescending
                }
            case .modified:
                let lDate = lhs.modifiedAt ?? .distantPast
                let rDate = rhs.modifiedAt ?? .distantPast
                if lDate == rDate {
                    cmp = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    cmp = lDate < rDate ? .orderedAscending : .orderedDescending
                }
            }
            return localSortAscending ? (cmp != .orderedDescending) : (cmp == .orderedDescending)
        }
    }

    // MARK: - Connection Lifecycle

    func connectIfNeeded(navigateToHome: Bool = true) async {
        guard !isConnected, !isConnecting else { return }
        isConnecting = true
        isRemoteLoading = true
        remoteErrorMessage = nil

        let provided = launchConfigProvider()
        if let provided {
            client.updateConfiguration(provided.config)
        }
        var didConnect = false
        defer {
            isConnecting = false
            isRemoteLoading = false
            if let token = provided?.askpassToken {
                askpassTicketRevoker?(token, !didConnect)
            }
        }

        do {
            try await client.connect()
            didConnect = true
            isConnected = true
            lastConnectedAskpassToken = provided?.askpassToken
            if let token = provided?.askpassToken {
                onAskpassConnectionSucceeded?(token)
            }
            if navigateToHome {
                let homePath = try await client.realPath(".")
                await navigateRemote(to: homePath)
            }
        } catch {
            isConnected = false
            lastConnectedAskpassToken = nil
            remoteErrorMessage = error.localizedDescription
        }
    }

    func reconnect() async {
        await disconnect()
        await connectIfNeeded()
    }

    func disconnect() async {
        await client.close()
        isConnected = false
        lastConnectedAskpassToken = nil
    }

    func disconnectImmediately() {
        client.closeImmediately()
        isConnected = false
        lastConnectedAskpassToken = nil
    }

    // MARK: - Remote Navigation & CRUD

    func navigateRemote(to rawPath: String) async {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        isRemoteLoading = true
        remoteErrorMessage = nil
        defer { isRemoteLoading = false }

        do {
            if !isConnected {
                await connectIfNeeded(navigateToHome: false)
                guard isConnected else { return }
            }
            let candidatePath: String
            if trimmed == "~" {
                candidatePath = try await client.realPath(".")
            } else if trimmed.hasPrefix("~/") {
                let homePath = try await client.realPath(".")
                let suffix = String(trimmed.dropFirst(2))
                candidatePath = suffix.isEmpty ? homePath : SFTPPath.joining(homePath, name: suffix)
            } else if trimmed.hasPrefix("/") {
                candidatePath = SFTPPath.normalized(trimmed)
            } else {
                candidatePath = SFTPPath.joining(remoteCurrentPath, name: trimmed)
            }

            let resolved = (try? await client.realPath(candidatePath)) ?? candidatePath
            let items = try await client.listDirectory(resolved)
            remoteCurrentPath = resolved
            remoteEntries = items
            selectedRemotePaths.removeAll()
            statVFS = try? await client.statVFS(resolved)
        } catch {
            remoteErrorMessage = error.localizedDescription
            if !client.isConnected {
                isConnected = false
            }
        }
    }

    func navigateRemoteUp() async {
        let parent = SFTPPath.parent(of: remoteCurrentPath)
        guard parent != remoteCurrentPath else { return }
        await navigateRemote(to: parent)
    }

    func refreshRemote() async {
        guard isConnected else { return }
        do {
            let items = try await client.listDirectory(remoteCurrentPath)
            remoteEntries = items
            statVFS = try? await client.statVFS(remoteCurrentPath)
            remoteErrorMessage = nil
        } catch {
            remoteErrorMessage = error.localizedDescription
        }
    }

    func followTerminalOSC7(_ rawDirectory: String?) async {
        guard followTerminalDirectory, isConnected else { return }
        guard let parsed = OSC7PathParser.parse(rawDirectory) else { return }
        guard parsed != lastAppliedOSC7Path, parsed != remoteCurrentPath else { return }
        lastAppliedOSC7Path = parsed
        await navigateRemote(to: parsed)
    }

    func createRemoteDirectory(name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/") else {
            remoteErrorMessage = "目录名不能为空且不能包含 /"
            return
        }
        if !isConnected {
            await connectIfNeeded(navigateToHome: false)
            guard isConnected else { return }
        }
        let target = SFTPPath.joining(remoteCurrentPath, name: trimmed)
        do {
            try await client.makeDirectory(target)
            await refreshRemote()
        } catch {
            remoteErrorMessage = error.localizedDescription
        }
    }

    func renameRemote(entry: SFTPDirectoryEntry, newName: String) async {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/") else {
            remoteErrorMessage = "新名称不能为空且不能包含 /"
            return
        }
        if !isConnected {
            await connectIfNeeded(navigateToHome: false)
            guard isConnected else { return }
        }
        let targetPath = SFTPPath.joining(SFTPPath.parent(of: entry.path), name: trimmed)
        do {
            try await client.rename(from: entry.path, to: targetPath)
            await refreshRemote()
        } catch {
            remoteErrorMessage = error.localizedDescription
        }
    }

    func deleteRemote(entries: [SFTPDirectoryEntry]) async {
        if !isConnected {
            await connectIfNeeded(navigateToHome: false)
            guard isConnected else { return }
        }
        for entry in entries {
            do {
                try await client.removeRecursively(entry.path)
            } catch {
                remoteErrorMessage = "删除 \(entry.name) 失败：\(error.localizedDescription)"
                break
            }
        }
        selectedRemotePaths.removeAll()
        await refreshRemote()
    }

    func setPermissions(octalString: String, for entry: SFTPDirectoryEntry) async {
        let trimmed = octalString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mode = UInt32(trimmed, radix: 8), mode <= 0o7777 else {
            remoteErrorMessage = "权限格式无效，请输入 3~4 位八进制数字（例如 755 或 0644）"
            return
        }
        if !isConnected {
            await connectIfNeeded(navigateToHome: false)
            guard isConnected else { return }
        }
        do {
            try await client.setPermissions(mode, at: entry.path)
            await refreshRemote()
        } catch {
            remoteErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Remote Editor Support

    func readRemoteFileForEditor(path: String) async throws -> (data: Data, attributes: SFTPFileAttributes) {
        if !isConnected {
            await connectIfNeeded(navigateToHome: false)
        }
        guard isConnected else {
            throw SFTPError.connectionClosed(remoteErrorMessage ?? "SFTP 未连接")
        }
        let attrs = try await client.stat(path)
        if let size = attrs.size, size > UInt64(RemoteTextCodec.maxEditableBytes) {
            throw SFTPError.fileTooLarge(actual: size, limit: RemoteTextCodec.maxEditableBytes)
        }
        let data = try await client.readSmallFile(path, maxBytes: RemoteTextCodec.maxEditableBytes)
        return (data, attrs)
    }

    func statRemoteFile(path: String) async throws -> SFTPFileAttributes {
        if !isConnected {
            await connectIfNeeded(navigateToHome: false)
        }
        guard isConnected else {
            throw SFTPError.connectionClosed(remoteErrorMessage ?? "SFTP 未连接")
        }
        return try await client.stat(path)
    }

    func writeRemoteFileInPlace(data: Data, to path: String, permissions: UInt32? = nil) async throws {
        if !isConnected {
            await connectIfNeeded(navigateToHome: false)
        }
        guard isConnected else {
            throw SFTPError.connectionClosed(remoteErrorMessage ?? "SFTP 未连接")
        }
        try await client.writeInPlace(data: data, to: path, permissions: permissions)
    }

    // MARK: - Local Browsing

    func navigateLocal(to url: URL) {
        localCurrentURL = url.standardizedFileURL
        selectedLocalURLs.removeAll()
        refreshLocal()
    }

    func navigateLocal(toPath rawPath: String) {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let targetPath: String
        if trimmed == "~" || trimmed.hasPrefix("~/") {
            targetPath = (trimmed as NSString).expandingTildeInPath
        } else if trimmed.hasPrefix("/") {
            targetPath = SFTPPath.normalized(trimmed)
        } else {
            targetPath = localCurrentURL.appendingPathComponent(trimmed).standardizedFileURL.path
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: targetPath, isDirectory: &isDir), isDir.boolValue else {
            localErrorMessage = "本地目录不存在或不是文件夹：\(trimmed)"
            return
        }
        navigateLocal(to: URL(fileURLWithPath: targetPath, isDirectory: true))
    }

    func navigateLocalUp() {
        let parent = localCurrentURL.deletingLastPathComponent()
        guard parent.path != localCurrentURL.path else { return }
        navigateLocal(to: parent)
    }

    func refreshLocal() {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        do {
            let urls = try fm.contentsOfDirectory(
                at: localCurrentURL,
                includingPropertiesForKeys: keys,
                options: []
            )
            var entries: [LocalFileEntry] = []
            entries.reserveCapacity(urls.count)
            for itemURL in urls {
                let values = try? itemURL.resourceValues(forKeys: Set(keys))
                let isDir = values?.isDirectory ?? false
                let isLink = values?.isSymbolicLink ?? false
                let size = UInt64(max(0, values?.fileSize ?? 0))
                let modified = values?.contentModificationDate
                let attrs = try? fm.attributesOfItem(atPath: itemURL.path)
                let mode = (attrs?[.posixPermissions] as? NSNumber)?.uint32Value ?? 0
                let ownerName = (attrs?[.ownerAccountName] as? String) ?? "--"
                let groupName = (attrs?[.groupOwnerAccountName] as? String) ?? "--"
                entries.append(
                    LocalFileEntry(
                        url: itemURL,
                        name: itemURL.lastPathComponent,
                        isDirectory: isDir,
                        isSymlink: isLink,
                        fileSize: size,
                        modifiedAt: modified,
                        permissionsOctal: String(format: "%04o", mode & 0o7777),
                        ownerName: ownerName,
                        groupName: groupName
                    )
                )
            }
            localEntries = entries
            localErrorMessage = nil
        } catch {
            localErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Transfers

    func uploadURLs(_ urls: [URL], to remoteDirectory: String? = nil) async {
        if !isConnected {
            await connectIfNeeded(navigateToHome: false)
            guard isConnected else { return }
        }
        let targetDir = remoteDirectory ?? remoteCurrentPath
        for url in urls {
            do {
                _ = try await transferEngine.enqueueUpload(localURL: url, toRemoteDirectory: targetDir)
            } catch {
                remoteErrorMessage = error.localizedDescription
            }
        }
    }

    func downloadEntries(_ entries: [SFTPDirectoryEntry], to localDirectory: URL) async {
        if !isConnected {
            await connectIfNeeded(navigateToHome: false)
            guard isConnected else { return }
        }
        for entry in entries {
            do {
                _ = try await transferEngine.enqueueDownload(remoteEntry: entry, toLocalDirectory: localDirectory)
            } catch {
                remoteErrorMessage = error.localizedDescription
            }
        }
    }

    func resolveConflict(itemID: UUID, action: TransferConflictAction, applyToAll: Bool) async {
        await transferEngine.resolveConflict(itemID: itemID, action: action, applyToAll: applyToAll)
    }

    func cancelTransfer(id: UUID) async {
        await transferEngine.cancel(id: id)
    }

    func retryTransfer(id: UUID) async {
        await transferEngine.retry(id: id)
    }

    func clearFinishedTransfers() async {
        await transferEngine.clearFinished()
    }

    func updateConflictPolicy(_ policy: TransferConflictPolicy) async {
        conflictPolicy = policy
        await transferEngine.setDefaultConflictPolicy(policy)
    }

    // MARK: - Shared Formatting Helpers

    static func formatByteCount(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
    }

    static func formatDate(_ date: Date?) -> String {
        guard let date else { return "--" }
        return sharedDateFormatter.string(from: date)
    }

    static func isSensitiveRemotePath(_ path: String) -> Bool {
        let normalized = SFTPPath.normalized(path)
        let exactTargets: Set<String> = [
            "/", "/etc", "/usr", "/bin", "/sbin", "/lib", "/lib64",
            "/boot", "/var", "/opt", "/root", "/System", "/Library", "/Applications",
        ]
        if exactTargets.contains(normalized) {
            return true
        }
        let sensitivePrefixes = [
            "/etc/", "/usr/", "/bin/", "/sbin/", "/lib/", "/lib64/", "/boot/", "/System/",
        ]
        return sensitivePrefixes.contains { normalized.hasPrefix($0) }
    }

    static func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func summarizeItemNames(_ names: [String], maxShown: Int = 5) -> String {
        guard !names.isEmpty else { return "" }
        let shown = names.prefix(maxShown).joined(separator: "、")
        if names.count > maxShown {
            return "\(shown) 等共 \(names.count) 项"
        }
        return shown
    }

    private static let sharedDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt
    }()
}
