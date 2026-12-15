import AppKit
import HarmonyTermCore
import SwiftUI

/// 导入向导：支持扫描 WindTerm 会话、~/.ssh/config 及自定义文件，支持行内补填缺失用户名。
struct ImportSessionsSheet: View {
    let existingSessions: [Session]
    let themeManager: ThemeManager
    let onImport: ([Session]) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var sourceLabel: String = "尚未扫描"
    @State private var items: [EditableCandidate] = []
    @State private var errorMessage: String?

    struct EditableCandidate: Identifiable {
        let id: UUID
        var session: Session
        var isSelected: Bool
        var warnings: [String]
        let isDuplicate: Bool
    }

    var body: some View {
        let p = themeManager.palette

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("导入会话")
                    .font(themeManager.uiFont(sizeOffset: 4, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)

                Spacer()

                Button("扫描 WindTerm") {
                    scanWindTerm()
                }
                .buttonStyle(.bordered)
                .pointingHandCursor()

                Button("扫描 ~/.ssh/config") {
                    scanSSHConfig()
                }
                .buttonStyle(.bordered)
                .pointingHandCursor()

                Button("选择文件...") {
                    pickFile()
                }
                .buttonStyle(.bordered)
                .pointingHandCursor()
            }
            .padding(16)

            Divider()

            HStack {
                Text(sourceLabel)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if !items.isEmpty {
                    Button("全选 SSH") {
                        for idx in items.indices where items[idx].session.protocolType == .ssh && !items[idx].isDuplicate {
                            items[idx].isSelected = true
                        }
                    }
                    .buttonStyle(.plain)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.accent.swiftUIColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 5)

                    Button("取消全选") {
                        for idx in items.indices {
                            items[idx].isSelected = false
                        }
                    }
                    .buttonStyle(.plain)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.text2.swiftUIColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 5)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(p.surface.swiftUIColor)

            if let errorMessage {
                Text(errorMessage)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.error.swiftUIColor)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
            }

            List {
                ForEach($items) { $item in
                    HStack(alignment: .center, spacing: 10) {
                        Toggle("", isOn: $item.isSelected)
                            .labelsHidden()
                            .toggleStyle(.checkbox)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(item.session.name)
                                    .font(themeManager.uiFont(weight: .medium))
                                    .foregroundStyle(p.text.swiftUIColor)

                                Text(item.session.protocolType.displayName)
                                    .font(themeManager.uiFont(sizeOffset: -3))
                                    .foregroundStyle(p.accent.swiftUIColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(p.sel.swiftUIColor, in: Capsule())

                                if !item.session.group.isEmpty {
                                    Text(item.session.group)
                                        .font(themeManager.uiFont(sizeOffset: -2))
                                        .foregroundStyle(p.muted.swiftUIColor)
                                }

                                if item.isDuplicate {
                                    Text("已存在")
                                        .font(themeManager.uiFont(sizeOffset: -3))
                                        .foregroundStyle(p.info.swiftUIColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(p.info.swiftUIColor.opacity(0.14), in: Capsule())
                                }

                                ForEach(item.warnings, id: \.self) { warn in
                                    Text(warn)
                                        .font(themeManager.uiFont(sizeOffset: -3))
                                        .foregroundStyle(p.warning.swiftUIColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(p.warning.swiftUIColor.opacity(0.14), in: Capsule())
                                }
                            }

                            Text(candidateSubtitle(for: item.session))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(p.text2.swiftUIColor)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        if item.session.protocolType == .ssh {
                            HStack(spacing: 4) {
                                Text("用户名")
                                    .font(themeManager.uiFont(sizeOffset: -2))
                                    .foregroundStyle(p.muted.swiftUIColor)
                                TextField("补填用户名", text: $item.session.username)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 120)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .scrollContentBackground(.hidden)
            .background(p.surface.swiftUIColor)

            Divider()

            let selectedCount = items.filter(\.isSelected).count
            HStack {
                Text("已选中 \(selectedCount) / \(items.count) 项")
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.muted.swiftUIColor)

                Spacer()

                Button("取消") {
                    dismiss()
                }
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)

                Button("导入所选") {
                    importSelectedCandidates()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(HTPrimaryButtonStyle(palette: p))
                .disabled(selectedCount == 0)
            }
            .padding(16)
        }
        .frame(width: 720, height: 520)
        .background(p.bg.swiftUIColor)
        .onAppear {
            scanWindTerm()
        }
    }

    private func scanWindTerm() {
        errorMessage = nil
        let files = WindTermImporter.discoverSessionFiles()
        guard !files.isEmpty else {
            sourceLabel = "未找到 WindTerm user.sessions"
            items = []
            return
        }
        do {
            var all: [ImportCandidate] = []
            for file in files {
                let res = try WindTermImporter.parse(fileURL: file, existingSessions: existingSessions)
                all.append(contentsOf: res.candidates)
            }
            sourceLabel = files.map(\.path).joined(separator: ", ")
            applyCandidates(all)
        } catch {
            errorMessage = "解析 WindTerm 会话失败：\(error.localizedDescription)"
        }
    }

    private func scanSSHConfig() {
        errorMessage = nil
        do {
            let res = try SSHConfigImporter.parseDefaultConfig(existingSessions: existingSessions)
            sourceLabel = res.sourceURL.path
            applyCandidates(res.candidates)
        } catch {
            errorMessage = "解析 ~/.ssh/config 失败：\(error.localizedDescription)"
        }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        errorMessage = nil
        do {
            let res: ImportScanResult
            if url.lastPathComponent.hasSuffix(".sessions") || url.pathExtension == "json" {
                res = try WindTermImporter.parse(fileURL: url, existingSessions: existingSessions)
            } else {
                res = try SSHConfigImporter.parse(fileURL: url, existingSessions: existingSessions)
            }
            sourceLabel = url.path
            applyCandidates(res.candidates)
        } catch {
            errorMessage = "解析文件失败：\(error.localizedDescription)"
        }
    }

    private func candidateSubtitle(for session: Session) -> String {
        if session.protocolType == .localShell {
            let path = session.shellPath ?? "/bin/zsh"
            let args = session.shellArguments.joined(separator: " ")
            return args.isEmpty ? path : "\(path) \(args)"
        }
        return session.displayAddress
    }

    private func importSelectedCandidates() {
        let selected = items.filter(\.isSelected).map(\.session)
        var sanitized: [Session] = []
        sanitized.reserveCapacity(selected.count)
        for var session in selected {
            if session.protocolType == .ssh {
                session.username = session.username.trimmingCharacters(in: .whitespacesAndNewlines)
                session.host = session.host.trimmingCharacters(in: .whitespacesAndNewlines)
                if !SSHCommandBuilder.isValidSSHParameterToken(session.host, allowEmpty: false) {
                    errorMessage = "「\(session.name)」的主机地址格式无效，请取消勾选或修改源文件后重试。"
                    return
                }
                if !SSHCommandBuilder.isValidSSHParameterToken(session.username, allowEmpty: true) {
                    errorMessage = "「\(session.name)」的用户名格式无效（不能以 - 开头或包含空白/控制字符）。"
                    return
                }
                if let jump = session.proxyJump,
                   !SSHCommandBuilder.isValidSSHParameterToken(jump, allowEmpty: true) {
                    errorMessage = "「\(session.name)」的跳板机参数格式无效。"
                    return
                }
            }
            sanitized.append(session)
        }
        errorMessage = nil
        onImport(sanitized)
        dismiss()
    }

    private func applyCandidates(_ candidates: [ImportCandidate]) {
        items = candidates.map { c in
            EditableCandidate(
                id: c.id,
                session: c.session,
                isSelected: c.selectedByDefault,
                warnings: c.warnings,
                isDuplicate: c.isDuplicate
            )
        }
    }
}
