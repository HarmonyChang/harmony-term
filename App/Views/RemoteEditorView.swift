import AppKit
import HarmonyTermCore
import SwiftUI

/// 内置远程文本编辑器视图：工具栏 + 冲突/断线恢复条 + 行号/语法高亮 NSTextView。
struct RemoteEditorView: View {
    @Bindable var tab: EditorTabModel
    let themeManager: ThemeManager
    let isScreenLocked: Bool
    @State private var isConfirmingForceOverwrite = false

    var body: some View {
        let p = themeManager.palette

        VStack(spacing: 0) {
            editorToolbar(palette: p)

            if let conflict = tab.conflictState {
                conflictBanner(conflict: conflict, palette: p)
            }

            if let errorMessage = tab.errorMessage {
                errorBanner(message: errorMessage, palette: p)
            }

            ZStack {
                CodeEditorNSView(
                    tab: tab,
                    text: tab.text,
                    language: tab.language,
                    loadGeneration: tab.loadGeneration,
                    themeSignature: "\(themeManager.settings.theme.rawValue)|\(themeManager.isDark)",
                    themeManager: themeManager
                )

                if tab.isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("正在读取远端文件...")
                            .font(themeManager.uiFont())
                            .foregroundStyle(p.text2.swiftUIColor)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(p.termbg.swiftUIColor.opacity(0.88))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(p.border.swiftUIColor, lineWidth: 1)
        )
        .onChange(of: isScreenLocked) { _, locked in
            if locked {
                isConfirmingForceOverwrite = false
                tab.isPresentingDiffSheet = false
            }
        }
        .sheet(isPresented: Binding(
            get: { !isScreenLocked && tab.isPresentingDiffSheet },
            set: { tab.isPresentingDiffSheet = $0 }
        )) {
            if let conflict = tab.conflictState {
                EditorDiffSheetView(tab: tab, conflict: conflict, themeManager: themeManager)
            }
        }
    }

    @ViewBuilder
    private func editorToolbar(palette p: ThemePalette) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text")
                .font(.system(size: 12))
                .foregroundStyle(p.accent.swiftUIColor)

            Text(tab.remotePath)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(p.text2.swiftUIColor)
                .lineLimit(1)
                .truncationMode(.middle)

            if tab.isDirty {
                Text("未保存")
                    .font(themeManager.uiFont(sizeOffset: -2, weight: .semibold))
                    .foregroundStyle(p.warning.swiftUIColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(p.warning.swiftUIColor.opacity(0.16), in: Capsule())
            }

            Spacer()

            Picker("语法", selection: $tab.language) {
                ForEach(SyntaxLanguage.allCases) { lang in
                    Text(lang.displayName).tag(lang)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 102)

            Picker("编码", selection: $tab.encoding) {
                ForEach(TextFileEncoding.allCases) { enc in
                    Text(enc.displayName).tag(enc)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 112)
            .help("切换文本保存编码（遇到非兼容字符时请切换为 UTF-8）")
            .onChange(of: tab.encoding) { oldEncoding, newEncoding in
                if newEncoding.bomBytes == nil {
                    tab.hasBOM = false
                } else if (oldEncoding == .utf16LE || oldEncoding == .utf16BE) && newEncoding == .utf8 {
                    tab.hasBOM = false
                }
            }

            Picker("换行", selection: $tab.lineEnding) {
                ForEach(TextLineEnding.allCases) { ending in
                    Text(ending.displayName).tag(ending)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 98)

            Toggle(".bak 备份", isOn: $tab.createBackupOnSave)
                .toggleStyle(.checkbox)
                .font(themeManager.uiFont(sizeOffset: -2))
                .foregroundStyle(p.text2.swiftUIColor)
                .help("保存覆盖前在同目录写入 .bak 备份")

            Button {
                tab.performFindAction(.showFindInterface)
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .pointingHandCursor()
            .accessibilityLabel("查找与替换")
            .help("查找与替换 (⌘F)")

            Button {
                Task { await tab.reloadFromRemote() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .pointingHandCursor()
            .disabled(tab.isLoading || tab.isSaving)
            .accessibilityLabel("重新从服务器加载")
            .help("重新从服务器加载")

            Button {
                Task { await tab.save() }
            } label: {
                HStack(spacing: 4) {
                    if tab.isSaving {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 11))
                    }
                    Text("⌘S 保存到服务器")
                        .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                }
            }
            .buttonStyle(HTPrimaryButtonStyle(palette: p, compact: true))
            .disabled(tab.isLoading || tab.isSaving || !tab.isDirty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(p.surface.swiftUIColor)
    }

    @ViewBuilder
    private func conflictBanner(conflict: EditorConflictState, palette p: ThemePalette) -> some View {
        let summary = TextLineDiff.summary(of: conflict.diffLines)
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(p.warning.swiftUIColor)
            Text("远端文件已被其他人或进程修改（−\(summary.removedCount) / +\(summary.addedCount) 行），请先确认处理方式")
                .font(themeManager.uiFont(sizeOffset: -1))
                .foregroundStyle(p.text.swiftUIColor)
                .lineLimit(1)
            Spacer()
            Button("查看差异") {
                tab.isPresentingDiffSheet = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .pointingHandCursor()
            Button("重新加载") {
                Task { await tab.reloadFromRemote() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .pointingHandCursor()
            Button("强制覆盖") {
                isConfirmingForceOverwrite = true
            }
            .buttonStyle(HTPrimaryButtonStyle(palette: p, role: .warning, compact: true))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(p.elev.swiftUIColor)
        .alert(
            "确认强制覆盖远端文件？",
            isPresented: Binding(
                get: { !isScreenLocked && isConfirmingForceOverwrite },
                set: { isConfirmingForceOverwrite = $0 }
            )
        ) {
            Button("取消", role: .cancel) {}
            Button("确认强制覆盖", role: .destructive) {
                Task { await tab.save(forceOverwrite: true) }
            }
        } message: {
            Text("「\(tab.remotePath)」自上次加载后已在服务器上被外部修改。强制覆盖将直接丢弃服务器上的最新改动，且无法撤销。")
        }
    }

    @ViewBuilder
    private func errorBanner(message: String, palette p: ThemePalette) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(p.error.swiftUIColor)
            Text(message)
                .font(themeManager.uiFont(sizeOffset: -1))
                .foregroundStyle(p.error.swiftUIColor)
                .lineLimit(2)
            Spacer()
            if tab.saveFailedNeedsReconnect {
                Button("重连并重试保存") {
                    Task { await tab.reconnectAndRetrySave() }
                }
                .buttonStyle(HTPrimaryButtonStyle(palette: p, compact: true))
            } else {
                Button("重试读取") {
                    Task { await tab.load() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .pointingHandCursor()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(p.elev.swiftUIColor)
    }
}
