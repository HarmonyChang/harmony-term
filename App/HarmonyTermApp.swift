import AppKit
import Darwin
import HarmonyTermCore
import SwiftUI

@MainActor
final class HarmonyTermAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?
    private var isHandlingTermination = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appState else { return .terminateNow }
        guard !isHandlingTermination else { return .terminateLater }
        isHandlingTermination = true

        Task { @MainActor [weak self] in
            defer { self?.isHandlingTermination = false }
            let summary = await appState.inspectQuitSummaryAsync()
            if !summary.requiresConfirmation {
                await appState.shutdownAllConnectionsAsync()
                sender.reply(toApplicationShouldTerminate: true)
                return
            }

            sender.activate(ignoringOtherApps: true)

            var details: [String] = []
            if summary.liveControlSocketCount > 0 {
                details.append("当前仍有 \(summary.liveControlSocketCount) 个活跃的 SSH 复用连接（ControlMaster Socket）正在运行。")
            }
            if summary.activeTransferCount > 0 {
                details.append("当前仍有正在进行的 SFTP 文件传输。")
            }
            if summary.dirtyEditorCount > 0 {
                details.append("当前有 \(summary.dirtyEditorCount) 个远程文件存在未保存修改。")
            }
            details.append("选择「退出并清理」将同步关闭所有连接与后台 Socket，避免残留后台进程。")

            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "确定要退出 HarmonyTerm 吗？"
            alert.informativeText = details.joined(separator: "\n")
            alert.addButton(withTitle: "退出并清理")
            let cancelButton = alert.addButton(withTitle: "取消")
            cancelButton.keyEquivalent = "\u{1b}"

            if alert.runModal() == .alertFirstButtonReturn {
                await appState.shutdownAllConnectionsAsync()
                sender.reply(toApplicationShouldTerminate: true)
            } else {
                sender.reply(toApplicationShouldTerminate: false)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.shutdownAllConnections()
    }
}

/// HarmonyTerm 应用主入口。
@main
struct HarmonyTermApp: App {
    @NSApplicationDelegateAdaptor(HarmonyTermAppDelegate.self) private var appDelegate
    @State private var themeManager: ThemeManager
    @State private var appState: AppState

    init() {
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
        let tm = ThemeManager()
        let state = AppState(themeManager: tm)
        _themeManager = State(initialValue: tm)
        _appState = State(initialValue: state)
        appDelegate.appState = state
    }

    var body: some Scene {
        Window(HarmonyTermCore.appName, id: "main") {
            MainWindowView(appState: appState, themeManager: themeManager)
                .frame(minWidth: 780, minHeight: 500)
                .preferredColorScheme(themeManager.preferredColorScheme)
                .onAppear {
                    appDelegate.appState = appState
                }
        }
        .defaultSize(width: 1140, height: 700)
        .commands {
            HarmonyTermMenuCommands(appState: appState)
        }

        WindowGroup("文件管理", id: "file-manager", for: UUID.self) { $sessionID in
            if let sessionID {
                DualPaneFileWindowView(
                    sessionID: sessionID,
                    appState: appState,
                    themeManager: themeManager
                )
                .frame(minWidth: 840, minHeight: 540)
                .preferredColorScheme(themeManager.preferredColorScheme)
            } else {
                Text("未指定会话")
                    .frame(minWidth: 420, minHeight: 240)
            }
        }
        .defaultSize(width: 980, height: 640)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView(appState: appState, themeManager: themeManager)
        }
    }
}

private struct HarmonyTermMenuCommands: Commands {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("关于 \(HarmonyTermCore.appName)") {
                appState.triggerAutoUpdateCheckOnAbout = false
                appState.isPresentingAboutSheet = true
            }
            .disabled(appState.isInteractionBlocked)

            Button("检查更新...") {
                appState.triggerAutoUpdateCheckOnAbout = true
                appState.isPresentingAboutSheet = true
            }
            .disabled(appState.isInteractionBlocked)
        }

        CommandGroup(replacing: .newItem) {
            Button("新建本地终端") {
                appState.openQuickLocalShell()
            }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(appState.isInteractionBlocked)

            Button("新建会话...") {
                appState.isPresentingNewSessionSheet = true
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(appState.isInteractionBlocked)

            Button("显示主窗口") {
                openWindow(id: "main")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(appState.isInteractionBlocked)

            Button("导入会话...") {
                appState.isPresentingImportSheet = true
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(appState.isInteractionBlocked)

            Divider()

            Button(appState.activeTab == nil && appState.activeEditorTab == nil ? "关闭窗口" : "关闭标签") {
                appState.closeActiveTabOrWindow()
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(appState.isShuttingDown || appState.isInspectingQuit)
        }

        CommandGroup(replacing: .saveItem) {
            Button("保存到服务器") {
                appState.saveActiveEditor()
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(appState.isInteractionBlocked || appState.activeEditorTab == nil)
        }

        CommandGroup(after: .textEditing) {
            Button("查找") {
                appState.showFindInActiveTerminal()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(appState.isInteractionBlocked || (appState.activeTab == nil && appState.activeEditorTab == nil))

            Button("命令面板") {
                appState.isPresentingCommandPalette.toggle()
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(appState.isInteractionBlocked)

            Button("立即锁定") {
                appState.lockApp()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(!appState.isVaultInitialized || appState.isInteractionBlocked)

            Divider()

            Button("左右分屏") {
                appState.splitActiveTab(axis: .horizontal)
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(appState.isInteractionBlocked || appState.activeEditorTab != nil || appState.activeTab == nil)

            Button("上下分屏") {
                appState.splitActiveTab(axis: .vertical)
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(appState.isInteractionBlocked || appState.activeEditorTab != nil || appState.activeTab == nil)

            Button("关闭分屏") {
                appState.closeActiveSplitPane()
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(appState.isInteractionBlocked || appState.activeEditorTab != nil || appState.activeTab?.splitPane == nil)
        }

        CommandGroup(after: .toolbar) {
            Button(appState.isSidebarVisible ? "隐藏会话侧边栏" : "显示会话侧边栏") {
                appState.toggleSidebar()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(appState.isInteractionBlocked)

            Button("显示 / 隐藏文件面板") {
                appState.toggleFilePanel()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(appState.isInteractionBlocked || (appState.activeTab?.session.protocolType != .ssh && appState.activeEditorTab == nil))

            Divider()

            Button("增大终端字号") {
                appState.adjustTerminalFontSize(delta: 1)
            }
            .keyboardShortcut("=", modifiers: .command)
            .disabled(appState.isInteractionBlocked)

            Button("减小终端字号") {
                appState.adjustTerminalFontSize(delta: -1)
            }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(appState.isInteractionBlocked)

            Button("重置终端字号") {
                appState.resetTerminalFontSize()
            }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(appState.isInteractionBlocked)
        }

        CommandMenu("标签") {
            Button("上一个标签") {
                appState.selectRelativeTab(delta: -1)
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            .disabled(appState.isInteractionBlocked || appState.tabs.count + appState.editorTabs.count < 2)

            Button("下一个标签") {
                appState.selectRelativeTab(delta: 1)
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            .disabled(appState.isInteractionBlocked || appState.tabs.count + appState.editorTabs.count < 2)

            Divider()

            ForEach(1 ... 9, id: \.self) { index in
                Button(index == 9 ? "切换到最后一个标签" : "切换到标签 \(index)") {
                    appState.selectTab(atOneBasedIndex: index)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
                .disabled(appState.isInteractionBlocked || (appState.tabs.isEmpty && appState.editorTabs.isEmpty))
            }
        }
    }
}
