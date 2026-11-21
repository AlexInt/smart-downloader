import Foundation

/// 已下载剧集自动清理期限（Service）：只持久化期限，不包含扫描/删除逻辑。
/// 0 = 关闭自动清理；未配置时默认 15 天（与功能首次上线的行为保持一致）。
struct DownloadRetentionPreferences {
    private let defaults: UserDefaults
    private static let storageKey = "Settings.downloadRetentionDays"
    static let defaultDays = 15

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var days: Int {
        get {
            guard defaults.object(forKey: Self.storageKey) != nil else { return Self.defaultDays }
            return max(0, defaults.integer(forKey: Self.storageKey))
        }
        nonmutating set { defaults.set(max(0, newValue), forKey: Self.storageKey) }
    }
}
