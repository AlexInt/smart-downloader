import Foundation

/// macOS 冒烟专用桩：`DramaCache` 会引用 iOS-only 的 `DramaCoverCache.validLocalURL`，
/// 而真实实现依赖 UIKit，无法在 macOS `swiftc` 下编译。冒烟只验证缓存/下载逻辑，
/// 封面本地路径返回 nil 即可；App 本体不会编译这个文件（它在 `iOS/smoke/`，不在同步源目录）。
enum DramaCoverCache {
    static func validLocalURL(site: String, dramaID: String) -> URL? { nil }
}
