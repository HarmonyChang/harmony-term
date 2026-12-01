import HarmonyTermCore
import SwiftUI

/// SSH 会话端口转发管理弹窗（基于 ControlMaster -O forward / cancel 动态启停 -L / -R / -D）。
struct PortForwardingSheetView: View {
    let session: Session
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var kind: PortForwardKind = .local
    @State private var bindAddress: String = "127.0.0.1"
    @State private var bindPortText: String = "8080"
    @State private var targetHost: String = "127.0.0.1"
    @State private var targetPortText: String = "80"
    @State private var note: String = ""
    @State private var localError: String?
    @State private var isMasterAlive: Bool = false
    @State private var busyRuleIDs: Set<UUID> = []

    var body: some View {
        let p = themeManager.palette
        let rules = appState.portForwardRules(for: session.id)

        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("端口转发 · \(session.name.isEmpty ? session.displayAddress : session.name)")
                        .font(themeManager.uiFont(sizeOffset: 3, weight: .semibold))
                        .foregroundStyle(p.text.swiftUIColor)
                    Text(isMasterAlive ? "ControlMaster 已就绪，支持零重认证实时启停" : "请先连接该 SSH 会话，再启动转发规则")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(isMasterAlive ? p.success.swiftUIColor : p.warning.swiftUIColor)
                }
                Spacer()
                Button {
                    Task { await refreshMasterStatus() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .pointingHandCursor()
                .help("刷新连接状态")
                Button("完成") { dismiss() }
                    .pointingHandCursor()
                    .keyboardShortcut(.cancelAction)
            }

            if let localError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(p.error.swiftUIColor)
                    Text(localError)
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.error.swiftUIColor)
                    Spacer()
                }
                .padding(8)
                .background(p.elev.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // Rule List
            ScrollView {
                LazyVStack(spacing: 8) {
                    if rules.isEmpty {
                        Text("暂无端口转发规则，可在下方新增本地 (-L)、远程 (-R) 或 SOCKS5 (-D) 规则。")
                            .font(themeManager.uiFont(sizeOffset: -1))
                            .foregroundStyle(p.muted.swiftUIColor)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(rules) { rule in
                            let active = appState.activeForwardIDs.contains(rule.id)
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(active ? p.success.swiftUIColor : p.muted.swiftUIColor)
                                    .frame(width: 8, height: 8)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(rule.kind.flag)
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(p.accent.swiftUIColor)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 4, style: .continuous))

                                        Text(rule.summary)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(p.text.swiftUIColor)
                                    }

                                    if !rule.note.isEmpty {
                                        Text(rule.note)
                                            .font(themeManager.uiFont(sizeOffset: -2))
                                            .foregroundStyle(p.text2.swiftUIColor)
                                    }
                                }

                                Spacer()

                                Button(active ? "停止" : "启动") {
                                    localError = nil
                                    busyRuleIDs.insert(rule.id)
                                    Task {
                                        defer {
                                            busyRuleIDs.remove(rule.id)
                                        }
                                        do {
                                            try await appState.togglePortForward(rule)
                                        } catch {
                                            localError = error.localizedDescription
                                        }
                                        await refreshMasterStatus()
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(active ? p.warning.swiftUIColor : p.accent.swiftUIColor)
                                .controlSize(.small)
                                .pointingHandCursor()
                                .disabled(busyRuleIDs.contains(rule.id) || (!active && !isMasterAlive))

                                Button(role: .destructive) {
                                    busyRuleIDs.insert(rule.id)
                                    Task {
                                        defer { busyRuleIDs.remove(rule.id) }
                                        await appState.deletePortForwardRule(id: rule.id)
                                        await refreshMasterStatus()
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .pointingHandCursor()
                                .disabled(busyRuleIDs.contains(rule.id))
                            }
                            .padding(10)
                            .background(p.elev.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
            .frame(minHeight: 150, maxHeight: 220)
            .padding(8)
            .background(p.bg.swiftUIColor.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Add New Rule Form
            VStack(alignment: .leading, spacing: 10) {
                Text("新增转发规则")
                    .font(themeManager.uiFont(weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)

                HStack(spacing: 10) {
                    Picker("类型", selection: $kind) {
                        ForEach(PortForwardKind.allCases) { item in
                            Text(item.displayName).tag(item)
                        }
                    }
                    .frame(width: 210)
                    .pointingHandCursor()

                    TextField("绑定地址", text: $bindAddress)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)

                    TextField("监听端口", text: $bindPortText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                }

                HStack(spacing: 10) {
                    if kind != .dynamic {
                        TextField("目标主机", text: $targetHost)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 180)
                        TextField("目标端口", text: $targetPortText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                    }

                    TextField("备注（可选）", text: $note)
                        .textFieldStyle(.roundedBorder)

                    Spacer()

                    Button("添加") {
                        addRule()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(p.accent.swiftUIColor)
                    .pointingHandCursor()
                }
            }
            .padding(12)
            .background(p.elev.swiftUIColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(18)
        .frame(width: 660, height: 500)
        .background(p.surface.swiftUIColor)
        .task(id: session.id) {
            await refreshMasterStatus()
        }
    }

    private func refreshMasterStatus() async {
        isMasterAlive = await appState.checkAliveControlMaster(for: session.id)
    }

    private func addRule() {
        localError = nil
        guard let bPort = Int(bindPortText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1 ... 65535).contains(bPort) else {
            localError = "请输入有效监听端口（1 ~ 65535）"
            return
        }
        var tPort = 0
        if kind != .dynamic {
            guard let parsed = Int(targetPortText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  (1 ... 65535).contains(parsed) else {
                localError = "请输入有效目标端口（1 ~ 65535）"
                return
            }
            tPort = parsed
        }
        let rule = PortForwardRule(
            sessionID: session.id,
            kind: kind,
            bindAddress: bindAddress,
            bindPort: bPort,
            targetHost: targetHost,
            targetPort: tPort,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        do {
            try PortForwardController.validate(rule)
            appState.addPortForwardRule(rule)
            note = ""
        } catch {
            localError = error.localizedDescription
        }
    }
}
