import Foundation
import Combine
import SwiftDownloadCore

/// 「我的」页 ViewModel：聚合 SQLite 三张表的关系查询，产出封面墙数据。
/// View 只渲染；关系口径（历史/收藏/点赞/追更）在这里收口。
/// 主线程约定：全部状态只在主线程访问（与 DramaPageViewModel 一致）。
final class ProfileViewModel: ObservableObject {

    /// 封面墙一张卡：剧身份 + 展示字段 + 该分类的进度文案
    struct Item: Identifiable, Equatable {
        let id: String          // site#dramaID
        let target: DramaTarget
        let name: String
        let coverURL: URL?
        /// 主文案（画布「7集 / 127集」位）：按分类给不同口径
        let progress: String
        /// 收藏更新提示（封面右上角朱砂点）：只有「收藏」分类会置位，
        /// 由 drama_update_state 的 latest > baseline 现算（DramaUpdateStore）
        var hasUpdate: Bool = false
        var resumeSort: Int? = nil
        var resumeSeries: String? = nil

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.id == rhs.id && lhs.progress == rhs.progress && lhs.hasUpdate == rhs.hasUpdate && lhs.coverURL == rhs.coverURL && lhs.resumeSort == rhs.resumeSort
        }
    }

    /// 分类（画布 19:180：历史/收藏/追更/点赞）
    enum Category: String, CaseIterable {
        case history = "历史"
        case favorites = "收藏"
        case chasing = "追更"
        case liked = "点赞"
    }

    /// 观看状态筛选（画布 19:190 胶囊）。
    /// 命名即口径（审查 P1-⑬：旧名「已看完」与实际判定互斥——一集没看但下完全剧
    /// 的剧会进筛选，与用户预期相悖）。这里的判定是「剧的最后一集已下载」= 下载口径，
    /// 故叫「已下完」；播放口径的「已看完」（播放到距片尾 5s）只用于下载页逐集显示
    /// （PlaybackProgress.isFinished），两个词各管各的，勿再混用。
    enum WatchFilter: String, CaseIterable {
        case all = "全部"
        case finished = "已下完"
        case unfinished = "未下完"
    }

    /// 每个分类各自的原始列表（历史/收藏/追更/点赞一次全读，供分页左右滑直接出内容）。
    /// 分类页是 4 个同层页面，切页不能先白一下再查库——数据必须提前在手上。
    @Published private(set) var rawItems: [Category: [Item]] = [:]
    @Published var category: Category = .history
    enum CardOrder: String, CaseIterable {
        case original = "默认排序"
        case high = "播放数从高到低"
        case low = "播放数从低到高"
    }
    @Published var cardOrder: CardOrder = .original
    @Published private(set) var metadata: [String: SDDramaCardMetadata] = [:]
    @Published var watchFilter: WatchFilter = .all {
        didSet {
            print("PROFILE_DBG filter \(oldValue.rawValue) → \(watchFilter.rawValue)")
        }
    }

    /// 每个分类的「是否已下完」索引（筛选在各页独立生效）
    private var finishedIndex: [Category: [String: Bool]] = [:]

    /// 收藏剧 ID（dramaID，逗号分隔）：详情页「一键复制」用。
    /// 只取 dramaID（不带 site），与用户给的站点 API 口径一致；顺序按收藏时间倒序。
    func favoriteIDsCSV() -> String {
        let items = rawItems[.favorites] ?? []
        return items.map(\.target.dramaID).joined(separator: ",")
    }

    /// 单分类装配结果：列表 + 每部剧「已下完」索引（装配时顺手算，不再二次查库）
    private struct LoadResult {
        let items: [Item]
        let finished: [String: Bool]
    }

    /// 装配代际：快速进出二级页 / 反复 onAppear 时，后台迟到结果按代际丢弃
    private var reloadGeneration = 0
    /// 数据装配专用后台串行队列：SQLite 读每次自开自关连接，串行避免与下载管线并发读
    /// 抢 busy_timeout；装配完成回主线程赋值（并发与线程约定第 1/4 条）
    private static let loadQueue = DispatchQueue(label: "profile.reload", qos: .userInitiated)

    /// 离开页面再回来要重读（收藏/点赞可能在详情页改过）。
    /// 一次读全四个分类：分页容器同时持有 4 个页面，按需再查库会让滑动闪一下空态。
    /// 装配全在后台串行队列跑（约上百次 SQLite 读 + 逐集日志拼接），主线程只收结果——
    /// 曾在主线程同步跑 ~250 次 DramaCache.load（四分类装配 127 部 + isFinished 再 load
    /// 一遍），滑动返回的 pop 动画冻在半路 1.6s+，日志实证
    /// `Gesture: System gesture gate timed out.` + mainStall 1640（2026-11-15）。
    func reload() {
        reloadGeneration += 1
        let generation = reloadGeneration
        let started = CFAbsoluteTimeGetCurrent()
        print("PROFILE_DBG reload begin gen=\(generation)")
        Self.loadQueue.async { [weak self] in
            guard let self else { return }
            let favorites = self.favoriteItems()
            let loaded: [(Category, LoadResult)] = [
                (.history, self.historyItems()),
                (.favorites, favorites),
                (.chasing, self.chasingItems(favorites)),
                (.liked, self.likedItems()),
            ]
            let metadata = DramaCache.cardMetadata(for: loaded.flatMap { $0.1.items.map { ($0.target.site, $0.target.dramaID) } })
            let elapsed = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard generation == self.reloadGeneration else {
                    print("PROFILE_DBG reload gen=\(generation) ms=\(elapsed) → 丢弃（迟到，当前 gen=\(self.reloadGeneration)）")
                    return
                }
                var raw: [Category: [Item]] = [:]
                var index: [Category: [String: Bool]] = [:]
                for (category, result) in loaded {
                    raw[category] = result.items
                    index[category] = result.finished
                }
                self.finishedIndex = index
                self.metadata = metadata
                self.rawItems = raw
                print("PROFILE_DBG reload gen=\(generation) ms=\(elapsed) " + Category.allCases
                    .map { "\($0.rawValue)=\(raw[$0]?.count ?? 0)" }
                    .joined(separator: " ")
                    + " filter=\(self.watchFilter.rawValue)")
            }
        }
    }

    /// 某个分类（按当前观看状态筛选后）的列表：分页的每一页各取自己那份
    func items(for category: Category) -> [Item] {
        let index = finishedIndex[category] ?? [:]
        let raw = (rawItems[category] ?? []).filter {
            watchFilter == .all || (index[$0.id] ?? false) == (watchFilter == .finished)
        }
        guard cardOrder != .original else { return raw }
        return SDDramaCardMetadata.ordered(raw, ascending: cardOrder == .low) { metadata[$0.id]?.playCount }
    }

    // MARK: - 各分类的数据口径

    /// 历史：有播放进度的剧，按最近观看倒序。「x集 / 总集数」= 看过的最大集号 / 缓存总集数。
    /// 剧条目用 DramaCache.rows(for:) 批量读（一次连接，审查 P1-④）——此前逐条
    /// load 每条各开各关一次连接，封面兜底还会再 load 一遍（双重读放大）。
    private func historyItems() -> LoadResult {
        let watches = EpisodeActionsStore.watchedDramas()
        let entries = DramaCache.rows(for: watches.map { ($0.site, $0.dramaID) })
        var finished: [String: Bool] = [:]
        let items: [Item] = watches.compactMap { watch in
            let id = "\(watch.site)#\(watch.dramaID)"
            guard let entry = entries[id], let name = entry.name,
                  let total = entry.episodes.map(\.sort).max() else { return nil }
            finished[id] = Self.allEpisodesDownloaded(entry, site: watch.site, dramaID: watch.dramaID)
            let target = DramaTarget(site: watch.site, dramaID: watch.dramaID)
            let stored = DramaCache.storageName(for: name, target: target)
            let available = Set(SDEpisodeIndex.scan(seriesName: stored).bySort.keys)
            let last = entry.episodes.first { $0.sort == watch.lastSort }
            let actions = last.map { EpisodeActionsStore.actions(for: .episode(site: watch.site, dramaID: watch.dramaID, episodeID: $0.id)) }
            let next = actions?.position?.isFinished == true ? entry.episodes.map(\.sort).sorted().first(where: { $0 > watch.lastSort }) : watch.lastSort
            let resume = next.flatMap { available.contains($0) ? $0 : nil }
            return Item(id: id,
                        target: target,
                        name: name,
                        coverURL: coverURL(site: watch.site, dramaID: watch.dramaID, remote: entry.cover),
                        progress: "第 \(watch.lastSort) 集 / \(total) 集",
                        resumeSort: resume, resumeSeries: stored)
        }
        return LoadResult(items: items, finished: finished)
    }

    /// 收藏：drama_favorites 按收藏时间倒序。文案 = 缓存总集数（「127集」）
    private func favoriteItems() -> LoadResult {
        let favs = DramaFavorites().favoriteDramas()
        let entries = DramaCache.rows(for: favs.map { ($0.site, $0.dramaID) })
        // 更新状态一次批量读：hasUpdate = 线上集号 > 用户已确认集号（没检查过 = 无红点）
        let states = DramaUpdateStore.states(for: favs.map { ($0.site, $0.dramaID) })
        var finished: [String: Bool] = [:]
        let items: [Item] = favs.compactMap { fav in
            let id = "\(fav.site)#\(fav.dramaID)"
            guard let entry = entries[id], let name = entry.name else { return nil }
            let total = entry.episodes.map(\.sort).max() ?? entry.episodeCount ?? 0
            finished[id] = Self.allEpisodesDownloaded(entry, site: fav.site, dramaID: fav.dramaID)
            return Item(id: id,
                        target: DramaTarget(site: fav.site, dramaID: fav.dramaID),
                        name: name,
                        coverURL: coverURL(site: fav.site, dramaID: fav.dramaID, remote: entry.cover),
                        progress: total > 0 ? "\(total)集" : "",
                        hasUpdate: states[id]?.hasUpdate ?? false)
        }
        return LoadResult(items: items, finished: finished)
    }

    /// 追更：缓存里「连载中」的剧（update_status 非完结），按最近抓取倒序。
    /// 口径如实：追更意图目前只有站点的连载状态可依，用户自建的追更列表还不存在。
    /// SQL 已下沉 DramaCache.chasingRows()（审查 P1-④，AGENTS 5/7：VM 不写裸 SQL、
    /// 建表与查询收口 Drama 域）；「已下完」= 该行自带的最后一集已下载子查询。
    private func chasingItems(_ favorites: LoadResult) -> LoadResult {
        let entries = DramaCache.rows(for: favorites.items.map { ($0.target.site, $0.target.dramaID) })
        let items = favorites.items.compactMap { item -> Item? in
            guard let entry = entries[item.id], let status = entry.updateStatus,
                  !status.isEmpty, !status.contains("完结"), !status.contains("全") else { return nil }
            return Item(id: item.id, target: item.target, name: item.name, coverURL: item.coverURL,
                        progress: status, hasUpdate: item.hasUpdate)
        }
        return LoadResult(items: items, finished: favorites.finished)
    }

    /// 点赞：episode_actions 里点过赞的剧，按最近点赞倒序。文案 = 缓存总集数
    private func likedItems() -> LoadResult {
        let likes = EpisodeActionsStore.likedDramas()
        let entries = DramaCache.rows(for: likes.map { ($0.site, $0.dramaID) })
        var finished: [String: Bool] = [:]
        let items: [Item] = likes.compactMap { like in
            let id = "\(like.site)#\(like.dramaID)"
            guard let entry = entries[id], let name = entry.name else { return nil }
            let total = entry.episodes.map(\.sort).max() ?? 0
            finished[id] = Self.allEpisodesDownloaded(entry, site: like.site, dramaID: like.dramaID)
            return Item(id: id,
                        target: DramaTarget(site: like.site, dramaID: like.dramaID),
                        name: name,
                        coverURL: coverURL(site: like.site, dramaID: like.dramaID, remote: entry.cover),
                        progress: total > 0 ? "\(total)集" : "")
        }
        return LoadResult(items: items, finished: finished)
    }

    // MARK: - 观看状态过滤

    /// 已下完 = 剧的最后一集已下载（sort 最大集 downloaded=1）。
    /// 没下载任何集但看过结尾的情形这里判不了，如实归入「未下完」。
    /// 装配函数在 load 出 entry 的当场调用本函数，不再像旧 isFinished 那样
    /// 对每部剧单独再 load 一遍（那是滑动返回卡顿的第二大来源）。
    private static func allEpisodesDownloaded(_ entry: DramaCache.Entry, site: String, dramaID: String) -> Bool {
        guard let name = entry.name else { return false }
        let storage = DramaCache.storageName(for: name, target: DramaTarget(site: site, dramaID: dramaID))
        return SDSeriesCompletion.isComplete(requiredSorts: Set(entry.episodes.map(\.sort)),
                    advertisedTotal: entry.episodeCount, downloadedSorts: Set(SDEpisodeIndex.scan(seriesName: storage).bySort.keys))
    }

    // MARK: - 封面

    /// 封面展示路径：本地缓存（≤15 天）优先，远程 URL 兜底（与 DramaPageViewModel 同口径）。
    /// remote 由调用方从已读条目带入（审查 P1-④：旧签名在这里还会再 load 一遍整剧，
    /// 纯粹为了拿 cover——批量读重构后不再发生）
    private func coverURL(site: String, dramaID: String, remote: String?) -> URL? {
        if let local = DramaCoverCache.validLocalURL(site: site, dramaID: dramaID) {
            return local
        }
        guard let remote, !remote.isEmpty else { return nil }
        return URL(string: remote)
    }

    // MARK: - 空态文案

    func emptyMessage(for category: Category) -> String {
        switch category {
        case .history: return "还没有观看记录"
        case .favorites: return "还没有收藏的剧"
        case .chasing: return "没有连载中的剧"
        case .liked: return "还没有点赞过的剧"
        }
    }

    /// 空态第二行：说明「怎么才会有内容」，四个分类各说各的
    /// （原来一行「去浏览页看几集」放在收藏/追更/点赞上是不对的）
    func emptyHint(for category: Category) -> String {
        switch category {
        case .history: return "去浏览页看几集，这里就会有记录"
        case .favorites: return "在剧集页点收藏，这里就会出现"
        case .chasing: return "收藏仍在连载的剧，就能在这里追更"
        case .liked: return "在播放页点个赞，这里就会出现"
        }
    }

    func isDownloaded(_ id: String, category: Category) -> Bool {
        finishedIndex[category]?[id] == true
    }

    /// 封面墙卡片统计行的状态文案（按分类给，只做如实展示，不猜）
    func statusText(for category: Category) -> String {
        switch category {
        case .history: return "观看中"
        case .favorites: return "已收藏"
        case .chasing: return "连载中"
        case .liked: return "已点赞"
        }
    }
}
