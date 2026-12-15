import Foundation

/// 主题标识。
public enum ThemeID: String, CaseIterable, Codable, Identifiable, Sendable {
    case aurora
    case nebula
    case ember
    case graphite
    case oneDark
    case nord
    case catppuccin
    case warmPaper

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .aurora: return "极光青 Aurora"
        case .nebula: return "星夜紫 Nebula"
        case .ember: return "琥珀 Ember"
        case .graphite: return "石墨 Graphite"
        case .oneDark: return "经典暗灰 One"
        case .nord: return "北欧灰蓝 Nord"
        case .catppuccin: return "柔雾蓝紫 Catppuccin"
        case .warmPaper: return "护眼暖灰 Gruvbox"
        }
    }

    public var subtitle: String {
        switch self {
        case .aurora: return "深墨蓝底 + 青绿天蓝"
        case .nebula: return "近黑紫底 + 紫罗兰靛蓝"
        case .ember: return "暖石墨底 + 琥珀橙"
        case .graphite: return "纯黑灰底 + 青柠点缀"
        case .oneDark: return "中灰低眩光 + 柔和蓝青"
        case .nord: return "雾面灰蓝 + 极地雪白"
        case .catppuccin: return "柔和低对比 + 温和浅灰"
        case .warmPaper: return "暖炭灰 + 护眼米白纸"
        }
    }
}

/// 明暗外观模式。
public enum AppearanceMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case dark
    case light

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .dark: return "深色"
        case .light: return "浅色"
        }
    }
}

/// 自动锁定时间选项（0 表示不自动锁定）。
public enum AutoLockOption: Int, CaseIterable, Identifiable, Sendable {
    case minutes5 = 5
    case minutes10 = 10
    case minutes20 = 20
    case minutes30 = 30
    case never = 0

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .minutes5: return "5 分钟"
        case .minutes10: return "10 分钟"
        case .minutes20: return "20 分钟"
        case .minutes30: return "30 分钟"
        case .never: return "不锁定"
        }
    }

    public static func normalized(minutes: Int) -> AutoLockOption {
        if minutes <= 0 { return .never }
        if let exact = AutoLockOption(rawValue: minutes) { return exact }
        if minutes <= 5 { return .minutes5 }
        if minutes <= 10 { return .minutes10 }
        if minutes <= 20 { return .minutes20 }
        return .minutes30
    }
}

/// 终端提示符深目录精简层级（0 表示关闭）。
public enum PromptDirectoryTrimOption: Int, CaseIterable, Codable, Identifiable, Sendable {
    case off = 0
    case keep1 = 1
    case keep2 = 2
    case keep3 = 3

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "关闭（完整目录）"
        case .keep1: return "保留 1 级（.../当前目录）"
        case .keep2: return "保留 2 级（.../上级/当前，推荐）"
        case .keep3: return "保留 3 级（.../上上级/上级/当前）"
        }
    }

    public var shortLabel: String {
        switch self {
        case .off: return "完整目录"
        case .keep1: return "1 级"
        case .keep2: return "2 级"
        case .keep3: return "3 级"
        }
    }

    public static func normalized(depth: Int) -> PromptDirectoryTrimOption {
        if depth <= 0 { return .off }
        if depth == 1 { return .keep1 }
        if depth == 2 { return .keep2 }
        return .keep3
    }
}

/// 软件与终端字体设置。
public struct FontSettings: Codable, Equatable, Sendable {
    /// nil 表示系统默认字体（SF Pro / 苹方）。
    public var uiFontName: String?
    public var uiFontSize: Double
    /// nil 表示系统默认等宽字体（SF Mono）。
    public var terminalFontName: String?
    public var terminalFontSize: Double
    public var terminalLineHeight: Double

    public init(
        uiFontName: String? = nil,
        uiFontSize: Double = 13,
        terminalFontName: String? = nil,
        terminalFontSize: Double = 13,
        terminalLineHeight: Double = 1.2
    ) {
        self.uiFontName = uiFontName
        self.uiFontSize = uiFontSize
        self.terminalFontName = terminalFontName
        self.terminalFontSize = terminalFontSize
        self.terminalLineHeight = terminalLineHeight
    }
}

/// 全局应用偏好设置（仅存储非敏感配置）。
public struct AppSettings: Codable, Equatable, Sendable {
    public var theme: ThemeID
    public var appearance: AppearanceMode
    public var fonts: FontSettings
    public var defaultKeepAlive: KeepAliveConfig
    public var autoReconnect: Bool
    public var autoLockMinutes: Int
    public var editorCreateBackupOnSave: Bool
    public var touchIDUnlockEnabled: Bool
    public var promptDirectoryTrimDepth: Int
    public var confirmMultilinePaste: Bool
    public var copyOnSelect: Bool
    public var optionAsMetaKey: Bool

    public var autoLockOption: AutoLockOption {
        get { AutoLockOption.normalized(minutes: autoLockMinutes) }
        set { autoLockMinutes = newValue.rawValue }
    }

    public var promptDirectoryTrimOption: PromptDirectoryTrimOption {
        get { PromptDirectoryTrimOption.normalized(depth: promptDirectoryTrimDepth) }
        set { promptDirectoryTrimDepth = newValue.rawValue }
    }

    public init(
        theme: ThemeID = .aurora,
        appearance: AppearanceMode = .system,
        fonts: FontSettings = .init(),
        defaultKeepAlive: KeepAliveConfig = .init(),
        autoReconnect: Bool = true,
        autoLockMinutes: Int = 5,
        editorCreateBackupOnSave: Bool = false,
        touchIDUnlockEnabled: Bool = false,
        promptDirectoryTrimDepth: Int = PromptDirectoryTrimOption.keep2.rawValue,
        confirmMultilinePaste: Bool = true,
        copyOnSelect: Bool = false,
        optionAsMetaKey: Bool = true
    ) {
        self.theme = theme
        self.appearance = appearance
        self.fonts = fonts
        self.defaultKeepAlive = defaultKeepAlive
        self.autoReconnect = autoReconnect
        self.autoLockMinutes = autoLockMinutes
        self.editorCreateBackupOnSave = editorCreateBackupOnSave
        self.touchIDUnlockEnabled = touchIDUnlockEnabled
        self.promptDirectoryTrimDepth = promptDirectoryTrimDepth
        self.confirmMultilinePaste = confirmMultilinePaste
        self.copyOnSelect = copyOnSelect
        self.optionAsMetaKey = optionAsMetaKey
    }

    private enum CodingKeys: String, CodingKey {
        case theme
        case appearance
        case fonts
        case defaultKeepAlive
        case autoReconnect
        case autoLockMinutes
        case editorCreateBackupOnSave
        case touchIDUnlockEnabled
        case promptDirectoryTrimDepth
        case confirmMultilinePaste
        case copyOnSelect
        case optionAsMetaKey
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.theme = try container.decodeIfPresent(ThemeID.self, forKey: .theme) ?? .aurora
        self.appearance = try container.decodeIfPresent(AppearanceMode.self, forKey: .appearance) ?? .system
        self.fonts = try container.decodeIfPresent(FontSettings.self, forKey: .fonts) ?? .init()
        self.defaultKeepAlive = try container.decodeIfPresent(KeepAliveConfig.self, forKey: .defaultKeepAlive) ?? .init()
        self.autoReconnect = try container.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? true
        self.autoLockMinutes = try container.decodeIfPresent(Int.self, forKey: .autoLockMinutes) ?? 5
        self.editorCreateBackupOnSave = try container.decodeIfPresent(Bool.self, forKey: .editorCreateBackupOnSave) ?? false
        self.touchIDUnlockEnabled = try container.decodeIfPresent(Bool.self, forKey: .touchIDUnlockEnabled) ?? false
        self.promptDirectoryTrimDepth = try container.decodeIfPresent(Int.self, forKey: .promptDirectoryTrimDepth)
            ?? PromptDirectoryTrimOption.keep2.rawValue
        self.confirmMultilinePaste = try container.decodeIfPresent(Bool.self, forKey: .confirmMultilinePaste) ?? true
        self.copyOnSelect = try container.decodeIfPresent(Bool.self, forKey: .copyOnSelect) ?? false
        self.optionAsMetaKey = try container.decodeIfPresent(Bool.self, forKey: .optionAsMetaKey) ?? true
    }
}

/// 基于 UserDefaults 的偏好设置存储（损坏时自动备份原始数据并暂停覆盖写入）。
public final class SettingsStore: @unchecked Sendable {
    private let suiteName: String?
    private let key = "harmonyterm.app.settings.v1"
    private let corruptBackupKey = "harmonyterm.app.settings.v1.corrupt"
    private let lock = NSLock()
    private var writeLockedFlag = false

    public var isWriteLocked: Bool {
        lock.withLock { writeLockedFlag }
    }

    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private func defaults() -> UserDefaults {
        if let suiteName, let custom = UserDefaults(suiteName: suiteName) {
            return custom
        }
        return .standard
    }

    public func load() -> AppSettings {
        loadSafely().settings
    }

    public func loadSafely() -> (settings: AppSettings, warning: String?) {
        let ud = defaults()
        guard let data = ud.data(forKey: key) else {
            lock.withLock { writeLockedFlag = false }
            return (AppSettings(), nil)
        }
        do {
            let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
            lock.withLock { writeLockedFlag = false }
            return (decoded, nil)
        } catch {
            ud.set(data, forKey: corruptBackupKey)
            lock.withLock { writeLockedFlag = true }
            return (AppSettings(), "偏好设置解析失败，已备份原始数据至 UserDefaults(\(corruptBackupKey)) 并回退默认值。")
        }
    }

    public func resetCorruptedAndUnlock() {
        lock.withLock {
            defaults().removeObject(forKey: key)
            writeLockedFlag = false
        }
    }

    public func save(_ settings: AppSettings) throws {
        let data = try JSONEncoder().encode(settings)
        try lock.withLock {
            if writeLockedFlag {
                throw SafeStorageError.writeLocked(fileName: key, backupPath: corruptBackupKey)
            }
            defaults().set(data, forKey: key)
        }
    }
}
