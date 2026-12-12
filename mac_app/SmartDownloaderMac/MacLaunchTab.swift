import Foundation

// MARK: - App 启动落在哪个 tab（Mac；与 iOS AppLaunchPreferences 同口径）

enum MacLaunchTab: Int, CaseIterable, Identifiable {
    case browse = 0
    case downloads = 1
    case profile = 2
    case settings = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .browse: return "浏览"
        case .downloads: return "下载"
        case .profile: return "我的"
        case .settings: return "设置"
        }
    }

    var kind: String {
        switch self {
        case .browse: return "browse"
        case .downloads: return "downloads"
        case .profile: return "profile"
        case .settings: return "settings"
        }
    }

    private static let key = "Settings.launchTab"

    /// 启动时侧边栏落在哪页（App 根读一次作为 @State 初值）
    var sidebarKind: MacSidebarItem.Kind {
        switch self {
        case .browse: return .browse
        case .downloads: return .downloads
        case .profile: return .profile
        case .settings: return .settings
        }
    }

    static var current: MacLaunchTab {
        get {
            guard UserDefaults.standard.object(forKey: key) != nil,
                  let tab = MacLaunchTab(rawValue: UserDefaults.standard.integer(forKey: key)) else {
                return .browse
            }
            return tab
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}
