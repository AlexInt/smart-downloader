import SwiftUI
import AppKit
import SwiftDownloadCore

// MARK: - Mac「我的」页（2026-12-11 用户拍板「增加如 iOS 一样的我的 tab」）
//
// iOS ProfileView 的 Mac 版：四个分类（历史 / 收藏 / 追更 / 点赞）+ 观看状态筛选。
// 口径与 iOS 同源，全部走 SwiftDownloadCore：
//   历史 = episode_actions 有播放进度的剧
//   收藏 = drama_favorites
//   追更 = 缓存里 update_status 未完结的剧
//   点赞 = episode_actions 点过赞的剧
// 「已下完」= 该剧最后一集磁盘上已下载（SDEpisodeIndex.downloadedSorts 口径）。

struct MacProfileView: View {
    enum Category: String, CaseIterable {
        case history = "历史"
        case favorites = "收藏"
        case chasing = "追更"
        case liked = "点赞"
    }

    enum WatchFilter: String, CaseIterable {
        case all = "全部"
        case finished = "已下完"
        case unfinished = "未下完"
    }

    struct Item: Identifiable {
        let id: String
        let target: SDDramaTarget
        let name: String
        let coverURL: URL?
        let progress: String
        let finished: Bool
        let canHarvestCover: Bool
        let update: SDUpdateState?
        var metadata = SDDramaCardMetadata()

        /// 后补封面时换掉 URL（列表页拿到收割结果后原地刷新，不重读库）
        func replacingCover(_ url: URL?) -> Item {
            Item(id: id, target: target, name: name, coverURL: url,
                 progress: progress, finished: finished, canHarvestCover: canHarvestCover, update: update, metadata: metadata)
        }
    }

    private static func makeItem(id: String, target: SDDramaTarget, name: String,
                                 cover: URL?, progress: String, finished: Bool, canHarvestCover: Bool = true, update: SDUpdateState? = nil) -> Item {
        Item(id: id, target: target, name: name, coverURL: cover,
             progress: progress, finished: finished, canHarvestCover: canHarvestCover, update: update)
    }

    @State private var category: Category = .favorites
    // Mac has no in-app player. Keep any imported behavior records in storage, do not present dead tabs.
    private var visibleCategories: [Category] { [.favorites, .chasing] }
    @State private var filter: WatchFilter = .all
    private enum CardOrder: String, CaseIterable {
        case original = "默认排序", high = "播放数从高到低", low = "播放数从低到高"
    }
    @AppStorage("MacProfile.playCountOrder") private var cardOrder: CardOrder = .original
    @State private var raw: [Category: [Item]] = [:]
    @State private var loading = false
    @State private var loadGeneration = 0

    var onOpenSettings: () -> Void = {}
    /// 点卡片进剧集页（2026-12-12 用户报「点击收藏的卡片不能进入剧集页」——卡片当时只是静态 VStack）
    var onOpenDrama: (SDDramaTarget) -> Void = { _ in }
    /// 外部数据变更信号（剧集页收藏/删除后关闭时 +1）：本页是常驻视图，
    /// 靠 overlay 遮住而非重新 onAppear，不监听就会一直显示旧数据。
    var dataRevision: Int = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)
            content
        }
        .background(PaperColor.paper)
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: SDDramaFavorites.didApplySync)) { _ in
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: SDDramaUpdateChecker.didChange)) { _ in
            reload()
        }
        .onChange(of: dataRevision) { _ in
            print("MAC_DBG [Profile] dataRevision=\(dataRevision) → reload")
            reload()
        }
        .onChange(of: category) { newValue in
            print("MAC_DBG [Profile] category=\(newValue.rawValue) → 补封面")
            fillMissingCovers(raw[newValue] ?? [])
        }
    }

    // MARK: - 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("我的")
                    .font(PaperFont.serif(17))
                    .foregroundStyle(PaperColor.paperInk)
                Spacer()
                // 设置入口（与 iOS「我的」页右上角同位置）
                Button(action: onOpenSettings) {
                    PaperSidebarSettingsShape()
                        .stroke(PaperColor.paperIcon, lineWidth: 1.2)
                        .frame(width: 16, height: 16)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("设置")
            }
            HStack(spacing: 8) {
                ForEach(visibleCategories, id: \.self) { item in
                    Button { category = item } label: {
                        Text(item.rawValue)
                            .font(PaperFont.cn(12, category == item ? .semibold : .regular))
                            .foregroundStyle(category == item ? PaperColor.paperInk : PaperColor.paperInkSub)
                            .padding(.horizontal, 12)
                            .frame(height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 13)
                                    .fill(category == item ? PaperColor.paperChipSel : Color.clear)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 13)
                                    .stroke(category == item ? Color.clear : PaperColor.paperFieldLine.opacity(0.8),
                                            lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            HStack(spacing: 8) {
                ForEach(WatchFilter.allCases, id: \.self) { item in
                    Button { filter = item } label: {
                        Text(item.rawValue)
                            .font(PaperFont.cn(11, filter == item ? .semibold : .regular))
                            .foregroundStyle(filter == item ? PaperColor.paperInk : PaperColor.paperFaint)
                            .padding(.horizontal, 10)
                            .frame(height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 11)
                                    .fill(filter == item ? PaperColor.paperChipSel : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Menu(cardOrder.rawValue) {
                    ForEach(CardOrder.allCases, id: \.self) { order in
                        Button(order.rawValue) { cardOrder = order }
                    }
                }.font(PaperFont.cn(11))
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        let items = filteredItems
        if category == .favorites {
            favoritesContent(items)
        } else if loading && items.isEmpty {
            VStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if items.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Text(emptyTitle)
                    .font(PaperFont.cn(13))
                    .foregroundStyle(PaperColor.paperFaint)
                Text(emptyHint)
                    .font(PaperFont.cn(11))
                    .foregroundStyle(PaperColor.paperFaint)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollView {
                posterGrid(items)
                .padding(22)
            }
        }
    }

    private func favoritesContent(_ items: [Item]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                FavoriteSyncAccountView()
                if loading && items.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else if items.isEmpty {
                    VStack(spacing: 8) {
                        Text(emptyTitle)
                            .font(PaperFont.cn(13))
                            .foregroundStyle(PaperColor.paperFaint)
                        Text(emptyHint)
                            .font(PaperFont.cn(11))
                            .foregroundStyle(PaperColor.paperFaint)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
                } else {
                    posterGrid(items)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(22)
        }
    }

    private func posterGrid(_ items: [Item]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
            ForEach(items) { item in
                card(item)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func card(_ item: Item) -> some View {
        Button {
            print("MAC_DBG [Profile] tap id=\(item.target.dramaID) name=\(item.name)")
            onOpenDrama(item.target)
        } label: {
            cardBody(item)
        }
        .buttonStyle(PosterHoverButtonStyle())
        .help(item.update?.hasUpdate == true ? "\(item.name) · 有新集" : item.name)
        .contextMenu {
            if let update = item.update, update.hasUpdate, let latest = update.latestSort {
                Button("标为已读") {
                    SDDramaUpdate.acknowledge(site: item.target.site, dramaID: item.target.dramaID, sort: latest)
                    NotificationCenter.default.post(name: SDDramaUpdateChecker.didChange, object: nil)
                }
            }
        }
    }

    private func cardBody(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                cover(item.coverURL)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(item.update?.hasUpdate == true ? PaperColor.paperGold : PaperColor.paperRule,
                                          lineWidth: item.update?.hasUpdate == true ? 1.5 : 0.5)
                    }
                if item.finished {
                    Text("已下完")
                        .font(PaperFont.cn(9))
                        .foregroundStyle(PaperColor.paper)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(PaperColor.paperCinnabar))
                        .padding(6)
                }
            }
            Text(item.name)
                .font(PaperFont.cn(12))
                .foregroundStyle(PaperColor.paperInk)
                .lineLimit(1)
            Text(item.progress.isEmpty ? "—" : item.progress)
                .font(PaperFont.cn(10)).foregroundStyle(PaperColor.paperFaint).lineLimit(1)
            Text(item.metadata.tags ?? "—")
                .font(PaperFont.cn(10)).foregroundStyle(PaperColor.paperFaint).lineLimit(1)
            HStack(spacing: 4) {
                Image(systemName: "play.fill").font(.system(size: 8))
                Text(item.metadata.displayPlayCount).font(PaperFont.cn(10, .medium)).lineLimit(1)
            }.foregroundStyle(PaperColor.paperFaint)
        }
        .frame(width: 150, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// 封面永远是**本地文件**（收割落盘的 JPEG），所以直接 NSImage 读盘：
    /// `AsyncImage` 走 URLSession，读不了 `file://`，用它会静默留白——
    /// 这正是「收藏卡片看不到封面」的第二层原因（第一层是拿了密文远链）。
    private func cover(_ url: URL?) -> some View {
        Group {
            if let url, let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(PaperColor.paperChipIdle)
                    Image(systemName: "film")
                        .font(.system(size: 18))
                        .foregroundStyle(PaperColor.paperFaint)
                }
            }
        }
        .frame(width: 150, height: 200)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var filteredItems: [Item] {
        let items = (raw[category] ?? []).filter {
            filter == .all || $0.finished == (filter == .finished)
        }
        guard cardOrder != .original else { return items }
        return SDDramaCardMetadata.ordered(items, ascending: cardOrder == .low) { $0.metadata.playCount }
    }

    private var emptyTitle: String {
        switch category {
        case .history: return "还没有观看记录"
        case .favorites: return "还没有收藏的剧"
        case .chasing: return "没有连载中的剧"
        case .liked: return "还没有点赞过的剧"
        }
    }

    private var emptyHint: String {
        switch category {
        case .history: return "在剧集页下载过剧后会出现在这里"
        case .favorites: return "在剧集页点收藏，这里就会出现"
        case .chasing: return "收藏仍在连载的剧，就能在这里追更"
        case .liked: return "在播放页点个赞，这里就会出现"
        }
    }

    // MARK: - 数据装配

    private func reload() {
        loadGeneration += 1
        let generation = loadGeneration
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = Self.loadAll()
            DispatchQueue.main.async {
                guard loadGeneration == generation else { return }
                raw = loaded
                loading = false
                print("MAC_DBG [Profile] reload " + Category.allCases
                    .map { "\($0.rawValue)=\(loaded[$0]?.count ?? 0)" }
                    .joined(separator: " "))
                fillMissingCovers(loaded[category] ?? [])
            }
        }
    }

    /// 缺封面的剧（从没进过剧集页的收藏/历史）就地补收，一次一部串行，
    /// 补到一张就把对应卡片的图换掉——不整页重载，也不闪加载态。
    ///
    /// 只补**当前分类**、每次最多 6 部：每部都要开一个隐藏 WebView 去加载剧集页，
    /// 而「追更」会列出全部缓存剧，一次全补等于后台同时开一排窗口。
    /// 同一次运行内已收割过的剧由收割器去重，切回分类不会重来。
    private func fillMissingCovers(_ items: [Item]) {
        var seen = Set<String>()
        var keys: [(site: String, dramaID: String)] = []
        for item in items where item.coverURL == nil && item.canHarvestCover {
            guard keys.count < 6 else { break }
            let key = "\(item.target.site)#\(item.target.dramaID)"
            if seen.insert(key).inserted {
                keys.append((item.target.site, item.target.dramaID))
            }
        }
        MacDramaPoster.fillMissing(keys) { site, dramaID, url in
            print("MAC_DBG [Profile] cover filled \(dramaID)")
            var updated = raw
            for (category, items) in updated {
                updated[category] = items.map { item in
                    guard item.coverURL == nil,
                          item.target.site == site,
                          item.target.dramaID == dramaID else { return item }
                    return item.replacingCover(url)
                }
            }
            raw = updated
        }
    }

    /// 四个分类一次读全（iOS 同口径：分页容器同时持有四页，滑动不闪空态）。
    private static func loadAll() -> [Category: [Item]] {
        var result: [Category: [Item]] = [:]

        // 历史：episode_actions 有播放进度的剧
        let watches: [SDEpisodeActions.DramaWatch] = []
        let watchEntries = SDDramaCache.rows(for: watches.map { ($0.site, $0.dramaID) })
        result[.history] = watches.compactMap { watch -> Item? in
            let id = "\(watch.site)#\(watch.dramaID)"
            guard let entry = watchEntries[id], let name = entry.name,
                  let total = entry.episodes.map(\.sort).max() else { return nil }
            return makeItem(id: id,
                            target: SDDramaTarget(site: watch.site, dramaID: watch.dramaID, episodeNumber: 1),
                            name: name,
                            cover: coverURL(site: watch.site, dramaID: watch.dramaID, remote: entry.cover),
                            progress: "\(watch.lastSort)集 / \(total)集",
                            finished: lastFinished(entry, site: watch.site, dramaID: watch.dramaID))
        }

        // 收藏
        let favorites = SDDramaFavorites.favorites()
        let favEntries = SDDramaCache.rows(for: favorites.map { ($0.site, $0.dramaID) })
        let updateStates = SDDramaUpdate.states(for: favorites.map { ($0.site, $0.dramaID) })
        result[.favorites] = favorites.compactMap { fav -> Item? in
            let id = "\(fav.site)#\(fav.dramaID)"
            guard let entry = favEntries[id], let name = entry.name else { return nil }
            let total = max(entry.episodes.map(\.sort).max() ?? entry.episodeCount ?? 0, updateStates[id]?.latestSort ?? 0)
            // 异端快照只存剧名和集数，等用户打开剧集页再由本端收割封面。
            let hasLocalDetails = entry.fetchedAt != nil || entry.detailFetchedAt != nil || !entry.episodes.isEmpty
            return makeItem(id: id,
                            target: SDDramaTarget(site: fav.site, dramaID: fav.dramaID, episodeNumber: 1),
                            name: name,
                            cover: coverURL(site: fav.site, dramaID: fav.dramaID, remote: entry.cover),
                            progress: total > 0 ? "\(total)集" : "",
                            finished: lastFinished(entry, site: fav.site, dramaID: fav.dramaID, onlineLatest: updateStates[id]?.latestSort), canHarvestCover: hasLocalDetails,
                            update: updateStates[id])
        }

        // 追更：缓存里连载未完结的剧
        let followed = Set(favorites.map { "\($0.site)#\($0.dramaID)" })
        result[.chasing] = SDDramaCache.cachedSummaries().compactMap { summary -> Item? in
            guard followed.contains("\(summary.site)#\(summary.dramaID)") else { return nil }
            guard let status = summary.updateStatus, !status.isEmpty,
                  !status.contains("完结"), !status.contains("全") else { return nil }
            let id = "\(summary.site)#\(summary.dramaID)"
            let entry = SDDramaCache.load(site: summary.site, dramaID: summary.dramaID)
            return makeItem(id: id,
                            target: SDDramaTarget(site: summary.site, dramaID: summary.dramaID, episodeNumber: 1),
                            name: summary.name ?? "未命名剧集",
                            cover: coverURL(site: summary.site, dramaID: summary.dramaID, remote: summary.cover),
                            progress: updateStates[id]?.hasUpdate == true ? "更新至 \(updateStates[id]?.latestSort ?? 0) 集" : status,
                            finished: entry.map { lastFinished($0, site: summary.site, dramaID: summary.dramaID, onlineLatest: updateStates[id]?.latestSort) } ?? false,
                            update: updateStates[id])
        }

        // 点赞
        let likes: [SDEpisodeActions.DramaWatch] = []
        let likeEntries = SDDramaCache.rows(for: likes.map { ($0.site, $0.dramaID) })
        result[.liked] = likes.compactMap { like -> Item? in
            let id = "\(like.site)#\(like.dramaID)"
            guard let entry = likeEntries[id], let name = entry.name else { return nil }
            let total = entry.episodes.map(\.sort).max() ?? 0
            return makeItem(id: id,
                            target: SDDramaTarget(site: like.site, dramaID: like.dramaID, episodeNumber: 1),
                            name: name,
                            cover: coverURL(site: like.site, dramaID: like.dramaID, remote: entry.cover),
                            progress: total > 0 ? "\(total)集" : "",
                            finished: lastFinished(entry, site: like.site, dramaID: like.dramaID))
        }
        let metadata = SDDramaCache.cardMetadata(for: result.values.flatMap { $0.map { ($0.target.site, $0.target.dramaID) } })
        return result.mapValues { items in
            items.map { item in
                var copy = item
                copy.metadata = metadata[item.id] ?? SDDramaCardMetadata()
                return copy
            }
        }
    }

    /// 「已下完」= 该剧最后一集在磁盘上已下载（与下载页同源：SDEpisodeIndex 磁盘索引）。
    private static func lastFinished(_ entry: SDCachedDrama, site: String, dramaID: String, onlineLatest: Int? = nil) -> Bool {
        guard let name = entry.name else { return false }
        let storage = SDDramaCache.storageName(for: name, site: site, dramaID: dramaID)
        return SDSeriesCompletion.isComplete(requiredSorts: Set(entry.episodes.map(\.sort)),
                  advertisedTotal: max(entry.episodeCount ?? 0, onlineLatest ?? 0), downloadedSorts: Set(SDEpisodeIndex.downloadedSorts(seriesName: storage)))
    }

    /// 封面只认本地收割文件：站点图床下发的 `drama_cache.cover` 是**密文**
    /// （HTTP 200 + image/png 头但字节不是图片），AsyncImage 直拉必然空白——
    /// 用户 2026-12-12 报的「收藏卡片看不到封面」就是这个。
    /// 文件名按 `site#dramaID` 哈希，所以剧集页收割过一次，这里就能直接命中。
    private static func coverURL(site: String, dramaID: String, remote: String?) -> URL? {
        MacDramaPoster.cached(site: site, dramaID: dramaID)
    }
}
