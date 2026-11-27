import Darwin
import HarmonyTermCore
import SwiftUI

/// HarmonyTerm 应用主入口。
@main
struct HarmonyTermApp: App {
    @State private var themeManager: ThemeManager
    @State private var appState: AppState

    init() {
        _ = Darwin.signal(SIGPIPE, SIG_IGN)
        let tm = ThemeManager()
        _themeManager = State(initialValue: tm)
        _appState = State(initialValue: AppState(themeManager: tm))
    }

    var body: some Scene {
        WindowGroup(HarmonyTermCore.appName) {
            MainWindowView(appState: appState, themeManager: themeManager)
                .frame(minWidth: 780, minHeight: 500)
                .preferredColorScheme(themeManager.preferredColorScheme)
        }
        .defaultSize(width: 1140, height: 700)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 \(HarmonyTermCore.appName)") {
                    appState.triggerAutoUpdateCheckOnAbout = false
                    appState.isPresentingAboutSheet = true
                }

                Button("检查更新...") {
                    appState.triggerAutoUpdateCheckOnAbout = true
                    appState.isPresentingAboutSheet = true
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("新建本地终端") {
                    appState.openQuickLocalShell()
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("新建会话...") {
                    appState.isPresentingNewSessionSheet = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("导入会话...") {
                    appState.isPresentingImportSheet = true
                }
                .keyboardShortcut("i", modifiers: .command)

                Divider()

                Button("关闭标签") {
                    appState.closeActiveTab()
                }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(appState.activeTab == nil && appState.activeEditorTab == nil)
            }

            CommandGroup(replacing: .saveItem) {
                Button("保存到服务器") {
                    appState.saveActiveEditor()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(appState.activeEditorTab == nil)
            }

            CommandGroup(after: .textEditing) {
                Button("查找") {
                    appState.showFindInActiveTerminal()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(appState.activeTab == nil && appState.activeEditorTab == nil)

                Button("命令面板") {
                    appState.isPresentingCommandPalette.toggle()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("立即锁定") {
                    appState.lockApp()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!appState.isVaultInitialized || appState.isScreenLocked)

                Button("显示 / 隐藏文件面板") {
                    appState.toggleFilePanel()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(appState.activeTab?.session.protocolType != .ssh && appState.activeEditorTab == nil)

                Divider()

                Button("左右分屏") {
                    appState.splitActiveTab(axis: .horizontal)
                }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(appState.activeTab == nil)

                Button("上下分屏") {
                    appState.splitActiveTab(axis: .vertical)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(appState.activeTab == nil)

                Button("关闭分屏") {
                    appState.closeActiveSplitPane()
                }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(appState.activeTab?.splitPane == nil)
            }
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

        Settings {
            SettingsView(appState: appState, themeManager: themeManager)
        }
    }
}
