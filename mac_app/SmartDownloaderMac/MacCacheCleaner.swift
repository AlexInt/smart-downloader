import Foundation
import WebKit

// MARK: - 缓存清理（Mac 设置页「清空缓存」按钮的唯一入口）
//
// 用户的诉求是「省空间 / 让图片重新拉」，不是退出登录，所以分得很清楚：
//   清：收割下来的剧集海报（`covers/*.jpg`）+ WKWebView 的磁盘/内存/离线应用缓存；
//   不清：Cookie / localStorage / IndexedDB —— 清了站点要重新登录，属于账号状态不是缓存。
//
// 清完还要把两个收割器的「本次运行已抓过」去重表清掉，否则同一次运行里再进剧集页
// 也不会重新收割，用户会看到「清完永远没图」。

enum MacCacheCleaner {
    struct Report {
        let coverCount: Int
        let coverBytes: Int64
    }

    /// 网页缓存类型：只清缓存类，不含 cookie / 存储（见文件头说明）
    private static let webCacheTypes: Set<String> = [
        WKWebsiteDataTypeDiskCache,
        WKWebsiteDataTypeMemoryCache,
        WKWebsiteDataTypeOfflineWebApplicationCache,
    ]

    /// 封面缓存的可读占用（「12 张 · 3.4 MB」）
    static func coverSummary() -> String {
        let usage = MacCoverCache.usage()
        return "\(usage.count) 张 · \(sizeText(usage.bytes))"
    }

    /// 体积文案（B / KB / MB），与 iOS 下载页同一口径
    static func sizeText(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 B" }
        let kb = Double(bytes) / 1024
        if kb < 1 { return "\(bytes) B" }
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024)
    }

    /// 执行清理。completion 在主线程回调，带上「清掉了多少张封面、多少字节」。
    static func clear(completion: @escaping (Report) -> Void) {
        let before = MacCoverCache.clearAll()
        print("MAC_DBG [Cache] 清空封面 count=\(before.count) bytes=\(before.bytes)")
        MacCoverHarvester.forgetHarvested()
        MacRelatedHarvester.forgetHarvested()
        WKWebsiteDataStore.default().removeData(ofTypes: webCacheTypes, modifiedSince: .distantPast) {
            print("MAC_DBG [Cache] 清空网页缓存 types=\(webCacheTypes.count)（cookie/存储保留）")
            let report = Report(coverCount: before.count, coverBytes: before.bytes)
            DispatchQueue.main.async { completion(report) }
        }
    }
}
