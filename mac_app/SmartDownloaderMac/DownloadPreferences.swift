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

/// 启动清理：超期未播集自动删除（播放守卫走 SwiftDownloadCore 的 C1 行为数据表）。
    static var cleanMP4: Bool {
        get { UserDefaults.standard.bool(forKey: "sd.retentionIncludesMP4") }
        set { UserDefaults.standard.set(newValue, forKey: "sd.retentionIncludesMP4") }
    }

    static let cleanupDidFinish = Notification.Name("SmartDownloader.CleanupDidFinish")
    static var lastCleanupSummary: String? { UserDefaults.standard.string(forKey: "sd.lastCleanupSummary") }
    static func cleanOnLaunch() {
        let days = retentionDays
        guard days > 0 else { return }
        let includeMP4 = cleanMP4
        DispatchQueue.global(qos: .utility).async {
            let candidates = SDStaleCleaner.candidates(olderThanDays: days, includeMP4: includeMP4)
            guard !candidates.isEmpty else { return }
            var bytes: Int64 = 0
            let removed = SDStaleCleaner.clean(candidates: candidates, onRemoved: { bytes += $0.bytes }, playedGuard: { candidate in
                let playlist = candidate.playbackURL
                let identity = SDEpisodeActions.identity(seriesName: candidate.seriesName,
                                                         sort: candidate.sort,
                                                         playlistURL: playlist)
                let actions = SDEpisodeActions.actions(for: identity)
                return actions.positionTotal > 0 || actions.liked || actions.saved || retentionDays <= 0
            })
            if removed > 0 {
                let summary = "最近自动清理：\(removed) 集 · 释放 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
                UserDefaults.standard.set(summary, forKey: "sd.lastCleanupSummary")
                DispatchQueue.main.async { NotificationCenter.default.post(name: cleanupDidFinish, object: nil) }
            }
            print("MAC_DBG [cleanup] launch clean removed=\(removed)/\(candidates.count)")
        }
    }
}
