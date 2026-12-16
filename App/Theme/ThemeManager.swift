import AppKit
import HarmonyTermCore
import SwiftTerm
import SwiftUI

extension RGBAColor {
    var swiftUIColor: SwiftUI.Color {
        SwiftUI.Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    var nsColor: NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    var swiftTermColor: SwiftTerm.Color {
        SwiftTerm.Color(red8: r8, green8: g8, blue8: b8)
    }
}

/// 主题与字体管理器，负责将 ThemeCatalog 与用户设置映射到 SwiftUI / AppKit / SwiftTerm。
@Observable
@MainActor
final class ThemeManager {
    private let settingsStore: SettingsStore
    private var appearanceObservation: NSKeyValueObservation?

    var settings: AppSettings {
        didSet {
            do {
                try settingsStore.save(settings)
            } catch {
                onSettingsSaveError?("保存偏好设置失败：\(error.localizedDescription)")
            }
            applySystemAppearance()
            if settings.theme != oldValue.theme {
                applyDockIcon()
            }
            onAppearanceOrThemeChanged?()
        }
    }

    private(set) var systemIsDark: Bool
    private(set) var settingsLoadWarning: String?
    var onAppearanceOrThemeChanged: (() -> Void)?
    var onSettingsSaveError: ((String) -> Void)?
    private var hasAttachedToApp = false

    var isSettingsWriteLocked: Bool {
        settingsStore.isWriteLocked
    }

    @discardableResult
    func resetCorruptedSettingsAndUnlock() -> String? {
        settingsStore.resetCorruptedAndUnlock()
        settingsLoadWarning = nil
        do {
            try settingsStore.save(settings)
            return nil
        } catch {
            let message = "偏好设置：\(error.localizedDescription)"
            onSettingsSaveError?("重置并保存偏好设置失败：\(error.localizedDescription)")
            return message
        }
    }

    init(settingsStore: SettingsStore = SettingsStore()) {
        self.settingsStore = settingsStore
        let loaded = settingsStore.loadSafely()
        self.settings = loaded.settings
        self.settingsLoadWarning = loaded.warning
        self.systemIsDark = Self.detectSystemIsDark()
        attachToApplicationIfNeeded()
    }

    func attachToApplicationIfNeeded() {
        let app = NSApplication.shared
        applySystemAppearance(on: app)
        applyDockIcon(on: app)
        guard !hasAttachedToApp else { return }
        hasAttachedToApp = true
        let updated = Self.detectSystemIsDark(app: app)
        if updated != systemIsDark {
            systemIsDark = updated
            onAppearanceOrThemeChanged?()
        }
        appearanceObservation = app.observe(\.effectiveAppearance, options: [.new]) { [weak self] app, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let updated = Self.detectSystemIsDark(app: app)
                if updated != self.systemIsDark {
                    self.systemIsDark = updated
                    self.onAppearanceOrThemeChanged?()
                }
            }
        }
    }

    var isDark: Bool {
        switch settings.appearance {
        case .system:
            return systemIsDark
        case .dark:
            return true
        case .light:
            return false
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch settings.appearance {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }

    var palette: ThemePalette {
        ThemeCatalog.palette(for: settings.theme, isDark: isDark)
    }

    var terminalAppearanceSignature: String {
        "\(settings.theme.rawValue)|\(isDark)|\(settings.fonts.terminalFontName ?? "")|\(settings.fonts.terminalFontSize)|\(settings.copyOnSelect)|\(settings.optionAsMetaKey)"
    }

    var swiftTermAnsiColors: [SwiftTerm.Color] {
        palette.ansi16.map(\.swiftTermColor)
    }

    func uiFont(sizeOffset: CGFloat = 0, weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
        let size = max(10, CGFloat(settings.fonts.uiFontSize) + sizeOffset)
        if let customName = settings.fonts.uiFontName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customName.isEmpty {
            return .custom(customName, size: size)
        }
        return .system(size: size, weight: weight)
    }

    func terminalNSFont() -> NSFont {
        let size = max(10, CGFloat(settings.fonts.terminalFontSize))
        if let customName = settings.fonts.terminalFontName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customName.isEmpty,
           let font = NSFont(name: customName, size: size) {
            return font
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    func applyToTerminalView(_ view: LocalProcessTerminalView) {
        let p = palette
        let targetFont = terminalNSFont()
        if view.font != targetFont {
            view.font = targetFont
        }
        view.nativeForegroundColor = p.termfg.nsColor
        view.nativeBackgroundColor = p.termbg.nsColor
        view.caretColor = p.accent.nsColor
        view.caretTextColor = p.termbg.nsColor
        view.selectedTextBackgroundColor = p.sel.nsColor.withAlphaComponent(0.35)
        view.selectedTextForegroundColor = p.text.nsColor
        view.optionAsMetaKey = settings.optionAsMetaKey
        view.copyOnSelect = settings.copyOnSelect ? .clipboard : .off
        view.installColors(swiftTermAnsiColors)
    }

    private func applySystemAppearance(on app: NSApplication = NSApplication.shared) {
        switch settings.appearance {
        case .system:
            app.appearance = nil
        case .dark:
            app.appearance = NSAppearance(named: .darkAqua)
        case .light:
            app.appearance = NSAppearance(named: .aqua)
        }
    }

    private func applyDockIcon(on app: NSApplication = NSApplication.shared) {
        app.applicationIconImage = AppIconRenderer.iconImage(for: settings.theme)
    }

    private static func detectSystemIsDark(app: NSApplication? = NSApp) -> Bool {
        let appearance = app?.effectiveAppearance ?? NSAppearance.currentDrawing()
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}
