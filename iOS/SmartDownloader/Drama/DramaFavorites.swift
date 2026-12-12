import Foundation
import SQLite3
import SwiftDownloadCore

/// 剧集收藏持久化（Service）：按剧 id（site, drama_id）存 SQLite `drama_favorites` 表。
/// 用户拍板 2026-11-13：从 UserDefaults 迁到库——收藏是「关系」数据，入库后可与
/// drama_cache / episode_actions / drama_related JOIN（基于收藏的本地推荐、最近收藏排序）。
/// 语义：收藏 = 有行（created_at 记收藏时间），取消 = 删行；读写永不回退旧 UserDefaults 键。
/// AGENTS 第 5 条：Service 只做读写，无业务判断；第 7 条：建表与旧数据搬迁都在 DramaDatabase。
/// 主线程约定：调用点在主线程（与 DramaCache 同）。
struct DramaFavorites {
    /// 2026-12-12 起实现归共享包 `SDDramaFavorites`（两个 App 共用一张 drama_favorites 表与同一套语义）；
    /// 这里保留实例方法的形状，调用点零改动。收藏时间每次重置（重复收藏视为最近一次动作）。
    func isFavorite(site: String, dramaID: String) -> Bool {
        SDDramaFavorites.isFavorite(site: site, dramaID: dramaID)
    }

    func setFavorite(_ value: Bool, site: String, dramaID: String) {
        SDDramaFavorites.setFavorite(value, site: site, dramaID: dramaID)
    }

    /// 最近收藏（created_at 倒序）
    func favoriteDramas() -> [(site: String, dramaID: String, createdAt: String?)] {
        SDDramaFavorites.favorites().map { ($0.site, $0.dramaID, $0.createdAt) }
    }
}
