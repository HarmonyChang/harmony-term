import AppKit
import HarmonyTermCore
import SwiftUI

@MainActor
enum AppVersionInfo {
    static var shortVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.1.1"
    }

    static var buildNumber: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "2"
    }

    static var displayVersion: String {
        "v\(shortVersion) (\(buildNumber))"
    }

    static var architectureLabel: String {
        #if arch(arm64)
        return "Apple Silicon (arm64)"
        #else
        return "macOS"
        #endif
    }

    static var systemVersionLabel: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }
}

/// 软件版本信息与在线更新检查视图（嵌入设置「关于与更新」标签页及菜单「关于 / 检查更新」弹窗）。
struct AboutUpdateView: View {
    @Bindable var themeManager: ThemeManager
    var appState: AppState? = nil
    var showCloseButton: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var isChecking = false
    @State private var checkResult: UpdateCheckResult?

    var body: some View {
        let p = themeManager.palette

        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: AppIconRenderer.iconImage(for: themeManager.settings.theme, size: 128))
                    .resizable()
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 3) {
                    Text(HarmonyTermCore.appName)
                        .font(themeManager.uiFont(sizeOffset: 6, weight: .semibold))
                        .foregroundStyle(p.text.swiftUIColor)
                    Text("版本 \(AppVersionInfo.displayVersion) · \(AppVersionInfo.architectureLabel)")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.text2.swiftUIColor)
                    Text("系统环境：\(AppVersionInfo.systemVersionLabel) · 原生 OpenSSH + SFTP")
                        .font(themeManager.uiFont(sizeOffset: -2))
                        .foregroundStyle(p.muted.swiftUIColor)
                }

                Spacer()

                if showCloseButton {
                    Button("关闭") {
                        dismiss()
                    }
                    .pointingHandCursor()
                    .keyboardShortcut(.cancelAction)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("检查更新")
                    .font(themeManager.uiFont(weight: .semibold))
                    .foregroundStyle(p.text.swiftUIColor)

                HStack(spacing: 8) {
                    Text("GitHub 发布仓库")
                        .font(themeManager.uiFont(sizeOffset: -1))
                        .foregroundStyle(p.text2.swiftUIColor)

                    Text(HarmonyTermCore.githubRepository)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(p.text.swiftUIColor)
                        .textSelection(.enabled)

                    Spacer()

                    if let repoURL = URL(string: HarmonyTermCore.githubRepositoryURL) {
                        Button("访问主页") {
                            openURL(repoURL)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .pointingHandCursor()
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        Task { await runUpdateCheck() }
                    } label: {
                        HStack(spacing: 6) {
                            if isChecking {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text(isChecking ? "正在检查..." : "立即检查更新")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(p.accent.swiftUIColor)
                    .pointingHandCursor()
                    .disabled(isChecking)

                    if let checkResult {
                        resultView(checkResult, palette: p)
                    }
                }
            }
            .padding(12)
            .background(p.elev.swiftUIColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(p.border.swiftUIColor, lineWidth: 1)
            )
        }
        .padding(showCloseButton ? 20 : 16)
        .frame(width: showCloseButton ? 500 : nil)
        .background(showCloseButton ? p.surface.swiftUIColor : Color.clear)
        .task {
            if let appState, appState.triggerAutoUpdateCheckOnAbout {
                appState.triggerAutoUpdateCheckOnAbout = false
                await runUpdateCheck()
            }
        }
    }

    @ViewBuilder
    private func resultView(_ result: UpdateCheckResult, palette p: ThemePalette) -> some View {
        switch result {
        case let .upToDate(current):
            Label("已是最新版本（v\(current.description)）", systemImage: "checkmark.circle.fill")
                .font(themeManager.uiFont(sizeOffset: -1))
                .foregroundStyle(p.success.swiftUIColor)

        case let .updateAvailable(_, latest, url, _):
            HStack(spacing: 8) {
                Label("发现新版本 v\(latest.description)", systemImage: "arrow.down.circle.fill")
                    .font(themeManager.uiFont(sizeOffset: -1, weight: .medium))
                    .foregroundStyle(p.accent.swiftUIColor)
                Button("前往下载") {
                    openURL(url)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .pointingHandCursor()
            }

        case .unconfigured:
            Text("当前构建未配置更新仓库，暂不可检查线上版本。")
                .font(themeManager.uiFont(sizeOffset: -2))
                .foregroundStyle(p.muted.swiftUIColor)

        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(themeManager.uiFont(sizeOffset: -2))
                .foregroundStyle(p.warning.swiftUIColor)
                .lineLimit(2)
        }
    }

    private func runUpdateCheck() async {
        isChecking = true
        defer { isChecking = false }
        checkResult = await UpdateChecker.checkLatestRelease(
            currentVersionString: AppVersionInfo.shortVersion,
            repository: HarmonyTermCore.githubRepository
        )
    }
}
