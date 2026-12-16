import AppKit
import Foundation
import HarmonyTermCore
import Observation

struct EditorConflictState: Equatable {
    let remoteAttributes: SFTPFileAttributes
    let remoteText: String
    let diffLines: [DiffLine]
}

/// 单个远程文本编辑器标签状态与生命周期模型。
@Observable
@MainActor
final class EditorTabModel: Identifiable {
    let id = UUID()
    let sessionID: UUID
    let sessionTitle: String
    let remotePath: String
    let fileName: String

    var text: String = ""
    private(set) var savedTextSnapshot: String = ""
    private(set) var originalRawData = Data()

    var encoding: TextFileEncoding = .utf8
    private(set) var savedEncodingSnapshot: TextFileEncoding = .utf8
    var hasBOM: Bool = false
    private(set) var savedHasBOMSnapshot: Bool = false
    var lineEnding: TextLineEnding = .lf
    private(set) var savedLineEndingSnapshot: TextLineEnding = .lf

    var language: SyntaxLanguage
    var baselineAttributes: SFTPFileAttributes?

    var cursorLine: Int = 1
    var cursorColumn: Int = 1

    var isLoading: Bool = false
    var isSaving: Bool = false
    var errorMessage: String?
    var saveFailedNeedsReconnect: Bool = false
    var createBackupOnSave: Bool
    var conflictState: EditorConflictState?
    var isPresentingDiffSheet: Bool = false
    private(set) var loadGeneration: Int = 0

    @ObservationIgnored
    weak var attachedTextView: NSTextView?

    @ObservationIgnored
    private weak var fileManager: FileManagerModel?

    init(
        sessionID: UUID,
        sessionTitle: String,
        remotePath: String,
        fileManager: FileManagerModel,
        createBackupOnSave: Bool
    ) {
        self.sessionID = sessionID
        self.sessionTitle = sessionTitle
        self.remotePath = SFTPPath.normalized(remotePath)
        self.fileName = SFTPPath.lastComponent(of: remotePath)
        self.language = SyntaxLanguage.detect(path: remotePath)
        self.fileManager = fileManager
        self.createBackupOnSave = createBackupOnSave
    }

    var isDirty: Bool {
        guard !isLoading else { return false }
        return text != savedTextSnapshot
            || encoding != savedEncodingSnapshot
            || hasBOM != savedHasBOMSnapshot
            || lineEnding != savedLineEndingSnapshot
    }

    var encodingDisplayLabel: String {
        hasBOM ? "\(encoding.displayName) (BOM)" : encoding.displayName
    }

    var permissionsSummary: String {
        guard let baselineAttributes else { return "---" }
        let octal = baselineAttributes.permissionsOctalString
        if let uid = baselineAttributes.uid, let gid = baselineAttributes.gid {
            return "\(octal) · \(uid):\(gid)"
        }
        return octal
    }

    func load() async {
        guard let fileManager, !isLoading else { return }
        isLoading = true
        errorMessage = nil
        conflictState = nil
        saveFailedNeedsReconnect = false
        defer { isLoading = false }

        do {
            let (rawData, attrs) = try await fileManager.readRemoteFileForEditor(path: remotePath)
            let decoded = try RemoteTextCodec.decode(rawData)

            originalRawData = rawData
            text = decoded.text
            savedTextSnapshot = decoded.text
            encoding = decoded.encoding
            savedEncodingSnapshot = decoded.encoding
            hasBOM = decoded.hasBOM
            savedHasBOMSnapshot = decoded.hasBOM
            lineEnding = decoded.lineEnding
            savedLineEndingSnapshot = decoded.lineEnding
            baselineAttributes = attrs

            let firstLine = decoded.text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)
            language = SyntaxLanguage.detect(path: remotePath, firstLine: firstLine)
            loadGeneration &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func save(forceOverwrite: Bool = false) async -> Bool {
        guard let fileManager, !isLoading, !isSaving else { return false }
        isSaving = true
        errorMessage = nil
        saveFailedNeedsReconnect = false
        defer { isSaving = false }

        // V12: 异步写盘前捕获不可变快照，确保保存期间用户继续输入的新修改不会被误标为已保存。
        let savingText = text
        let savingEncoding = encoding
        let savingHasBOM = hasBOM
        let savingLineEnding = lineEnding

        let payload: Data
        do {
            payload = try RemoteTextCodec.encode(
                savingText,
                encoding: savingEncoding,
                hasBOM: savingHasBOM,
                lineEnding: savingLineEnding
            )
        } catch {
            errorMessage = error.localizedDescription
            return false
        }

        if !forceOverwrite, let baseline = baselineAttributes {
            do {
                let latestAttrs = try await fileManager.statRemoteFile(path: remotePath)
                if latestAttrs.modificationTime != baseline.modificationTime || latestAttrs.size != baseline.size {
                    let latestData = try await fileManager.readRemoteFileForEditor(path: remotePath).data
                    let latestText = (try? RemoteTextCodec.decode(latestData).text)
                        ?? String(decoding: latestData, as: UTF8.self)
                    let diffLines = await Task.detached(priority: .userInitiated) {
                        TextLineDiff.compute(remoteText: latestText, localText: savingText)
                    }.value
                    conflictState = EditorConflictState(
                        remoteAttributes: latestAttrs,
                        remoteText: latestText,
                        diffLines: diffLines
                    )
                    return false
                }
            } catch {
                errorMessage = "检查远端文件状态失败（仍保留未保存修改）：\(error.localizedDescription)"
                saveFailedNeedsReconnect = !fileManager.isConnected
                return false
            }
        }

        do {
            if createBackupOnSave, !originalRawData.isEmpty {
                try await fileManager.writeRemoteFileSafely(
                    data: originalRawData,
                    to: remotePath + ".bak",
                    permissions: baselineAttributes?.unixMode
                )
            }

            try await fileManager.writeRemoteFileSafely(
                data: payload,
                to: remotePath,
                permissions: baselineAttributes?.unixMode,
                fallbackBackupData: createBackupOnSave ? nil : originalRawData
            )
            let updatedAttrs = try? await fileManager.statRemoteFile(path: remotePath)

            originalRawData = payload
            savedTextSnapshot = savingText
            savedEncodingSnapshot = savingEncoding
            savedHasBOMSnapshot = savingHasBOM
            savedLineEndingSnapshot = savingLineEnding
            if let updatedAttrs {
                baselineAttributes = updatedAttrs
            }
            conflictState = nil
            saveFailedNeedsReconnect = false
            await fileManager.refreshRemote()
            return true
        } catch {
            // 保留内存修改与原文件字节内容，避免写回失败造成数据丢失
            errorMessage = "写回远端失败（已保留未保存内容）：\(error.localizedDescription)"
            saveFailedNeedsReconnect = true
            return false
        }
    }

    @discardableResult
    func reconnectAndRetrySave() async -> Bool {
        guard let fileManager else { return false }
        await fileManager.reconnect()
        guard fileManager.isConnected else {
            errorMessage = fileManager.remoteErrorMessage ?? "SFTP 重连失败，请确认 SSH 会话可用"
            return false
        }
        return await save()
    }

    func reloadFromRemote() async {
        conflictState = nil
        await load()
    }

    func performFindAction(_ action: NSTextFinder.Action) {
        guard let tv = attachedTextView else { return }
        tv.window?.makeFirstResponder(tv)
        let menuItem = NSMenuItem()
        menuItem.tag = action.rawValue
        tv.performFindPanelAction(menuItem)
    }
}
