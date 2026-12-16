import AppKit
import HarmonyTermCore
import SwiftUI

enum UnlockSheetMode: String, Identifiable {
    case setup
    case unlock
    case change
    case recover
    case generateRecoveryKey

    var id: String { rawValue }
}

/// 整窗锁屏遮罩（保持后台 SSH 连接与传输不断，移除重置入口防锁屏绕过）。
struct LockScreenOverlayView: View {
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    var onPresentRecovery: (() -> Void)? = nil

    @State private var password: String = ""
    @State private var errorMessage: String?
    @State private var isShowingForgotPopover = false

    var body: some View {
        let p = themeManager.palette

        ZStack {
            Rectangle()
                .fill(.ultraThickMaterial)
                .overlay(p.bg.swiftUIColor.opacity(0.92))
                .ignoresSafeArea()

            VStack(spacing: 18) {
                Image(nsImage: AppIconRenderer.iconImage(for: themeManager.settings.theme, size: 128))
                    .resizable()
                    .frame(width: 64, height: 64)

                VStack(spacing: 4) {
                    Text("HarmonyTerm 已锁定")
                        .font(themeManager.uiFont(sizeOffset: 5, weight: .semibold))
                        .foregroundStyle(p.text.swiftUIColor)

                    Text("输入主密码以恢复界面并访问凭据保险库")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.muted.swiftUIColor)
                }

                NoAutoFillSecureField(
                    placeholder: "主密码",
                    text: $password,
                    style: .plain,
                    font: .monospacedSystemFont(ofSize: 13, weight: .regular),
                    textColor: p.text.nsColor,
                    autoFocus: true,
                    onSubmit: submitUnlock
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(p.accent.swiftUIColor.opacity(0.8), lineWidth: 1)
                )

                if let errorMessage {
                    Text(errorMessage)
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.error.swiftUIColor)
                }

                Button {
                    submitUnlock()
                } label: {
                    Text("解锁")
                        .font(themeManager.uiFont(weight: .medium))
                        .foregroundStyle(p.accentFg.swiftUIColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            LinearGradient(
                                colors: [p.accent.swiftUIColor, p.accent2.swiftUIColor],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .disabled(password.isEmpty)

                if appState.canUnlockWithTouchID {
                    Button {
                        Task {
                            do {
                                try await appState.unlockWithTouchID()
                            } catch let bioErr as BiometricUnlockError where bioErr.isUserCancelled {
                                errorMessage = nil
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    } label: {
                        Label("使用 Touch ID 解锁", systemImage: "touchid")
                            .font(themeManager.uiFont(weight: .medium))
                            .foregroundStyle(p.accent.swiftUIColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(p.border.swiftUIColor, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                }

                if appState.hasRecoveryKey {
                    Button("忘记主密码？使用恢复密钥重设...") {
                        if let onPresentRecovery {
                            onPresentRecovery()
                        } else {
                            appState.unlockSheetMode = .recover
                        }
                    }
                    .buttonStyle(.plain)
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.accent.swiftUIColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 5)
                } else {
                    Button("忘记主密码？") {
                        isShowingForgotPopover.toggle()
                    }
                    .buttonStyle(.plain)
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 5)
                    .popover(isPresented: $isShowingForgotPopover, arrowEdge: .bottom) {
                        Text("为保护后台运行中的 SSH 会话不被绕过，锁屏界面不提供直接清空保险库操作。\n\n该保险库尚未配置恢复密钥：如确认无法回忆主密码，请先退出应用重开，在「设置 → 安全 → 危险操作与加密备份」中通过 macOS 系统密码验证执行安全重置（会自动保留加密备份）。")
                            .font(themeManager.uiFont(sizeOffset: -1))
                            .foregroundStyle(p.text.swiftUIColor)
                            .padding(14)
                            .frame(width: 290)
                    }
                }
            }
            .padding(28)
            .frame(width: 360)
            .adaptiveGlassSurface(palette: p, cornerRadius: HTRadius.window)
            .shadow(color: p.bg.swiftUIColor.opacity(0.55), radius: 28, y: 12)
        }
        .onAppear {
            password = ""
            errorMessage = nil
        }
    }

    private func submitUnlock() {
        do {
            try appState.unlockVault(masterPassword: password)
            password = ""
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 主密码设置 / 解锁 / 修改 / 恢复密钥找回 / 生成恢复密钥弹窗。
struct MasterPasswordSheetView: View {
    let initialMode: UnlockSheetMode
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var activeMode: UnlockSheetMode
    @State private var currentPassword: String = ""
    @State private var newPassword: String = ""
    @State private var confirmPassword: String = ""
    @State private var recoveryKeyInput: String = ""
    @State private var errorMessage: String?

    @State private var revealedRecoveryKey: String?
    @State private var revealContextSubtitle: String = ""
    @State private var hasConfirmedSavedKey = false
    @State private var copiedFeedback = false
    @State private var exportStatusMessage: String?

    init(
        mode: UnlockSheetMode,
        appState: AppState,
        themeManager: ThemeManager
    ) {
        self.initialMode = mode
        self.appState = appState
        self.themeManager = themeManager
        self._activeMode = State(initialValue: mode)
    }

    var body: some View {
        let p = themeManager.palette

        Group {
            if let key = revealedRecoveryKey {
                recoveryKeyRevealView(key: key, palette: p)
            } else {
                formView(palette: p)
            }
        }
        .interactiveDismissDisabled(revealedRecoveryKey != nil && !hasConfirmedSavedKey)
    }

    @ViewBuilder
    private func formView(palette p: ThemePalette) -> some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: AppIconRenderer.iconImage(for: themeManager.settings.theme, size: 96))
                    .resizable()
                    .frame(width: 40, height: 40)

                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(themeManager.uiFont(sizeOffset: 4, weight: .semibold))
                        .foregroundStyle(p.text.swiftUIColor)
                    Text(subtitleText)
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.muted.swiftUIColor)
                }
                Spacer()
            }

            passwordFieldsSection(palette: p)

            if let errorMessage {
                Text(errorMessage)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.error.swiftUIColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                if activeMode == .unlock && appState.hasRecoveryKey {
                    Button("使用恢复密钥重设...") {
                        switchToRecoverMode()
                    }
                    .buttonStyle(.plain)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.accent.swiftUIColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 5)
                } else if activeMode == .recover && initialMode == .unlock {
                    Button("返回主密码解锁") {
                        activeMode = .unlock
                        errorMessage = nil
                    }
                    .buttonStyle(.plain)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 5)
                }

                Spacer()

                Button("取消") {
                    appState.cancelPendingUnlock()
                    dismiss()
                }
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)

                Button(actionButtonTitle) {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(HTPrimaryButtonStyle(palette: p))
            }
        }
        .padding(22)
        .frame(width: 440)
        .background(p.bg.swiftUIColor)
        .onAppear {
            currentPassword = ""
            newPassword = ""
            confirmPassword = ""
            recoveryKeyInput = ""
            errorMessage = nil
        }
    }

    @ViewBuilder
    private func recoveryKeyRevealView(key: String, palette p: ThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "key.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(p.accent.swiftUIColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("请妥善保存恢复密钥")
                        .font(themeManager.uiFont(sizeOffset: 4, weight: .semibold))
                        .foregroundStyle(p.text.swiftUIColor)
                    Text(revealContextSubtitle)
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.muted.swiftUIColor)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(key)
                    .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(p.text.swiftUIColor)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                    .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(p.border.swiftUIColor, lineWidth: 1)
                    )

                HStack(spacing: 10) {
                    Button {
                        copyRecoveryKey(key)
                    } label: {
                        Label(copiedFeedback ? "已复制（60 秒后自动清空）" : "复制恢复密钥", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.bordered)
                    .pointingHandCursor()

                    Button {
                        exportRecoveryKeyToFile(key)
                    } label: {
                        Label("导出到文本文件...", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)
                    .pointingHandCursor()

                    Spacer()
                }
            }

            if let exportStatusMessage {
                Text(exportStatusMessage)
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.success.swiftUIColor)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.error.swiftUIColor)
            }

            Toggle("我已妥善保存此恢复密钥（关闭后将无法再次查看）", isOn: $hasConfirmedSavedKey)
                .toggleStyle(.checkbox)
                .font(themeManager.uiFont(sizeOffset: -1))
                .foregroundStyle(p.text.swiftUIColor)

            HStack {
                Spacer()
                Button("完成") {
                    appState.unlockSheetMode = nil
                    dismiss()
                    appState.requestFocusActiveTerminal()
                }
                .buttonStyle(HTPrimaryButtonStyle(palette: p))
                .keyboardShortcut(.defaultAction)
                .disabled(!hasConfirmedSavedKey)
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(p.bg.swiftUIColor)
    }

    @MainActor
    @ViewBuilder
    private func passwordFieldsSection(palette p: ThemePalette) -> some View {
        VStack(spacing: 10) {
            if activeMode == .unlock || activeMode == .change || activeMode == .generateRecoveryKey {
                NoAutoFillSecureField(
                    placeholder: activeMode == .unlock ? "主密码" : "当前主密码",
                    text: $currentPassword,
                    style: .roundedBorder,
                    autoFocus: true,
                    onSubmit: (activeMode == .unlock || activeMode == .generateRecoveryKey) ? { submit() } : nil
                )
            }

            if activeMode == .recover {
                TextField(
                    "恢复密钥（如 HTRK-XXXX-XXXX-XXXX-XXXX-XXXX-XXXX）",
                    text: $recoveryKeyInput
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
            }

            if activeMode == .setup || activeMode == .change || activeMode == .recover {
                NoAutoFillSecureField(
                    placeholder: activeMode == .setup ? "设置主密码" : "新主密码",
                    text: $newPassword,
                    style: .roundedBorder,
                    autoFocus: activeMode == .setup
                )
                NoAutoFillSecureField(
                    placeholder: activeMode == .setup ? "确认主密码" : "确认新主密码",
                    text: $confirmPassword,
                    style: .roundedBorder,
                    onSubmit: { submit() }
                )
            }

            if activeMode == .generateRecoveryKey && appState.hasRecoveryKey {
                Text("注意：重新生成后，此前保存的旧恢复密钥将立即失效。")
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.warning.swiftUIColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var titleText: String {
        switch activeMode {
        case .setup: return "设置软件全局主密码"
        case .unlock: return "解锁 HarmonyTerm"
        case .change: return "修改软件全局主密码"
        case .recover: return "使用恢复密钥重设主密码"
        case .generateRecoveryKey: return appState.hasRecoveryKey ? "重新生成恢复密钥" : "生成恢复密钥"
        }
    }

    private var subtitleText: String {
        switch activeMode {
        case .setup:
            return "该主密码保护整个 HarmonyTerm 软件及所有保存的连接凭据，系统将同步生成一次性恢复密钥。"
        case .unlock:
            if appState.pendingDuplicateSessionAfterUnlock != nil {
                return "复制会话时需要同步已保存的密码或私钥口令，请先输入软件主密码解锁。"
            }
            return appState.pendingSessionAfterUnlock != nil
                ? "已开启软件全局锁定保护，输入软件主密码解锁后即可连接全部服务器。"
                : "输入软件全局主密码以恢复访问。"
        case .change:
            return "修改后将使用新的随机盐值重新加密主密码槽位，原有恢复密钥继续有效。"
        case .recover:
            return "输入保存的恢复密钥并设置新主密码，全部已保存的服务器密码与私钥口令将完整保留。"
        case .generateRecoveryKey:
            return "验证当前主密码后生成新的离线恢复密钥，用于主密码遗忘时无损找回。"
        }
    }

    private var actionButtonTitle: String {
        switch activeMode {
        case .setup: return "创建并生成恢复密钥"
        case .unlock: return "解锁"
        case .change: return "保存修改"
        case .recover: return "重设主密码并解锁"
        case .generateRecoveryKey: return "验证并生成"
        }
    }

    private func switchToRecoverMode() {
        currentPassword = ""
        newPassword = ""
        confirmPassword = ""
        recoveryKeyInput = ""
        errorMessage = nil
        activeMode = .recover
    }

    private func submit() {
        errorMessage = nil
        do {
            switch activeMode {
            case .setup:
                guard !newPassword.isEmpty else {
                    errorMessage = "主密码不能为空"
                    return
                }
                guard newPassword == confirmPassword else {
                    errorMessage = "两次输入的主密码不一致"
                    return
                }
                let generatedKey = try appState.setupMasterPassword(newPassword)
                presentReveal(
                    key: generatedKey,
                    subtitle: "以后忘记主密码时，可使用此密钥无损重设主密码而不丢失任何凭据。"
                )

            case .unlock:
                guard !currentPassword.isEmpty else {
                    errorMessage = "请输入主密码"
                    return
                }
                try appState.unlockVault(masterPassword: currentPassword)
                currentPassword = ""
                dismiss()

            case .change:
                guard !currentPassword.isEmpty, !newPassword.isEmpty else {
                    errorMessage = "请输入当前主密码和新主密码"
                    return
                }
                guard newPassword == confirmPassword else {
                    errorMessage = "两次输入的新主密码不一致"
                    return
                }
                try appState.changeMasterPassword(current: currentPassword, new: newPassword)
                currentPassword = ""
                newPassword = ""
                confirmPassword = ""
                dismiss()

            case .recover:
                guard !recoveryKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    errorMessage = "请输入恢复密钥"
                    return
                }
                guard !newPassword.isEmpty else {
                    errorMessage = "新主密码不能为空"
                    return
                }
                guard newPassword == confirmPassword else {
                    errorMessage = "两次输入的新主密码不一致"
                    return
                }
                let rotatedKey = try appState.recoverMasterPassword(
                    recoveryKey: recoveryKeyInput,
                    newMasterPassword: newPassword
                )
                presentReveal(
                    key: rotatedKey,
                    subtitle: "主密码已无损重设，所有已保存凭据均已保留。旧恢复密钥已失效，请保存本次新密钥。"
                )

            case .generateRecoveryKey:
                guard !currentPassword.isEmpty else {
                    errorMessage = "请输入当前主密码"
                    return
                }
                let generatedKey = try appState.generateRecoveryKey(currentMasterPassword: currentPassword)
                presentReveal(
                    key: generatedKey,
                    subtitle: "请将其保存到 Apple 密码或离线备忘录；关闭窗口后将无法再次查看。"
                )
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func presentReveal(key: String, subtitle: String) {
        currentPassword = ""
        newPassword = ""
        confirmPassword = ""
        recoveryKeyInput = ""
        hasConfirmedSavedKey = false
        copiedFeedback = false
        exportStatusMessage = nil
        revealContextSubtitle = subtitle
        revealedRecoveryKey = key
    }

    private func copyRecoveryKey(_ key: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(key, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pb.writeObjects([item])
        let expectedChangeCount = pb.changeCount
        copiedFeedback = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            if NSPasteboard.general.changeCount == expectedChangeCount {
                NSPasteboard.general.clearContents()
            }
        }
    }

    private func exportRecoveryKeyToFile(_ key: String) {
        errorMessage = nil
        exportStatusMessage = nil

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "HarmonyTerm-Recovery-Key.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let content = """
        HarmonyTerm 凭据保险库恢复密钥（Recovery Key）
        ================================================

        恢复密钥：\(key)

        说明：
        1. 此密钥仅在忘记 HarmonyTerm 软件主密码时用于无损重设主密码。
        2. 请妥善保管在加密密码管理器或安全离线位置，切勿泄露给他人。
        """
        let data = Data(content.utf8)
        do {
            try SafeJSONBackup.writePrivateFileAtomically(
                data: data,
                to: url,
                excludeFromBackup: true,
                restrictParentDirectory: false
            )
            exportStatusMessage = "已安全导出到：\(url.lastPathComponent)（权限 0600，已排除 Time Machine）"
        } catch {
            errorMessage = "导出恢复密钥失败：\(error.localizedDescription)"
        }
    }
}
