import HarmonyTermCore
import SwiftUI

/// 只读逐行 diff 弹窗（基于 CollectionDifference），用于保存冲突时对比远端变更与本地编辑。
struct EditorDiffSheetView: View {
    @Bindable var tab: EditorTabModel
    let conflict: EditorConflictState
    let themeManager: ThemeManager

    @Environment(\.dismiss) private var dismiss
    @State private var isConfirmingForceOverwrite = false

    var body: some View {
        let p = themeManager.palette
        let summary = TextLineDiff.summary(of: conflict.diffLines)

        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 16))
                    .foregroundStyle(p.warning.swiftUIColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text("远端文件已被外部修改：\(tab.fileName)")
                        .font(themeManager.uiFont(sizeOffset: 2, weight: .semibold))
                        .foregroundStyle(p.text.swiftUIColor)

                    Text("远端版本（− \(summary.removedCount) 行） vs 当前编辑器（+ \(summary.addedCount) 行）")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.text2.swiftUIColor)
                }

                Spacer()

                Button("关闭") {
                    dismiss()
                }
                .pointingHandCursor()
                .keyboardShortcut(.cancelAction)
            }

            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(conflict.diffLines) { line in
                        HStack(spacing: 8) {
                            Text(line.oldLineNumber.map(String.init) ?? "")
                                .frame(width: 42, alignment: .trailing)
                                .foregroundStyle(p.muted.swiftUIColor)

                            Text(line.newLineNumber.map(String.init) ?? "")
                                .frame(width: 42, alignment: .trailing)
                                .foregroundStyle(p.muted.swiftUIColor)

                            Text(marker(for: line.kind))
                                .frame(width: 14, alignment: .center)
                                .foregroundStyle(markerColor(for: line.kind, palette: p))

                            Text(line.text.isEmpty ? " " : line.text)
                                .foregroundStyle(textColor(for: line.kind, palette: p))
                                .textSelection(.enabled)

                            Spacer(minLength: 16)
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(rowBackground(for: line.kind, palette: p))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(p.termbg.swiftUIColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(p.border.swiftUIColor, lineWidth: 1)
            )

            HStack(spacing: 10) {
                Text(tab.remotePath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(p.muted.swiftUIColor)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()

                Button("重新加载远端版本") {
                    dismiss()
                    Task { await tab.reloadFromRemote() }
                }
                .buttonStyle(.bordered)
                .pointingHandCursor()

                Button("以当前内容覆盖远端") {
                    isConfirmingForceOverwrite = true
                }
                .buttonStyle(HTPrimaryButtonStyle(palette: p, role: .warning))
            }
        }
        .padding(16)
        .frame(width: 780, height: 520)
        .background(p.surface.swiftUIColor)
        .alert("确认强制覆盖远端文件？", isPresented: $isConfirmingForceOverwrite) {
            Button("取消", role: .cancel) {}
            Button("确认覆盖", role: .destructive) {
                dismiss()
                Task { await tab.save(forceOverwrite: true) }
            }
        } message: {
            Text("「\(tab.remotePath)」在服务器上存在未合并的外部修改，当前内容将直接覆盖远端版本。")
        }
    }

    private func marker(for kind: DiffLineKind) -> String {
        switch kind {
        case .unchanged: return " "
        case .removed: return "−"
        case .inserted: return "+"
        case .notice: return "…"
        }
    }

    private func markerColor(for kind: DiffLineKind, palette p: ThemePalette) -> Color {
        switch kind {
        case .unchanged: return p.muted.swiftUIColor
        case .removed: return p.error.swiftUIColor
        case .inserted: return p.success.swiftUIColor
        case .notice: return p.warning.swiftUIColor
        }
    }

    private func textColor(for kind: DiffLineKind, palette p: ThemePalette) -> Color {
        switch kind {
        case .unchanged: return p.termfg.swiftUIColor
        case .removed: return p.error.swiftUIColor
        case .inserted: return p.success.swiftUIColor
        case .notice: return p.muted.swiftUIColor
        }
    }

    private func rowBackground(for kind: DiffLineKind, palette p: ThemePalette) -> Color {
        switch kind {
        case .unchanged: return Color.clear
        case .removed: return p.error.swiftUIColor.opacity(0.14)
        case .inserted: return p.success.swiftUIColor.opacity(0.14)
        case .notice: return p.elev.swiftUIColor.opacity(0.65)
        }
    }
}
