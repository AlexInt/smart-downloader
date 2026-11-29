import Foundation
import SwiftDownloadCore

/// Mac 下载偏好（B6）：保留期天数存 UserDefaults，0 = 关闭自动清理。
/// 与 iOS 设置页「下载管理」同口径（默认 15 天）。
enum DownloadPreferences {
    private static let key = "sd.retentionDays"
    static var retentionDays: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: key)
            return UserDefaults.standard.object(forKey: key) == nil ? 15 : value
        }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// 启动清理：超期未播集自动删除（Mac 暂无行为数据，全部按未播处理）。
    static func cleanOnLaunch() {
        let days = retentionDays
        guard days > 0 else { return }
        DispatchQueue.global(qos: .utility).async {
            let candidates = SDStaleCleaner.candidates(olderThanDays: days)
            guard !candidates.isEmpty else { return }
            let removed = SDStaleCleaner.clean(candidates: candidates)
            print("MAC_DBG [cleanup] launch clean removed=\(removed)/\(candidates.count)")
        }
    }
}
