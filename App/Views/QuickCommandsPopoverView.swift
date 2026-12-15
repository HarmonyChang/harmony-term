import HarmonyTermCore
import SwiftUI

/// 快捷命令弹出面板：检索常用运维命令、一键发送到当前焦点终端、增删编辑命令。
struct QuickCommandsPopoverView: View {
    @Bindable var appState: AppState
    let themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    @State private var query: String = ""
    @State private var isPresentingAddForm = false
    @State private var newTitle: String = ""
    @State private var newCommand: String = ""
    @State private var newCategory: String = "常用"
    @State private var newAppendNewline: Bool = true

    var body: some View {
        let p = themeManager.palette
        let filtered = appState.quickCommands.filter { item in
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return item.title.localizedCaseInsensitiveContains(q)
                || item.command.localizedCaseInsensitiveContains(q)
                || item.category.localizedCaseInsensitiveContains(q)
        }

        VStack(spacing: 10) {
            HStack {
                Text("快捷命令")
                    .font(themeManager.uiFont(sizeOffset: 2, weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)
                Spacer()
                Button {
                    isPresentingAddForm.toggle()
                } label: {
                    Image(systemName: isPresentingAddForm ? "minus.circle" : "plus.circle")
                        .foregroundStyle(p.accent.swiftUIColor)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .interactiveHover(fill: p.elev.swiftUIColor, cornerRadius: 6)
                .accessibilityLabel(isPresentingAddForm ? "收起新增表单" : "新增快捷命令")
                .help("新增快捷命令")
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(p.muted.swiftUIColor)
                TextField("搜索标题、命令或分类...", text: $query)
                    .textFieldStyle(.plain)
                    .font(themeManager.uiFont(sizeOffset: -1))
                    .foregroundStyle(p.text.swiftUIColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(p.field.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            if isPresentingAddForm {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        TextField("名称", text: $newTitle)
                            .textFieldStyle(.roundedBorder)
                        TextField("分类", text: $newCategory)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                    }
                    TextField("命令内容", text: $newCommand)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                    HStack {
                        Toggle("发送后自动回车", isOn: $newAppendNewline)
                            .toggleStyle(.checkbox)
                            .font(themeManager.uiFont(sizeOffset: -2))
                            .foregroundStyle(p.text2.swiftUIColor)
                        Spacer()
                        Button("保存") {
                            saveNewCommand()
                        }
                        .buttonStyle(HTPrimaryButtonStyle(palette: p, compact: true))
                        .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(8)
                .background(p.elev.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(filtered) { item in
                        HStack(spacing: 8) {
                            Button {
                                appState.sendQuickCommand(item)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.title)
                                            .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                                            .foregroundStyle(p.text.swiftUIColor)
                                        Text(item.category)
                                            .font(themeManager.uiFont(sizeOffset: -2))
                                            .foregroundStyle(p.accent.swiftUIColor)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(p.field.swiftUIColor, in: Capsule())
                                    }
                                    Text(item.command)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(p.text2.swiftUIColor)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .interactiveHover(
                                fill: p.field.swiftUIColor,
                                cornerRadius: 7,
                                enabled: appState.activeTab?.focusedPane.connectionState == .connected
                            )
                            .disabled(appState.activeTab?.focusedPane.connectionState != .connected)
                            .opacity(appState.activeTab?.focusedPane.connectionState == .connected ? 1 : 0.5)
                            .help(
                                appState.activeTab?.focusedPane.connectionState == .connected
                                    ? "发送到当前焦点终端"
                                    : "当前终端未处于已连接状态，暂不可发送"
                            )

                            Button {
                                appState.deleteQuickCommand(id: item.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                                    .foregroundStyle(p.muted.swiftUIColor)
                                    .padding(4)
                            }
                            .buttonStyle(.plain)
                            .interactiveHover(fill: p.field.swiftUIColor, cornerRadius: 5)
                            .accessibilityLabel("删除快捷命令 \(item.title)")
                            .help("删除")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(p.elev.swiftUIColor.opacity(0.75), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(12)
        .frame(width: 380)
        .background(p.surface.swiftUIColor)
    }

    private func saveNewCommand() {
        let cmd = QuickCommand(
            title: newTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            command: newCommand.trimmingCharacters(in: .whitespacesAndNewlines),
            category: newCategory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "常用" : newCategory.trimmingCharacters(in: .whitespacesAndNewlines),
            appendNewline: newAppendNewline
        )
        appState.addQuickCommand(cmd)
        newTitle = ""
        newCommand = ""
        isPresentingAddForm = false
    }
}
