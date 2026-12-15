import Foundation

// MARK: - 剧集页路由偏好（Mac，Service；与 iOS DramaRoutePreferences 同口径）
//
// 浏览页点到剧集 URL 时走原生剧集页还是 Web 页。
// 默认 false = 原生剧集页；Service 只做读写，无业务判断（AGENTS 第 5 条判据）。
// 读取方是 BrowserWebView 的路由判定点，每次事件现读现判，设置页改动立即生效。
enum MacDramaRoutePreferences {
    private static let useWebKey = "DramaRoute.useWebDramaPage"

    /// true = 浏览页内直接打开 Web 剧集页（不拦路由）；
    /// false（默认）= 命中剧集 URL 推入原生剧集页
    static var useWebDramaPage: Bool {
        get { UserDefaults.standard.bool(forKey: useWebKey) }
        set { UserDefaults.standard.set(newValue, forKey: useWebKey) }
    }
}
