import AppKit
import HarmonyTermCore
import SwiftUI
import UniformTypeIdentifiers

/// 安全重置凭据保险库确认弹窗：强鉴权、清场断连防绕过，并自动保留加密备份归档。
struct VaultResetSheetView: View {
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var currentMasterPassword: String = ""
    @State private var requireSystemAuthInstead = false
    @State private var confirmPhrase: String = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var completedBackupURL: URL?
    @State private var didCompleteWithoutBackup = false

    var body: some View {
        let p = themeManager.palette

        Group {
            if let backupURL = completedBackupURL {
                completedView(backupURL: backupURL, palette: p)
            } else if didCompleteWithoutBackup {
                completedView(backupURL: nil, palette: p)
            } else {
                confirmationForm(palette: p)
            }
        }
        .interactiveDismissDisabled(isWorking)
    }

    @ViewBuilder
    private func confirmationForm(palette p: ThemePalette) -> some View {
        let canReset = confirmPhrase.trimmingCharacters(in: .whitespacesAndNewlines) == "RESET"
            && (!requiresMasterPasswordField || !currentMasterPassword.isEmpty)

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(p.error.swiftUIColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("安全重置凭据保险库")
                        .font(themeManager.uiFont(sizeOffset: 4, weight: .semibold))
                        .foregroundStyle(p.text.swiftUIColor)
                    Text("高危操作：请仔细核对影响范围并完成身份验证")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.muted.swiftUIColor)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("重置将执行以下安全动作：")
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)

                Text(
                    appState.isVaultUnlocked
                        ? "• 清空当前保险库中保存的 \(appState.savedCredentialCount) 组会话密码与私钥口令（不会删除会话列表与磁盘私钥文件）。"
                        : "• 清空当前保险库中的所有已保存密码与私钥口令（不会删除会话列表与磁盘私钥文件）。"
                )
                Text("• 强制关闭当前打开的 \(appState.tabs.count) 个终端标签、\(appState.editorTabs.count) 个远程编辑器、SFTP 面板、双栏窗口与后台 Socket，防止借重置绕过锁定。")
                Text("• 自动将现有加密保险库归档至 vault-backups/*.bin.bak（若日后想起原主密码，仍可通过「从加密备份恢复」无损还原）。")
            }
            .font(themeManager.uiFont(sizeOffset: -1))
            .foregroundStyle(p.text2.swiftUIColor)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(p.elev.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(p.border.swiftUIColor, lineWidth: 1)
            )

            if requiresMasterPasswordField {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("1. 验证当前主密码")
                            .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                            .foregroundStyle(p.text.swiftUIColor)
                        Spacer()
                        if BiometricUnlockService.canAuthenticateDeviceOwner() {
                            Button("改用 macOS 系统密码验证") {
                                requireSystemAuthInstead = true
                                currentMasterPassword = ""
                                errorMessage = nil
                            }
                            .buttonStyle(.plain)
                            .font(themeManager.uiFont(sizeOffset: -2))
                            .foregroundStyle(p.accent.swiftUIColor)
                            .pointingHandCursor()
                        }
                    }
                    NoAutoFillSecureField(
                        placeholder: "输入当前软件主密码",
                        text: $currentMasterPassword,
                        style: .roundedBorder,
                        autoFocus: true
                    )
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "person.badge.key.fill")
                            .foregroundStyle(p.warning.swiftUIColor)
                        Text("1. 点击确认后，将调起 macOS 系统身份验证（本机开机密码或 Touch ID）。")
                            .font(themeManager.uiFont(sizeOffset: -1))
                            .foregroundStyle(p.text.swiftUIColor)
                    }
                    if appState.isVaultUnlocked && requireSystemAuthInstead {
                        HStack {
                            Spacer()
                            Button("改用当前主密码验证") {
                                requireSystemAuthInstead = false
                                errorMessage = nil
                            }
                            .buttonStyle(.plain)
                            .font(themeManager.uiFont(sizeOffset: -2))
                            .foregroundStyle(p.accent.swiftUIColor)
                            .pointingHandCursor()
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("2. 输入 RESET 以确认重置")
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                    .foregroundStyle(p.text.swiftUIColor)
                TextField("请输入大写 RESET", text: $confirmPhrase)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.error.swiftUIColor)
            }

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)
                .disabled(isWorking)

                Button(isWorking ? "正在验证与重置..." : "验证并安全重置", role: .destructive) {
                    performReset()
                }
                .buttonStyle(HTPrimaryButtonStyle(palette: p, role: .error))
                .disabled(!canReset || isWorking)
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(p.surface.swiftUIColor)
    }

    @ViewBuilder
    private func completedView(backupURL: URL?, palette p: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(p.success.swiftUIColor)
                Text("凭据保险库已安全重置")
                    .font(themeManager.uiFont(sizeOffset: 4, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)
            }

            Text("已断开全部后台会话并清理主保险库。下次打开设置或连接 SSH 主机时可重新设置全局主密码。")
                .font(themeManager.uiFont(sizeOffset: -1))
                .foregroundStyle(p.text2.swiftUIColor)

            if let backupURL {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已自动保存原加密备份：")
                        .font(themeManager.uiFont(sizeOffset: -2, weight: .semibold))
                        .foregroundStyle(p.muted.swiftUIColor)
                    Text(backupURL.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(p.text.swiftUIColor)
                        .textSelection(.enabled)

                    Button("在 Finder 中显示备份") {
                        NSWorkspace.shared.activateFileViewerSelecting([backupURL])
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .pointingHandCursor()
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack {
                Spacer()
                Button("完成") {
                    dismiss()
                }
                .buttonStyle(HTPrimaryButtonStyle(palette: p))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(p.surface.swiftUIColor)
    }

    private var requiresMasterPasswordField: Bool {
        appState.isVaultUnlocked && !requireSystemAuthInstead
    }

    private func performReset() {
        errorMessage = nil
        isWorking = true
        let useSystem = requireSystemAuthInstead || !appState.isVaultUnlocked
        let passwordSnapshot = currentMasterPassword

        Task {
            do {
                let backupURL = try await appState.resetVaultSecurely(
                    currentMasterPassword: useSystem ? nil : passwordSnapshot,
                    requireSystemAuth: useSystem
                )
                isWorking = false
                currentMasterPassword = ""
                confirmPhrase = ""
                if let backupURL {
                    completedBackupURL = backupURL
                } else {
                    didCompleteWithoutBackup = true
                }
            } catch let bioErr as BiometricUnlockError where bioErr.isUserCancelled {
                isWorking = false
                errorMessage = nil
            } catch {
                isWorking = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// 从历史加密备份文件（`vault-*.bin.bak`）验证原主密码后无损恢复凭据（若当前已初始化保险库，需先强鉴权并清场断连防绕过）。
struct VaultRestoreBackupSheetView: View {
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var backups: [URL] = []
    @State private var selectedBackupURL: URL?
    @State private var currentMasterPassword: String = ""
    @State private var requireSystemAuthInstead = false
    @State private var masterPassword: String = ""
    @State private var isWorking = false
    @State private var errorMessage: String?

    private var needsCurrentVaultAuth: Bool {
        appState.isVaultInitialized
    }

    private var requiresCurrentMasterPasswordField: Bool {
        needsCurrentVaultAuth && appState.isVaultUnlocked && !requireSystemAuthInstead
    }

    private var canSubmit: Bool {
        selectedBackupURL != nil
            && !masterPassword.isEmpty
            && (!requiresCurrentMasterPasswordField || !currentMasterPassword.isEmpty)
            && !isWorking
    }

    var body: some View {
        let p = themeManager.palette

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("从加密备份恢复凭据")
                    .font(themeManager.uiFont(sizeOffset: 4, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)
                Spacer()
                Button("选择其他备份文件...") {
                    pickBackupFile()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .pointingHandCursor()
                .disabled(isWorking)
            }

            Text(
                needsCurrentVaultAuth
                    ? "当前已存在凭据保险库：恢复备份前将先验证当前身份并自动归档现有保险库，同时断开所有活动终端与 SFTP 连接以防绕过锁定。"
                    : "选择此前归档的 `.bak` 加密保险库并输入该备份对应的原主密码，验证通过后将无损恢复其中的全部服务器密码与私钥口令。"
            )
            .font(themeManager.uiFont(sizeOffset: -1))
            .foregroundStyle(p.text2.swiftUIColor)

            if backups.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "archivebox")
                        .font(.system(size: 24))
                        .foregroundStyle(p.muted.swiftUIColor)
                    Text("vault-backups 目录下暂无自动归档记录，可点击右上角选择外部备份文件。")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.muted.swiftUIColor)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(backups, id: \.self) { url in
                            let isSelected = selectedBackupURL == url
                            Button {
                                selectedBackupURL = url
                                errorMessage = nil
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "doc.zipper")
                                        .foregroundStyle(isSelected ? p.accent.swiftUIColor : p.muted.swiftUIColor)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(url.lastPathComponent)
                                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                                            .foregroundStyle(p.text.swiftUIColor)
                                        Text(backupMetadataSummary(for: url))
                                            .font(themeManager.uiFont(sizeOffset: -2))
                                            .foregroundStyle(p.muted.swiftUIColor)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .interactiveRowHover(
                                    isSelected: isSelected,
                                    selectedFill: p.sel.swiftUIColor,
                                    hoverFill: p.elev.swiftUIColor,
                                    cornerRadius: 7
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isWorking)
                        }
                    }
                    .padding(6)
                }
                .frame(height: 140)
                .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(p.border.swiftUIColor, lineWidth: 1)
                )
            }

            if needsCurrentVaultAuth {
                if requiresCurrentMasterPasswordField {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("1. 验证当前主密码")
                                .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                                .foregroundStyle(p.text.swiftUIColor)
                            Spacer()
                            if BiometricUnlockService.canAuthenticateDeviceOwner() {
                                Button("改用 macOS 系统密码验证") {
                                    requireSystemAuthInstead = true
                                    currentMasterPassword = ""
                                    errorMessage = nil
                                }
                                .buttonStyle(.plain)
                                .font(themeManager.uiFont(sizeOffset: -2))
                                .foregroundStyle(p.accent.swiftUIColor)
                                .pointingHandCursor()
                            }
                        }
                        NoAutoFillSecureField(
                            placeholder: "输入当前软件主密码",
                            text: $currentMasterPassword,
                            style: .roundedBorder,
                            autoFocus: true
                        )
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Image(systemName: "person.badge.key.fill")
                                .foregroundStyle(p.warning.swiftUIColor)
                            Text("1. 点击恢复后将调起 macOS 系统身份验证（本机开机密码或 Touch ID），以防止未授权替换当前保险库。")
                                .font(themeManager.uiFont(sizeOffset: -1))
                                .foregroundStyle(p.text.swiftUIColor)
                        }
                        if appState.isVaultUnlocked && requireSystemAuthInstead {
                            HStack {
                                Spacer()
                                Button("改用当前主密码验证") {
                                    requireSystemAuthInstead = false
                                    errorMessage = nil
                                }
                                .buttonStyle(.plain)
                                .font(themeManager.uiFont(sizeOffset: -2))
                                .foregroundStyle(p.accent.swiftUIColor)
                                .pointingHandCursor()
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                if needsCurrentVaultAuth {
                    Text("2. 输入所选备份对应的原主密码")
                        .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                        .foregroundStyle(p.text.swiftUIColor)
                }
                NoAutoFillSecureField(
                    placeholder: "输入该备份对应的原主密码",
                    text: $masterPassword,
                    style: .roundedBorder,
                    autoFocus: !needsCurrentVaultAuth,
                    onSubmit: restoreAction
                )
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.error.swiftUIColor)
            }

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)
                .disabled(isWorking)

                Button(isWorking ? "正在验证与恢复..." : "验证密码并恢复") {
                    restoreAction()
                }
                .buttonStyle(HTPrimaryButtonStyle(palette: p))
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
        .padding(22)
        .frame(width: 490)
        .background(p.surface.swiftUIColor)
        .interactiveDismissDisabled(isWorking)
        .onAppear {
            backups = appState.credentialVault.listVaultBackups()
            selectedBackupURL = backups.first
        }
    }

    private func backupMetadataSummary(for url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        if let modDate = attrs?[.modificationDate] as? Date {
            return "\(Self.dateFormatter.string(from: modDate)) · \(sizeText)"
        }
        return sizeText
    }

    private func pickBackupFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = appState.credentialVault.backupDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            if !backups.contains(url) {
                backups.insert(url, at: 0)
            }
            selectedBackupURL = url
            errorMessage = nil
        }
    }

    private func restoreAction() {
        guard canSubmit, let selectedBackupURL else { return }
        errorMessage = nil
        isWorking = true
        let useSystem = needsCurrentVaultAuth && (requireSystemAuthInstead || !appState.isVaultUnlocked)
        let currentPasswordSnapshot = currentMasterPassword
        let backupPasswordSnapshot = masterPassword

        Task {
            do {
                try await appState.restoreVaultFromBackup(
                    backupURL: selectedBackupURL,
                    backupMasterPassword: backupPasswordSnapshot,
                    currentMasterPassword: useSystem ? nil : currentPasswordSnapshot,
                    requireSystemAuth: useSystem
                )
                isWorking = false
                currentMasterPassword = ""
                masterPassword = ""
                dismiss()
            } catch let bioErr as BiometricUnlockError where bioErr.isUserCancelled {
                isWorking = false
                errorMessage = nil
            } catch {
                isWorking = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private static let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return fmt
    }()
}
