import HarmonyTermCore
import SwiftUI

/// 原生 SSH 认证弹窗（处理主机指纹确认、密码、私钥口令、2FA 与提示）。
struct AuthPromptSheet: View {
    let prompt: AskpassInteractivePrompt
    let themeManager: ThemeManager
    let onSubmit: (AskpassInteractiveAnswer) -> Void

    @State private var secretInput: String = ""
    @State private var shouldSave: Bool = true
    @FocusState private var isInputFocused: Bool

    var body: some View {
        let p = themeManager.palette

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.system(size: 20))
                    .foregroundStyle(iconColor(palette: p))

                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(themeManager.uiFont(sizeOffset: 3, weight: .semibold))
                        .foregroundStyle(p.text.swiftUIColor)
                    Text("\(prompt.sessionName) · \(prompt.sessionAddress)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(p.muted.swiftUIColor)
                }
                Spacer()
            }

            if prompt.isRetry {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(p.warning.swiftUIColor)
                    Text("已保存的凭据认证失败，请重新输入。")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.warning.swiftUIColor)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.warning.swiftUIColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            Text(prompt.promptText)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(p.text2.swiftUIColor)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.surface.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(p.border.swiftUIColor, lineWidth: 1)
                )

            if prompt.kind == .password || prompt.kind == .keyPassphrase || prompt.kind == .interactive {
                NoAutoFillSecureField(
                    placeholder: prompt.kind == .keyPassphrase
                        ? "输入私钥口令"
                        : (prompt.kind == .interactive ? "输入验证信息（不保存）" : "输入登录密码"),
                    text: $secretInput,
                    style: .roundedBorder,
                    autoFocus: true,
                    onSubmit: confirmInput
                )

                if prompt.canOfferSave {
                    Toggle("保存到凭据保险库（登录成功后生效）", isOn: $shouldSave)
                        .toggleStyle(.checkbox)
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.text2.swiftUIColor)
                }
            } else if prompt.kind == .twoFactor {
                TextField("输入动态验证码（不保存）", text: $secretInput)
                    .textFieldStyle(.roundedBorder)
                    .focused($isInputFocused)
                    .onSubmit {
                        confirmInput()
                    }
            }

            HStack {
                Spacer()

                if prompt.kind != .notice {
                    Button(prompt.kind == .confirm ? "拒绝" : "取消") {
                        onSubmit(AskpassInteractiveAnswer(approved: false))
                    }
                    .pointingHandCursor()
                    .keyboardShortcut(.cancelAction)
                }

                Button(confirmButtonTitle) {
                    confirmInput()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(HTPrimaryButtonStyle(palette: p))
                .disabled((prompt.kind == .password || prompt.kind == .keyPassphrase || prompt.kind == .twoFactor || prompt.kind == .interactive) && secretInput.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(p.bg.swiftUIColor)
        .onAppear {
            secretInput = ""
            shouldSave = prompt.canOfferSave
            DispatchQueue.main.async {
                isInputFocused = true
            }
        }
    }

    private var iconName: String {
        switch prompt.kind {
        case .confirm: return "checkmark.shield"
        case .notice: return "bell.badge"
        case .keyPassphrase: return "key.fill"
        case .password: return "lock.fill"
        case .twoFactor: return "number.square"
        case .interactive: return "person.badge.key.fill"
        }
    }

    private func iconColor(palette p: ThemePalette) -> Color {
        switch prompt.kind {
        case .confirm: return p.warning.swiftUIColor
        case .notice: return p.info.swiftUIColor
        default: return p.accent.swiftUIColor
        }
    }

    private var titleText: String {
        switch prompt.kind {
        case .confirm: return "确认主机指纹"
        case .notice: return "连接提示"
        case .keyPassphrase: return "输入私钥口令"
        case .password: return "SSH 密码验证"
        case .twoFactor: return "双重认证"
        case .interactive: return "SSH 交互验证"
        }
    }

    private var confirmButtonTitle: String {
        switch prompt.kind {
        case .confirm: return "信任并继续"
        case .notice: return "确定"
        default: return "确定"
        }
    }

    private func confirmInput() {
        switch prompt.kind {
        case .confirm, .notice:
            onSubmit(AskpassInteractiveAnswer(approved: true, secret: nil, shouldSave: false))
        case .password, .keyPassphrase, .twoFactor, .interactive:
            guard !secretInput.isEmpty else { return }
            onSubmit(
                AskpassInteractiveAnswer(
                    approved: true,
                    secret: secretInput,
                    shouldSave: prompt.canOfferSave && shouldSave
                )
            )
        }
    }
}
