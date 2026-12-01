import AppKit
import HarmonyTermCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - NSOpenPanel Helpers

@MainActor
enum FilePickerHelper {
    static func pickUploadURLs() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "选择要上传的文件或文件夹"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func pickDownloadDirectory(initialURL: URL? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择本地保存目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = initialURL
        return panel.runModal() == .OK ? panel.url : nil
    }
}

// MARK: - Finder Drop Decoder

@MainActor
enum DropURLDecoder {
    static func extractFileURLs(from providers: [NSItemProvider]) async -> [URL] {
        var collected: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            let url: URL? = await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data {
                        continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                    } else if let directURL = item as? URL {
                        continuation.resume(returning: directURL)
                    } else if let str = item as? String {
                        continuation.resume(returning: URL(string: str))
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let url {
                collected.append(url)
            }
        }
        return collected
    }
}

// MARK: - Transfer Queue View

struct TransferQueueDrawerView: View {
    let model: FileManagerModel
    let themeManager: ThemeManager
    var compact: Bool = false

    @State private var applyConflictToAll = false

    var body: some View {
        let p = themeManager.palette
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.arrow.down.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(p.accent.swiftUIColor)

                Text("传输队列（\(model.transferItems.count)）")
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)

                Spacer()

                Picker("冲突", selection: Binding(
                    get: { model.conflictPolicy },
                    set: { policy in
                        Task { await model.updateConflictPolicy(policy) }
                    }
                )) {
                    ForEach(TransferConflictPolicy.allCases, id: \.self) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 90)
                .pointingHandCursor()

                if model.transferItems.contains(where: { $0.status.isTerminal }) {
                    Button("清空已完成") {
                        Task { await model.clearFinishedTransfers() }
                    }
                    .buttonStyle(.borderless)
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.text2.swiftUIColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 5)
                }
            }

            if let conflictItem = model.activeConflictItem {
                conflictPromptCard(item: conflictItem, palette: p)
            }

            if !model.transferItems.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(model.transferItems.reversed()) { item in
                            transferRow(item: item, palette: p)
                        }
                    }
                }
                .frame(maxHeight: compact ? 130 : 170)
            }
        }
        .padding(8)
        .background(p.surface.swiftUIColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(p.border.swiftUIColor, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func conflictPromptCard(item: TransferItem, palette p: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(p.warning.swiftUIColor)
                Text("目标已存在：\(item.displayName)")
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                    .foregroundStyle(p.text.swiftUIColor)
                    .lineLimit(1)
            }

            if case let .waitingConflict(localSize, remoteSize) = item.status {
                Text("本地：\(localSize.map(FileManagerModel.formatByteCount) ?? "--") ｜ 远端：\(remoteSize.map(FileManagerModel.formatByteCount) ?? "--")")
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.text2.swiftUIColor)
            }

            Toggle("后续同名冲突均应用此操作", isOn: $applyConflictToAll)
                .toggleStyle(.checkbox)
                .font(themeManager.uiFont(sizeOffset: -2))
                .foregroundStyle(p.text2.swiftUIColor)
                .pointingHandCursor()

            HStack(spacing: 6) {
                ForEach([TransferConflictAction.overwrite, .resume, .keepBoth, .skip], id: \.self) { action in
                    Button(action.displayName) {
                        let applyAll = applyConflictToAll
                        applyConflictToAll = false
                        Task { await model.resolveConflict(itemID: item.id, action: action, applyToAll: applyAll) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(action == .overwrite ? p.accent.swiftUIColor : p.text2.swiftUIColor)
                    .pointingHandCursor()
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.elev.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(p.warning.swiftUIColor.opacity(0.6), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func transferRow(item: TransferItem, palette p: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: item.direction == .upload ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(item.direction == .upload ? p.info.swiftUIColor : p.accent.swiftUIColor)

                Text(item.displayName)
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                    .foregroundStyle(p.text.swiftUIColor)
                    .lineLimit(1)

                Spacer()

                Text(statusSummary(for: item))
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(statusColor(for: item, palette: p))

                if item.status.isActive {
                    Button {
                        Task { await model.cancelTransfer(id: item.id) }
                    } label: {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(p.muted.swiftUIColor)
                            .padding(3)
                    }
                    .buttonStyle(.plain)
                    .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 999)
                    .help("取消传输")
                } else if case .failed = item.status {
                    retryButton(item: item, palette: p)
                } else if item.status == .cancelled {
                    retryButton(item: item, palette: p)
                }
            }

            if item.status == .running || item.status == .queued {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(p.field.swiftUIColor)
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [p.accent.swiftUIColor, p.accent2.swiftUIColor],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(4, proxy.size.width * item.fractionCompleted))
                    }
                }
                .frame(height: 4)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(p.elev.swiftUIColor.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    @ViewBuilder
    private func retryButton(item: TransferItem, palette p: ThemePalette) -> some View {
        Button {
            Task { await model.retryTransfer(id: item.id) }
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 11))
                .foregroundStyle(p.accent.swiftUIColor)
                .padding(3)
        }
        .buttonStyle(.plain)
        .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 999)
        .help("重试")
    }

    private func statusSummary(for item: TransferItem) -> String {
        switch item.status {
        case .queued:
            return "等待中"
        case .running:
            return "\(FileManagerModel.formatByteCount(item.transferredBytes)) / \(FileManagerModel.formatByteCount(item.totalBytes))"
        case .waitingConflict:
            return "等待处理冲突"
        case .completed:
            return "已完成 · \(FileManagerModel.formatByteCount(item.totalBytes))"
        case .failed(let msg):
            return "失败：\(msg)"
        case .cancelled:
            return "已取消"
        case .skipped:
            return "已跳过"
        }
    }

    private func statusColor(for item: TransferItem, palette p: ThemePalette) -> Color {
        switch item.status {
        case .completed: return p.success.swiftUIColor
        case .failed: return p.error.swiftUIColor
        case .waitingConflict: return p.warning.swiftUIColor
        case .cancelled, .skipped: return p.muted.swiftUIColor
        case .queued, .running: return p.text2.swiftUIColor
        }
    }
}

// MARK: - File Action Sheets

struct RemoteNamePromptSheet: View {
    let title: String
    let message: String
    let confirmLabel: String
    @State var inputText: String
    let themeManager: ThemeManager
    let onConfirm: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let p = themeManager.palette
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(themeManager.uiFont(sizeOffset: 3, weight: .semibold))
                .foregroundStyle(p.text.swiftUIColor)

            Text(message)
                .font(themeManager.uiFont(sizeOffset: -1))
                .foregroundStyle(p.text2.swiftUIColor)

            TextField("", text: $inputText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    submit()
                }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .pointingHandCursor()
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel) { submit() }
                    .buttonStyle(.borderedProminent)
                    .tint(p.accent.swiftUIColor)
                    .pointingHandCursor()
                    .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 360)
        .background(p.surface.swiftUIColor)
    }

    private func submit() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onConfirm(trimmed)
        dismiss()
    }
}

struct RemoteChmodSheet: View {
    let entry: SFTPDirectoryEntry
    @State var octalMode: String
    let themeManager: ThemeManager
    let onConfirm: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let p = themeManager.palette
        let parsedMode = UInt32(octalMode.trimmingCharacters(in: .whitespacesAndNewlines), radix: 8)
        let previewAttrs = parsedMode.map { SFTPFileAttributes(permissions: $0) }

        VStack(alignment: .leading, spacing: 14) {
            Text("修改权限：\(entry.name)")
                .font(themeManager.uiFont(sizeOffset: 3, weight: .semibold))
                .foregroundStyle(p.text.swiftUIColor)

            HStack {
                Text("八进制权限")
                    .font(themeManager.uiFont())
                    .foregroundStyle(p.text2.swiftUIColor)
                TextField("0755", text: $octalMode)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                if let previewAttrs {
                    Text(previewAttrs.permissionsSymbolicString)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(p.accent.swiftUIColor)
                }
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .pointingHandCursor()
                    .keyboardShortcut(.cancelAction)
                Button("应用") {
                    onConfirm(octalMode)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(p.accent.swiftUIColor)
                .pointingHandCursor()
                .disabled(parsedMode == nil || (parsedMode ?? 0) > 0o7777)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 360)
        .background(p.surface.swiftUIColor)
    }
}
