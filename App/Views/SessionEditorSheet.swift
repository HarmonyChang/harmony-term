import AppKit
import HarmonyTermCore
import SwiftUI

/// 新建 / 编辑会话表单。
struct SessionEditorSheet: View {
    let existingSession: Session?
    let defaultKeepAlive: KeepAliveConfig
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    let onSave: (Session, SessionCredentials?, Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    private static let newGroupSentinel = "__harmony_new_group__"

    @State private var name: String = ""
    @State private var group: String = ""
    @State private var selectedGroupTag: String = ""
    @State private var newlyCreatedGroups: [String] = []
    @State private var isPresentingNewGroupAlert = false
    @State private var newGroupDraft: String = ""
    @State private var protocolType: SessionProtocol = .ssh
    @State private var host: String = ""
    @State private var portText: String = "22"
    @State private var username: String = ""
    @State private var authMethod: AuthMethod = .privateKey
    @State private var identityFilePath: String = ""
    @State private var hostKeyPolicy: HostKeyPolicy = .acceptNew
    @State private var proxyJump: String = ""

    @State private var shellPath: String = "/bin/zsh"
    @State private var shellArgumentsText: String = "-l"
    @State private var workingDirectory: String = "~"
    @State private var promptTrimTag: Int = -1

    @State private var isFavorite: Bool = false
    @State private var overrideKeepAlive: Bool = false
    @State private var serverAliveInterval: Int = 30
    @State private var serverAliveCountMax: Int = 4
    @State private var controlPersistSeconds: Int = 600
    @State private var antiIdleEnabled: Bool = false
    @State private var antiIdleIntervalSeconds: Int = 240
    @State private var passwordInput: String = ""
    @State private var passphraseInput: String = ""
    @State private var clearSavedCredentials = false
    @State private var hasSavedPassword = false
    @State private var hasSavedPassphrase = false
    @State private var localUnlockMode: UnlockSheetMode?
    @State private var isShowingProxyJumpHelp = false
    @State private var validationError: String?

    var body: some View {
        let p = themeManager.palette

        VStack(spacing: 0) {
            HStack {
                Text(existingSession == nil ? "新建会话" : "编辑会话")
                    .font(themeManager.uiFont(sizeOffset: 4, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)
                Spacer()
                Toggle("收藏", isOn: $isFavorite)
                    .toggleStyle(.checkbox)
                    .foregroundStyle(p.text2.swiftUIColor)
            }
            .padding(18)

            Divider()

            Form {
                Section("基本信息") {
                    Picker("协议类型", selection: $protocolType) {
                        ForEach(SessionProtocol.allCases, id: \.self) { proto in
                            Text(proto.displayName).tag(proto)
                        }
                    }
                    .pickerStyle(.segmented)

                    TextField("会话名称", text: $name, prompt: Text("留空则使用主机地址"))
                    Picker("分组", selection: $selectedGroupTag) {
                        Text("未分组").tag("")
                        if !availableGroupNames.isEmpty {
                            Divider()
                            ForEach(availableGroupNames, id: \.self) { groupName in
                                Text(groupName).tag(groupName)
                            }
                        }
                        Divider()
                        Text("新建分组...").tag(Self.newGroupSentinel)
                    }
                }

                if protocolType == .ssh {
                    Section("SSH 连接与认证") {
                        TextField("主机地址", text: $host, prompt: Text("IP 或域名"))
                        TextField("端口", text: $portText, prompt: Text("22"))
                        TextField("用户名", text: $username, prompt: Text("如 root"))

                        Picker("认证方式", selection: $authMethod) {
                            ForEach(AuthMethod.allCases, id: \.self) { method in
                                Text(method.displayName).tag(method)
                            }
                        }

                        authCredentialsBlock(palette: p)

                        Picker("主机指纹校验", selection: $hostKeyPolicy) {
                            ForEach(HostKeyPolicy.allCases, id: \.self) { policy in
                                Text(policy.displayName).tag(policy)
                            }
                        }

                        LabeledContent {
                            HStack(spacing: 6) {
                                TextField("", text: $proxyJump, prompt: Text("可选，如 user@bastion:22"))
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)

                                if !jumpHostCandidates.isEmpty {
                                    Menu {
                                        ForEach(jumpHostCandidates) { candidate in
                                            Button {
                                                proxyJump = Self.proxyJumpSpec(for: candidate)
                                            } label: {
                                                Text("\(candidate.name.isEmpty ? candidate.displayAddress : candidate.name) (\(Self.proxyJumpSpec(for: candidate)))")
                                            }
                                        }
                                        if !proxyJump.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            Divider()
                                            Button("清空跳板机") {
                                                proxyJump = ""
                                            }
                                        }
                                    } label: {
                                        Text("选择会话")
                                    }
                                    .controlSize(.small)
                                    .fixedSize()
                                    .accessibilityLabel("从已保存会话选择跳板机")
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text("跳板机")
                                Button {
                                    isShowingProxyJumpHelp.toggle()
                                } label: {
                                    Image(systemName: "questionmark.circle")
                                        .font(.system(size: 12))
                                        .foregroundStyle(p.muted.swiftUIColor)
                                        .padding(3)
                                }
                                .buttonStyle(.plain)
                                .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 999)
                                .accessibilityLabel("跳板机配置说明")
                                .help("对应 OpenSSH ProxyJump (-J)，可选，如 user@bastion:22")
                                .popover(isPresented: $isShowingProxyJumpHelp, arrowEdge: .trailing) {
                                    Text("对应 OpenSSH ProxyJump (-J)，用于通过中转主机连接目标服务器。\n示例：user@bastion:22 或 host1,host2")
                                        .font(themeManager.uiFont(sizeOffset: -1))
                                        .foregroundStyle(p.text.swiftUIColor)
                                        .padding(12)
                                        .frame(width: 260)
                                }
                            }
                        }
                    }
                } else {
                    Section("本地终端") {
                        TextField("Shell 路径", text: $shellPath, prompt: Text("/bin/zsh"))
                        TextField("启动参数", text: $shellArgumentsText, prompt: Text("空格分隔，如 -l"))
                        LabeledContent("工作目录") {
                            HStack(spacing: 8) {
                                TextField("", text: $workingDirectory, prompt: Text("如 ~"))
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                Button("选择...") {
                                    pickWorkingDirectory()
                                }
                                .controlSize(.small)
                                .pointingHandCursor()
                            }
                        }
                    }
                }

                if protocolType == .ssh {
                    Section("保活配置") {
                        Toggle("覆盖全局保活配置", isOn: $overrideKeepAlive)
                        if overrideKeepAlive {
                            Stepper("心跳间隔：\(serverAliveInterval) 秒", value: $serverAliveInterval, in: 0 ... 600, step: 10)
                            Stepper("最大丢失次数：\(serverAliveCountMax)", value: $serverAliveCountMax, in: 1 ... 20)
                            Stepper("ControlPersist：\(controlPersistSeconds) 秒", value: $controlPersistSeconds, in: 0 ... 3600, step: 60)
                            Toggle("防闲置主动输入（应对服务器 TMOUT）", isOn: $antiIdleEnabled)
                            if antiIdleEnabled {
                                Stepper("防闲置间隔：\(antiIdleIntervalSeconds) 秒", value: $antiIdleIntervalSeconds, in: 30 ... 1800, step: 30)
                            }
                        }
                    }
                }

                Section("终端提示符") {
                    Picker("深目录精简", selection: $promptTrimTag) {
                        Text("跟随全局设置").tag(-1)
                        Divider()
                        Text("关闭（完整目录 / 兼容堡垒机）").tag(0)
                        Text("保留 1 级（.../当前目录）").tag(1)
                        Text("保留 2 级（.../上级/当前）").tag(2)
                        Text("保留 3 级（.../上上级/上级/当前）").tag(3)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(p.surface.swiftUIColor)

            if let validationError {
                Text(validationError)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.error.swiftUIColor)
                    .padding(.horizontal, 18)
                    .padding(.top, 6)
            }

            Divider()

            HStack {
                Button("取消") {
                    dismiss()
                }
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("保存") {
                    saveAction()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(HTPrimaryButtonStyle(palette: p))
            }
            .padding(16)
        }
        .frame(width: 500, height: 560)
        .background(p.bg.swiftUIColor)
        .onAppear(perform: populateInitialValues)
        .sheet(item: $localUnlockMode) { mode in
            MasterPasswordSheetView(mode: mode, appState: appState, themeManager: themeManager)
        }
        .onChange(of: selectedGroupTag) { _, newValue in
            if newValue == Self.newGroupSentinel {
                let current = group.trimmingCharacters(in: .whitespacesAndNewlines)
                selectedGroupTag = (current == "未分组" || current == "收藏") ? "" : current
                newGroupDraft = ""
                isPresentingNewGroupAlert = true
            } else {
                group = newValue
            }
        }
        .alert("新建分组", isPresented: $isPresentingNewGroupAlert) {
            TextField("请输入分组名称（如 生产环境）", text: $newGroupDraft)
            Button("取消", role: .cancel) {
                newGroupDraft = ""
            }
            Button("确定") {
                commitNewGroupDraft()
            }
        } message: {
            Text("新建的分组会自动选中并应用到当前会话。")
        }
        .onChange(of: appState.isVaultUnlocked) { _, _ in
            refreshCredentialState()
            validationError = nil
        }
        .onChange(of: authMethod) { _, _ in
            validationError = nil
        }
        .onChange(of: host) { _, _ in
            validationError = nil
        }
        .onChange(of: portText) { _, _ in
            validationError = nil
        }
        .onChange(of: identityFilePath) { _, _ in
            validationError = nil
        }
        .onChange(of: passwordInput) { _, _ in
            validationError = nil
        }
        .onChange(of: username) { _, _ in
            validationError = nil
        }
        .onChange(of: proxyJump) { _, _ in
            validationError = nil
        }
    }

    @ViewBuilder
    private func authCredentialsBlock(palette p: ThemePalette) -> some View {
        switch authMethod {
        case .privateKey:
            LabeledContent("私钥路径") {
                HStack(spacing: 8) {
                    TextField("", text: $identityFilePath, prompt: Text("如 ~/.ssh/id_ed25519"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                    Button("选择...") {
                        pickIdentityFile()
                    }
                    .controlSize(.small)
                    .pointingHandCursor()
                }
            }

            if appState.isVaultUnlocked {
                LabeledContent("私钥口令") {
                    NoAutoFillSecureField(
                        placeholder: hasSavedPassphrase && !clearSavedCredentials ? "已保存（留空保持不变）" : "无口令可留空",
                        text: $passphraseInput,
                        style: .groupedForm
                    )
                }
                if hasSavedPassphrase && !clearSavedCredentials {
                    clearCredentialsButton
                }
            } else if appState.isVaultInitialized {
                HStack(spacing: 8) {
                    Text("软件全局密码锁已锁定，解锁后可设置或修改私钥口令")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.muted.swiftUIColor)
                    Spacer()
                    Button("解锁软件...") {
                        localUnlockMode = .unlock
                    }
                    .pointingHandCursor()
                }
            } else {
                HStack(spacing: 8) {
                    Text("私钥口令为选填；如需记住带口令私钥的口令，可先开启软件全局密码锁")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.muted.swiftUIColor)
                    Spacer()
                    Button("开启全局密码锁...") {
                        localUnlockMode = .setup
                    }
                    .pointingHandCursor()
                }
            }

        case .password:
            if appState.isVaultUnlocked {
                LabeledContent("登录密码") {
                    NoAutoFillSecureField(
                        placeholder: hasSavedPassword && !clearSavedCredentials ? "已保存（留空保持不变）" : "必填",
                        text: $passwordInput,
                        style: .groupedForm
                    )
                }
                if hasSavedPassword && !clearSavedCredentials {
                    clearCredentialsButton
                }
            } else if appState.isVaultInitialized {
                HStack(spacing: 8) {
                    if canReuseLockedPasswordCredential {
                        Text("全局密码锁已锁定（将保留原有密码设置，解锁后可查看或修改）")
                            .font(themeManager.uiFont(sizeOffset: -1))
                            .foregroundStyle(p.muted.swiftUIColor)
                        Spacer()
                        Button("解锁软件...") {
                            localUnlockMode = .unlock
                        }
                        .pointingHandCursor()
                    } else {
                        Text("认证方式为密码时必须填写登录密码，请先解锁软件全局密码锁")
                            .font(themeManager.uiFont(sizeOffset: -1))
                            .foregroundStyle(p.warning.swiftUIColor)
                        Spacer()
                        Button("解锁软件...") {
                            localUnlockMode = .unlock
                        }
                        .buttonStyle(HTPrimaryButtonStyle(palette: p, compact: true))
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Text("登录密码将由软件全局密码锁加密保存，请先开启软件全局密码锁")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.warning.swiftUIColor)
                    Spacer()
                    Button("开启全局密码锁...") {
                        localUnlockMode = .setup
                    }
                    .buttonStyle(HTPrimaryButtonStyle(palette: p, compact: true))
                }
            }

        case .agent:
            Text("使用本机 SSH Agent 认证，无需填写密码或私钥路径")
                .font(themeManager.uiFont(sizeOffset: -1))
                .foregroundStyle(p.muted.swiftUIColor)
        }
    }

    private var jumpHostCandidates: [Session] {
        appState.sessions.filter { candidate in
            candidate.protocolType == .ssh
                && candidate.id != existingSession?.id
                && !candidate.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func proxyJumpSpec(for session: Session) -> String {
        let trimmedHost = session.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedHost = (trimmedHost.contains(":") && !trimmedHost.hasPrefix("[")) ? "[\(trimmedHost)]" : trimmedHost
        let trimmedUser = session.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = trimmedUser.isEmpty ? formattedHost : "\(trimmedUser)@\(formattedHost)"
        return session.port == 22 ? prefix : "\(prefix):\(session.port)"
    }

    private var availableGroupNames: [String] {
        var combined = Set(SessionStore.existingGroupNames(from: appState.sessions))
        for item in newlyCreatedGroups {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed != "未分组", trimmed != "收藏" {
                combined.insert(trimmed)
            }
        }
        let current = group.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty, current != "未分组", current != "收藏" {
            combined.insert(current)
        }
        return combined.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func commitNewGroupDraft() {
        let trimmed = newGroupDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        newGroupDraft = ""
        guard !trimmed.isEmpty else { return }
        if trimmed == "未分组" {
            group = ""
            selectedGroupTag = ""
            validationError = nil
            return
        }
        if trimmed == "收藏" {
            validationError = "「收藏」为系统保留分组名称，请使用其他分组名"
            return
        }
        if !newlyCreatedGroups.contains(trimmed) {
            newlyCreatedGroups.append(trimmed)
        }
        group = trimmed
        selectedGroupTag = trimmed
        validationError = nil
    }

    private var clearCredentialsButton: some View {
        Button("清除已保存凭据", role: .destructive) {
            clearSavedCredentials = true
            passwordInput = ""
            passphraseInput = ""
            validationError = nil
        }
        .pointingHandCursor()
    }

    private var canReuseLockedPasswordCredential: Bool {
        guard let existingSession else { return false }
        return existingSession.protocolType == .ssh
            && existingSession.authMethod == .password
            && appState.isVaultInitialized
            && !appState.isVaultUnlocked
            && !clearSavedCredentials
    }

    private func populateInitialValues() {
        promptTrimTag = existingSession?.promptDirectoryTrimDepth ?? -1
        let baseKeepAlive = existingSession?.keepAlive ?? defaultKeepAlive
        serverAliveInterval = baseKeepAlive.serverAliveInterval
        serverAliveCountMax = baseKeepAlive.serverAliveCountMax
        controlPersistSeconds = baseKeepAlive.controlPersistSeconds
        antiIdleEnabled = baseKeepAlive.antiIdleEnabled
        antiIdleIntervalSeconds = baseKeepAlive.antiIdleIntervalSeconds

        guard let existingSession else {
            group = ""
            selectedGroupTag = ""
            refreshCredentialState()
            return
        }
        name = existingSession.name
        let normalizedGroup = existingSession.group.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedGroup = (normalizedGroup.isEmpty || normalizedGroup == "未分组") ? "" : normalizedGroup
        group = resolvedGroup
        selectedGroupTag = resolvedGroup
        protocolType = existingSession.protocolType
        host = existingSession.host
        portText = "\(existingSession.port)"
        username = existingSession.username
        authMethod = existingSession.authMethod
        identityFilePath = existingSession.identityFilePath ?? ""
        hostKeyPolicy = existingSession.hostKeyPolicy
        proxyJump = existingSession.proxyJump ?? ""
        shellPath = existingSession.shellPath ?? "/bin/zsh"
        shellArgumentsText = existingSession.shellArguments.joined(separator: " ")
        workingDirectory = existingSession.workingDirectory ?? "~"
        isFavorite = existingSession.isFavorite
        overrideKeepAlive = existingSession.keepAlive != nil
        refreshCredentialState()
    }

    private func refreshCredentialState() {
        guard let existingSession else {
            hasSavedPassword = false
            hasSavedPassphrase = false
            return
        }
        if appState.isVaultUnlocked, let creds = appState.savedCredentials(for: existingSession.id) {
            hasSavedPassword = !(creds.password?.isEmpty ?? true)
            hasSavedPassphrase = !(creds.keyPassphrase?.isEmpty ?? true)
        } else {
            hasSavedPassword = false
            hasSavedPassphrase = false
        }
    }

    private func saveAction() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if protocolType == .ssh {
            let hasEffectiveSavedPassword = hasSavedPassword && !clearSavedCredentials
            if let error = SessionFormValidator.validateSSH(
                host: host,
                portText: portText,
                username: username,
                proxyJump: proxyJump,
                authMethod: authMethod,
                identityFilePath: identityFilePath,
                passwordInput: passwordInput,
                isVaultInitialized: appState.isVaultInitialized,
                isVaultUnlocked: appState.isVaultUnlocked,
                hasSavedPassword: hasEffectiveSavedPassword,
                canReuseLockedPasswordCredential: canReuseLockedPasswordCredential
            ) {
                validationError = error
                return
            }

            let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                validationError = "端口必须为 1 到 65535 之间的整数"
                return
            }
            let finalName = trimmedName.isEmpty ? trimmedHost : trimmedName
            let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedKey = identityFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedJump = proxyJump.trimmingCharacters(in: .whitespacesAndNewlines)
            let keepAlive: KeepAliveConfig? = overrideKeepAlive
                ? KeepAliveConfig(
                    serverAliveInterval: serverAliveInterval,
                    serverAliveCountMax: serverAliveCountMax,
                    controlPersistSeconds: controlPersistSeconds,
                    antiIdleEnabled: antiIdleEnabled,
                    antiIdleIntervalSeconds: antiIdleIntervalSeconds
                )
                : nil

            let session = Session(
                id: existingSession?.id ?? UUID(),
                name: finalName,
                group: group.trimmingCharacters(in: .whitespacesAndNewlines),
                protocolType: .ssh,
                host: trimmedHost,
                resolvedHostName: (existingSession?.host == trimmedHost) ? existingSession?.resolvedHostName : nil,
                port: port,
                username: trimmedUser,
                authMethod: authMethod,
                identityFilePath: authMethod == .privateKey ? (trimmedKey.isEmpty ? nil : trimmedKey) : nil,
                hostKeyPolicy: hostKeyPolicy,
                proxyJump: trimmedJump.isEmpty ? nil : trimmedJump,
                keepAlive: keepAlive,
                promptDirectoryTrimDepth: promptTrimTag < 0 ? nil : promptTrimTag,
                isFavorite: isFavorite,
                notes: existingSession?.notes,
                importSource: existingSession?.importSource,
                externalId: existingSession?.externalId,
                createdAt: existingSession?.createdAt ?? Date(),
                updatedAt: Date()
            )
            var credsToSave: SessionCredentials?
            var shouldModifyCredentials = false
            if appState.isVaultUnlocked {
                let existingCreds = appState.savedCredentials(for: session.id)
                if clearSavedCredentials || !passwordInput.isEmpty || !passphraseInput.isEmpty {
                    var merged = clearSavedCredentials ? SessionCredentials() : (existingCreds ?? SessionCredentials())
                    if !passwordInput.isEmpty {
                        merged.password = passwordInput
                    }
                    if !passphraseInput.isEmpty {
                        merged.keyPassphrase = passphraseInput
                    }
                    credsToSave = merged.isEmpty ? nil : merged
                    shouldModifyCredentials = true
                }
            }
            onSave(session, credsToSave, shouldModifyCredentials)
            dismiss()
        } else {
            let trimmedShell = shellPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalShell = trimmedShell.isEmpty ? "/bin/zsh" : trimmedShell
            let finalName = trimmedName.isEmpty ? URL(fileURLWithPath: finalShell).lastPathComponent : trimmedName
            let args = shellArgumentsText
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
            let workDir = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)

            let session = Session(
                id: existingSession?.id ?? UUID(),
                name: finalName,
                group: group.trimmingCharacters(in: .whitespacesAndNewlines),
                protocolType: .localShell,
                shellPath: finalShell,
                shellArguments: args.isEmpty ? ["-l"] : args,
                workingDirectory: workDir.isEmpty ? "~" : workDir,
                promptDirectoryTrimDepth: promptTrimTag < 0 ? nil : promptTrimTag,
                isFavorite: isFavorite,
                notes: existingSession?.notes,
                importSource: existingSession?.importSource,
                externalId: existingSession?.externalId,
                createdAt: existingSession?.createdAt ?? Date(),
                updatedAt: Date()
            )
            onSave(session, nil, false)
            dismiss()
        }
    }

    private func pickIdentityFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let url = panel.url {
            identityFilePath = url.path
        }
    }

    private func pickWorkingDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            workingDirectory = url.path
        }
    }
}
