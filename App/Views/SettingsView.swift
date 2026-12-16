import AppKit
import HarmonyTermCore
import SwiftUI

/// 设置窗口（5 个标签页：外观、终端、连接、安全、关于与更新；锁屏期间同步锁定以防绕过）。
struct SettingsView: View {
    @Bindable var appState: AppState
    @Bindable var themeManager: ThemeManager
    @State private var lockScreenModalMode: UnlockSheetMode?

    var body: some View {
        ZStack {
            TabView {
                AppearanceSettingsTab(themeManager: themeManager)
                    .tabItem {
                        Label("外观", systemImage: "paintpalette")
                    }

                TerminalSettingsTab(themeManager: themeManager)
                    .tabItem {
                        Label("终端", systemImage: "terminal")
                    }

                ConnectionSettingsTab(themeManager: themeManager)
                    .tabItem {
                        Label("连接", systemImage: "network")
                    }

                SecuritySettingsTab(appState: appState, themeManager: themeManager)
                    .tabItem {
                        Label("安全", systemImage: "lock.shield")
                    }

                AboutUpdateView(themeManager: themeManager, appState: appState, showCloseButton: false)
                    .tabItem {
                        Label("关于与更新", systemImage: "info.circle")
                    }
            }
            .disabled(appState.isScreenLocked)
            .allowsHitTesting(!appState.isScreenLocked)

            if appState.isScreenLocked {
                LockScreenOverlayView(appState: appState, themeManager: themeManager) {
                    lockScreenModalMode = .recover
                }
            }
        }
        .frame(width: 620, height: 530)
        .preferredColorScheme(themeManager.preferredColorScheme)
        .sheet(item: $lockScreenModalMode) { mode in
            MasterPasswordSheetView(mode: mode, appState: appState, themeManager: themeManager)
        }
    }
}

private struct AppearanceSettingsTab: View {
    @Bindable var themeManager: ThemeManager
    private let availableFamilies = ["系统默认"] + NSFontManager.shared.availableFontFamilies.sorted()

    var body: some View {
        let p = themeManager.palette

        Form {
            Section("主题色系（切换后 Dock 图标同步跟随）") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(ThemeID.allCases) { themeID in
                        ThemePreviewCardButton(
                            themeID: themeID,
                            selected: themeManager.settings.theme == themeID,
                            palette: p,
                            themeManager: themeManager
                        ) {
                            themeManager.settings.theme = themeID
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section("明暗模式") {
                Picker("外观模式", selection: $themeManager.settings.appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("软件字体") {
                Picker("界面字体", selection: uiFontBinding) {
                    ForEach(availableFamilies, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }

                Stepper(
                    "界面字号：\(Int(themeManager.settings.fonts.uiFontSize)) pt",
                    value: $themeManager.settings.fonts.uiFontSize,
                    in: 11 ... 18,
                    step: 1
                )
            }
        }
        .formStyle(.grouped)
    }

    private var uiFontBinding: Binding<String> {
        Binding(
            get: { themeManager.settings.fonts.uiFontName ?? "系统默认" },
            set: { newVal in
                themeManager.settings.fonts.uiFontName = (newVal == "系统默认") ? nil : newVal
            }
        )
    }
}

private struct TerminalSettingsTab: View {
    @Bindable var themeManager: ThemeManager
    private let monospaceFamilies: [String] = {
        let mgr = NSFontManager.shared
        let families = mgr.availableFontFamilies.filter { family in
            guard let font = NSFont(name: family, size: 13) else { return false }
            return mgr.traits(of: font).contains(.fixedPitchFontMask)
        }
        return ["SF Mono（系统默认）"] + families.sorted()
    }()

    var body: some View {
        let p = themeManager.palette

        Form {
            Section("终端与编辑器字体") {
                Picker("等宽字体", selection: terminalFontBinding) {
                    ForEach(monospaceFamilies, id: \.self) { family in
                        Text(family).tag(family)
                    }
                }

                Stepper(
                    "字体大小：\(Int(themeManager.settings.fonts.terminalFontSize)) pt",
                    value: $themeManager.settings.fonts.terminalFontSize,
                    in: 10 ... 28,
                    step: 1
                )

                HStack {
                    Text("行高倍数：\(String(format: "%.2f", themeManager.settings.fonts.terminalLineHeight))")
                    Spacer()
                    Slider(value: $themeManager.settings.fonts.terminalLineHeight, in: 1.0 ... 1.8, step: 0.05)
                        .frame(width: 200)
                }
            }

            Section("交互与安全") {
                Toggle("SSH 粘贴多行内容前弹窗确认", isOn: $themeManager.settings.confirmMultilinePaste)
                Toggle("终端选中文字后自动复制到剪贴板", isOn: $themeManager.settings.copyOnSelect)
                Toggle("将 Option 键作为 Meta (Esc+) 发送", isOn: $themeManager.settings.optionAsMetaKey)
            }

            Section("提示符目录精简") {
                Picker("深目录精简层级", selection: $themeManager.settings.promptDirectoryTrimOption) {
                    ForEach(PromptDirectoryTrimOption.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }

                Text("新建或重连终端时自动生效（远端 Bash 使用原生 PROMPT_DIRTRIM 并保留服务器 MOTD 欢迎与更新信息，本地 Zsh 自动精简），不会向正在运行的终端自动发送命令。若遇到受限堡垒机或网络设备，会自动回退为标准登录；也可在单个会话中单独关闭，或在终端底部状态栏立即应用到当前窗口。")
                    .font(themeManager.uiFont(sizeOffset: -2))
                    .foregroundStyle(p.muted.swiftUIColor)
            }

            Section("远程编辑器") {
                Toggle("保存覆盖前自动创建 .bak 备份", isOn: $themeManager.settings.editorCreateBackupOnSave)
            }
        }
        .formStyle(.grouped)
    }

    private var terminalFontBinding: Binding<String> {
        Binding(
            get: { themeManager.settings.fonts.terminalFontName ?? "SF Mono（系统默认）" },
            set: { newVal in
                themeManager.settings.fonts.terminalFontName = (newVal == "SF Mono（系统默认）") ? nil : newVal
            }
        )
    }
}

private struct ConnectionSettingsTab: View {
    @Bindable var themeManager: ThemeManager

    var body: some View {
        Form {
            Section("全局默认保活参数") {
                Stepper(
                    "ServerAliveInterval：\(themeManager.settings.defaultKeepAlive.serverAliveInterval) 秒（0 为关闭）",
                    value: $themeManager.settings.defaultKeepAlive.serverAliveInterval,
                    in: 0 ... 600,
                    step: 10
                )

                Stepper(
                    "ServerAliveCountMax：\(themeManager.settings.defaultKeepAlive.serverAliveCountMax) 次",
                    value: $themeManager.settings.defaultKeepAlive.serverAliveCountMax,
                    in: 1 ... 20
                )

                Stepper(
                    "ControlPersist：\(themeManager.settings.defaultKeepAlive.controlPersistSeconds) 秒",
                    value: $themeManager.settings.defaultKeepAlive.controlPersistSeconds,
                    in: 0 ... 3600,
                    step: 60
                )
            }

            Section("断线重连与防闲置") {
                Toggle("SSH 异常断线后自动重连（最多 5 次）", isOn: $themeManager.settings.autoReconnect)

                Toggle("默认开启防闲置主动输入（应对服务器 TMOUT）", isOn: $themeManager.settings.defaultKeepAlive.antiIdleEnabled)

                if themeManager.settings.defaultKeepAlive.antiIdleEnabled {
                    Stepper(
                        "防闲置间隔：\(themeManager.settings.defaultKeepAlive.antiIdleIntervalSeconds) 秒",
                        value: $themeManager.settings.defaultKeepAlive.antiIdleIntervalSeconds,
                        in: 30 ... 1800,
                        step: 30
                    )
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct SecuritySettingsTab: View {
    @Bindable var appState: AppState
    @Bindable var themeManager: ThemeManager
    @State private var localModalMode: UnlockSheetMode?
    @State private var isPresentingSecureReset = false
    @State private var isPresentingRestoreBackup = false
    @State private var isConfirmingStoreUnlock = false
    @State private var isDangerZoneExpanded = false

    var body: some View {
        let p = themeManager.palette

        Form {
            if appState.hasWriteLockedStore {
                Section("配置文件写保护") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(p.error.swiftUIColor)
                            Text("部分配置文件因加载解析失败已进入写保护，暂停写入以防覆盖原数据。")
                                .font(themeManager.uiFont(sizeOffset: -1))
                                .foregroundStyle(p.text.swiftUIColor)
                        }
                        Text("损坏文件已自动留存为 `.corrupt-*` 或偏好备份；确认后可解除写保护并重新保存当前内存中的会话与设置。")
                            .font(themeManager.uiFont(sizeOffset: -2))
                            .foregroundStyle(p.muted.swiftUIColor)
                        Button("解除写保护并恢复保存") {
                            isConfirmingStoreUnlock = true
                        }
                        .buttonStyle(.bordered)
                        .pointingHandCursor()
                    }
                    .padding(.vertical, 2)
                }
            }

            Section("软件全局密码锁") {
                HStack {
                    Text("当前状态")
                    Spacer()
                    Text(vaultStatusText)
                        .foregroundStyle(vaultStatusColor(palette: p))
                }

                HStack(spacing: 10) {
                    if !appState.isVaultInitialized {
                        Button("开启全局主密码...") {
                            localModalMode = .setup
                        }
                        .buttonStyle(HTPrimaryButtonStyle(palette: p))
                    } else {
                        if appState.isVaultUnlocked {
                            Button("立即锁定软件") {
                                appState.lockApp()
                            }
                            .pointingHandCursor()
                            Button("修改主密码...") {
                                localModalMode = .change
                            }
                            .pointingHandCursor()
                        } else {
                            Button("解锁软件...") {
                                localModalMode = .unlock
                            }
                            .buttonStyle(HTPrimaryButtonStyle(palette: p))
                        }
                        Spacer()
                    }
                }
            }

            if appState.isVaultInitialized {
                Section("恢复密钥（忘密码无损找回）") {
                    HStack {
                        Text("配置状态")
                        Spacer()
                        Text(appState.hasRecoveryKey ? "已配置（可无损重设主密码）" : "未配置（建议立即生成）")
                            .foregroundStyle(appState.hasRecoveryKey ? p.success.swiftUIColor : p.warning.swiftUIColor)
                    }

                    HStack(spacing: 10) {
                        Button(appState.hasRecoveryKey ? "重新生成恢复密钥..." : "立即生成恢复密钥...") {
                            localModalMode = .generateRecoveryKey
                        }
                        .pointingHandCursor()

                        if !appState.isVaultUnlocked && appState.hasRecoveryKey {
                            Button("使用恢复密钥重设主密码...") {
                                localModalMode = .recover
                            }
                            .buttonStyle(.bordered)
                            .pointingHandCursor()
                        }
                    }

                    Text("恢复密钥使用独立的双层密钥槽位保护；忘记主密码时可通过恢复密钥无损重设新主密码，全部已保存密码与私钥口令均完整保留。")
                        .font(themeManager.uiFont(sizeOffset: -2))
                        .foregroundStyle(p.muted.swiftUIColor)
                }
            }

            Section("自动锁定") {
                Picker("自动锁定时间", selection: $themeManager.settings.autoLockOption) {
                    ForEach(AutoLockOption.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.menu)

                Text(
                    themeManager.settings.autoLockOption == .never
                        ? "已选择不自动锁定；你仍可随时按 ⌘⇧L 或点击侧栏锁图标手动锁定软件。全局主密码针对整个 HarmonyTerm 生效，锁屏期间保持已有 SSH 连接与任务持续运行。"
                        : "全局主密码针对整个 HarmonyTerm 生效。无操作超过所选时长、系统睡眠或系统锁屏后自动锁定软件界面，并保持已有 SSH 连接与任务持续运行，解锁后不会重连。"
                )
                .font(themeManager.uiFont(sizeOffset: -2))
                .foregroundStyle(p.muted.swiftUIColor)
            }

            Section("Touch ID") {
                Toggle("锁屏后允许使用 Touch ID 快速解锁", isOn: $themeManager.settings.touchIDUnlockEnabled)
                    .disabled(!BiometricUnlockService.isAvailable())
                    .onChange(of: themeManager.settings.touchIDUnlockEnabled) { _, newValue in
                        if !newValue {
                            appState.clearTouchIDSecret()
                        }
                    }

                Text(
                    BiometricUnlockService.isAvailable()
                        ? "当前为本地签名版本：冷启动仍需输入主密码；锁定时通过纯内存临时密钥支持 Touch ID 快速恢复，锁屏期间保险库原始密钥已从内存清零。"
                        : "当前设备未配置或不支持 Touch ID 生物识别。"
                )
                .font(themeManager.uiFont(sizeOffset: -2))
                .foregroundStyle(p.muted.swiftUIColor)
            }

            Section("高级与备份") {
                DisclosureGroup("危险操作与加密备份", isExpanded: $isDangerZoneExpanded) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("重置前需验证当前主密码或 macOS 系统身份，并会强制断开全部终端/编辑器/SFTP 连接、自动保留原密文备份（.bak）。")
                            .font(themeManager.uiFont(sizeOffset: -2))
                            .foregroundStyle(p.muted.swiftUIColor)

                        HStack(spacing: 10) {
                            Button("从加密备份恢复...") {
                                isPresentingRestoreBackup = true
                            }
                            .pointingHandCursor()

                            Spacer()

                            if appState.isVaultInitialized {
                                Button("重置凭据保险库...", role: .destructive) {
                                    isPresentingSecureReset = true
                                }
                                .pointingHandCursor()
                            }
                        }
                    }
                    .padding(.top, 6)
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: appState.isScreenLocked) { _, locked in
            if locked {
                localModalMode = nil
                isPresentingSecureReset = false
                isPresentingRestoreBackup = false
                isConfirmingStoreUnlock = false
            }
        }
        .sheet(item: Binding(
            get: { appState.isScreenLocked ? nil : localModalMode },
            set: { localModalMode = $0 }
        )) { mode in
            MasterPasswordSheetView(mode: mode, appState: appState, themeManager: themeManager)
        }
        .sheet(isPresented: Binding(
            get: { !appState.isScreenLocked && isPresentingSecureReset },
            set: { isPresentingSecureReset = $0 }
        )) {
            VaultResetSheetView(appState: appState, themeManager: themeManager)
        }
        .sheet(isPresented: Binding(
            get: { !appState.isScreenLocked && isPresentingRestoreBackup },
            set: { isPresentingRestoreBackup = $0 }
        )) {
            VaultRestoreBackupSheetView(appState: appState, themeManager: themeManager)
        }
        .alert(
            "确认解除配置写保护并重置损坏文件？",
            isPresented: Binding(
                get: { !appState.isScreenLocked && isConfirmingStoreUnlock },
                set: { isConfirmingStoreUnlock = $0 }
            )
        ) {
            Button("确认解除并恢复保存", role: .destructive) {
                appState.unlockWriteLockedStoresAndResetCorrupted()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("损坏的原配置文件已自动保留为 `.corrupt-*` 备份文件。解除写保护后将移除无法解析的损坏文件，并允许重新保存当前会话与设置。")
        }
    }

    private var vaultStatusText: String {
        if !appState.isVaultInitialized { return "未设置主密码" }
        return appState.isVaultUnlocked ? "已解锁" : "已锁定"
    }

    private func vaultStatusColor(palette p: ThemePalette) -> Color {
        if !appState.isVaultInitialized { return p.muted.swiftUIColor }
        return appState.isVaultUnlocked ? p.success.swiftUIColor : p.warning.swiftUIColor
    }
}

private struct ThemePreviewCardButton: View {
    let themeID: ThemeID
    let selected: Bool
    let palette: ThemePalette
    let themeManager: ThemeManager
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        let p = palette
        let preview = ThemeCatalog.palette(for: themeID, isDark: themeManager.isDark)

        Button(action: action) {
            HStack(spacing: 10) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(preview.termbg.swiftUIColor)
                        .frame(width: 44, height: 34)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(preview.border.swiftUIColor, lineWidth: 1)
                        )

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(preview.error.swiftUIColor)
                                .frame(width: 4, height: 4)
                            Circle()
                                .fill(preview.warning.swiftUIColor)
                                .frame(width: 4, height: 4)
                            Circle()
                                .fill(preview.success.swiftUIColor)
                                .frame(width: 4, height: 4)
                        }
                        HStack(spacing: 3) {
                            Capsule()
                                .fill(preview.accent.swiftUIColor)
                                .frame(width: 12, height: 3)
                            Capsule()
                                .fill(preview.termfg.swiftUIColor.opacity(0.65))
                                .frame(width: 16, height: 3)
                        }
                        Capsule()
                            .fill(preview.accent2.swiftUIColor.opacity(0.75))
                            .frame(width: 22, height: 3)
                    }
                    .padding(6)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(themeID.displayName)
                        .font(themeManager.uiFont(weight: .medium))
                        .foregroundStyle(p.text.swiftUIColor)
                    Text(themeID.subtitle)
                        .font(themeManager.uiFont(sizeOffset: -2))
                        .foregroundStyle(p.muted.swiftUIColor)
                }

                Spacer()

                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(p.accent.swiftUIColor)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? p.sel.swiftUIColor : (isHovered ? p.elev.swiftUIColor : p.surface.swiftUIColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        selected ? p.accent.swiftUIColor : (isHovered ? p.accent.swiftUIColor.opacity(0.55) : p.border.swiftUIColor),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
        .pointingHandCursor()
    }
}
