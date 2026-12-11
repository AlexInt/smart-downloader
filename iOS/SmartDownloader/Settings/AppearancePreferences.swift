import PlayerCore
import SwiftUI
import Combine

/// 外观模式（2026-11-21 用户拍板）：跟随系统 / 浅色 / 深色。
/// 只描述「要哪种外观」，不含任何视图判断。
enum AppearanceMode: Int, CaseIterable, Identifiable {
    case system = 0
    case light = 1
    case dark = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    /// nil = 跟随系统（不下发 override）
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 外观偏好持久化（Service）：只读写 UserDefaults，不含判断。
struct AppearancePreferences {
    private let defaults: UserDefaults
    private static let key = "Settings.appearance"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var mode: AppearanceMode {
        get {
            guard defaults.object(forKey: Self.key) != nil,
                  let mode = AppearanceMode(rawValue: defaults.integer(forKey: Self.key)) else {
                return .system
            }
            return mode
        }
        // defaults 是引用类型，nonmutating set 允许从 let 实例写入（同 PlayerPreferences）
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.key) }
    }
}

/// App 级外观状态：设置页改、根视图读，只有一份（单窗口单根）。
/// 纸本页的颜色由 `DWColor` 的浅/深成对 token 自动跟随，这里只负责下发
/// `preferredColorScheme`；墨本页（播放器）不参与。
final class AppearanceStore: ObservableObject {
    static let shared = AppearanceStore()

    @Published var mode: AppearanceMode {
        didSet { preferences.mode = mode }
    }

    private let preferences = AppearancePreferences()

    private init() {
        mode = preferences.mode
    }
}
