import HarmonyTermCore
import SwiftUI

enum UnlockSheetMode: String, Identifiable {
    case setup
    case unlock
    case change

    var id: String { rawValue }
}

/// 整窗锁屏遮罩（保持后台 SSH 连接与传输不断，仅遮挡界面直到输入主密码解锁）。
struct LockScreenOverlayView: View {
    @Bindable var appState: AppState
    let themeManager: ThemeManager

    @State private var password: String = ""
    @State private var errorMessage: String?
    @State private var isConfirmingReset = false

    var body: some View {
        let p = themeManager.palette

        ZStack {
            p.bg.swiftUIColor.opacity(0.65)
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

                Button("忘记主密码？重置保险库...") {
                    isConfirmingReset = true
                }
                .buttonStyle(.plain)
                .font(themeManager.uiFont(sizeOffset: -2))
                .foregroundStyle(p.muted.swiftUIColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 5)
            }
            .padding(28)
            .frame(width: 360)
            .background(p.glass.swiftUIColor)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(p.glassBorder.swiftUIColor, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: p.bg.swiftUIColor.opacity(0.55), radius: 28, y: 12)
        }
        .onAppear {
            password = ""
            errorMessage = nil
        }
        .alert("确定重置凭据保险库？", isPresented: $isConfirmingReset) {
            Button("取消", role: .cancel) {}
            Button("重置保险库", role: .destructive) {
                appState.resetVault()
            }
        } message: {
            Text("重置将清空所有已保存的密码和私钥口令，但会保留你的会话列表与配置，且无法撤销。")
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

/// 主密码设置 / 解锁 / 修改弹窗（用于首次连接远程服务器或设置内管理）。
struct MasterPasswordSheetView: View {
    let mode: UnlockSheetMode
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var currentPassword: String = ""
    @State private var newPassword: String = ""
    @State private var confirmPassword: String = ""
    @State private var errorMessage: String?
    @State private var isConfirmingReset = false

    var body: some View {
        let p = themeManager.palette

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

            passwordFieldsSection

            if let errorMessage {
                Text(errorMessage)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.error.swiftUIColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                if mode == .unlock {
                    Button("重置保险库...") {
                        isConfirmingReset = true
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
                .buttonStyle(.borderedProminent)
                .pointingHandCursor()
            }
        }
        .padding(22)
        .frame(width: 420)
        .background(p.bg.swiftUIColor)
        .onAppear {
            currentPassword = ""
            newPassword = ""
            confirmPassword = ""
            errorMessage = nil
        }
        .alert("确定重置凭据保险库？", isPresented: $isConfirmingReset) {
            Button("取消", role: .cancel) {}
            Button("重置保险库", role: .destructive) {
                appState.resetVault()
                dismiss()
            }
        } message: {
            Text("重置将清空所有已保存的密码和私钥口令，但会保留你的会话列表与配置，且无法撤销。")
        }
    }

    @MainActor
    @ViewBuilder
    private var passwordFieldsSection: some View {
        VStack(spacing: 10) {
            if mode == .unlock || mode == .change {
                NoAutoFillSecureField(
                    placeholder: mode == .unlock ? "主密码" : "当前主密码",
                    text: $currentPassword,
                    style: .roundedBorder,
                    autoFocus: true,
                    onSubmit: mode == .unlock ? { submit() } : nil
                )
            }

            if mode == .setup || mode == .change {
                NoAutoFillSecureField(
                    placeholder: mode == .setup ? "设置主密码" : "新主密码",
                    text: $newPassword,
                    style: .roundedBorder,
                    autoFocus: mode == .setup
                )
                NoAutoFillSecureField(
                    placeholder: "确认主密码",
                    text: $confirmPassword,
                    style: .roundedBorder,
                    onSubmit: { submit() }
                )
            }
        }
    }

    private var titleText: String {
        switch mode {
        case .setup: return "设置软件全局主密码"
        case .unlock: return "解锁 HarmonyTerm"
        case .change: return "修改软件全局主密码"
        }
    }

    private var subtitleText: String {
        switch mode {
        case .setup:
            return "该主密码保护整个 HarmonyTerm 软件及所有保存的连接凭据，无需为单个服务器单独设置。"
        case .unlock:
            if appState.pendingDuplicateSessionAfterUnlock != nil {
                return "复制会话时需要同步已保存的密码或私钥口令，请先输入软件主密码解锁。"
            }
            return appState.pendingSessionAfterUnlock != nil
                ? "已开启软件全局锁定保护，输入软件主密码解锁后即可连接全部服务器。"
                : "输入软件全局主密码以恢复访问。"
        case .change:
            return "修改后将使用新的随机盐值重新加密软件凭据保险库。"
        }
    }

    private var actionButtonTitle: String {
        switch mode {
        case .setup: return "创建并解锁"
        case .unlock: return "解锁"
        case .change: return "保存修改"
        }
    }

    private func submit() {
        errorMessage = nil
        do {
            switch mode {
            case .setup:
                guard !newPassword.isEmpty else {
                    errorMessage = "主密码不能为空"
                    return
                }
                guard newPassword == confirmPassword else {
                    errorMessage = "两次输入的主密码不一致"
                    return
                }
                try appState.setupMasterPassword(newPassword)
                dismiss()

            case .unlock:
                guard !currentPassword.isEmpty else {
                    errorMessage = "请输入主密码"
                    return
                }
                try appState.unlockVault(masterPassword: currentPassword)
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
                dismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
