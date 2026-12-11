import SwiftUI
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
    }

    private static func makeItem(id: String, target: SDDramaTarget, name: String,
                                 cover: URL?, progress: String, finished: Bool) -> Item {
        Item(id: id, target: target, name: name, coverURL: cover,
             progress: progress, finished: finished)
    }

    @State private var category: Category = .history
    @State private var filter: WatchFilter = .all
    @State private var raw: [Category: [Item]] = [:]
    @State private var loading = false

    var onOpenSettings: () -> Void = {}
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
        .onChange(of: dataRevision) { _ in
            print("MAC_DBG [Profile] dataRevision=\(dataRevision) → reload")
            reload()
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
                ForEach(Category.allCases, id: \.self) { item in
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
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        let items = filteredItems
        if loading && items.isEmpty {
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
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
                    ForEach(items) { item in
                        card(item)
                    }
                }
                .padding(22)
            }
        }
    }

    private func card(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                cover(item.coverURL)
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
            if !item.progress.isEmpty {
                Text(item.progress)
                    .font(PaperFont.cn(10))
                    .foregroundStyle(PaperColor.paperFaint)
            }
        }
        .frame(width: 150, alignment: .leading)
    }

    private func cover(_ url: URL?) -> some View {
        Group {
            if let url {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(PaperColor.paperChipIdle)
                }
            } else {
                Rectangle().fill(PaperColor.paperChipIdle)
            }
        }
        .frame(width: 150, height: 200)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var filteredItems: [Item] {
        let items = raw[category] ?? []
        switch filter {
        case .all: return items
        case .finished: return items.filter(\.finished)
        case .unfinished: return items.filter { !$0.finished }
        }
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
        case .chasing: return "抓过详情且仍在连载的剧会出现在这里"
        case .liked: return "在播放页点个赞，这里就会出现"
        }
    }

    // MARK: - 数据装配

    private func reload() {
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let loaded = Self.loadAll()
            DispatchQueue.main.async {
                raw = loaded
                loading = false
                print("MAC_DBG [Profile] reload " + Category.allCases
                    .map { "\($0.rawValue)=\(loaded[$0]?.count ?? 0)" }
                    .joined(separator: " "))
            }
        }
    }

    /// 四个分类一次读全（iOS 同口径：分页容器同时持有四页，滑动不闪空态）。
    private static func loadAll() -> [Category: [Item]] {
        var result: [Category: [Item]] = [:]

        // 历史：episode_actions 有播放进度的剧
        let watches = SDEpisodeActions.watchedDramas()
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
                            finished: lastFinished(entry))
        }

        // 收藏
        let favorites = SDDramaFavorites.favorites()
        let favEntries = SDDramaCache.rows(for: favorites.map { ($0.site, $0.dramaID) })
        result[.favorites] = favorites.compactMap { fav -> Item? in
            let id = "\(fav.site)#\(fav.dramaID)"
            guard let entry = favEntries[id], let name = entry.name else { return nil }
            let total = entry.episodes.map(\.sort).max() ?? 0
            return makeItem(id: id,
                            target: SDDramaTarget(site: fav.site, dramaID: fav.dramaID, episodeNumber: 1),
                            name: name,
                            cover: coverURL(site: fav.site, dramaID: fav.dramaID, remote: entry.cover),
                            progress: total > 0 ? "\(total)集" : "",
                            finished: lastFinished(entry))
        }

        // 追更：缓存里连载未完结的剧
        result[.chasing] = SDDramaCache.cachedSummaries().compactMap { summary -> Item? in
            guard let status = summary.updateStatus, !status.isEmpty,
                  !status.contains("完结"), !status.contains("全") else { return nil }
            let id = "\(summary.site)#\(summary.dramaID)"
            let entry = SDDramaCache.load(site: summary.site, dramaID: summary.dramaID)
            return makeItem(id: id,
                            target: SDDramaTarget(site: summary.site, dramaID: summary.dramaID, episodeNumber: 1),
                            name: summary.name ?? "未命名剧集",
                            cover: coverURL(site: summary.site, dramaID: summary.dramaID, remote: summary.cover),
                            progress: status,
                            finished: entry.map(lastFinished) ?? false)
        }

        // 点赞
        let likes = SDEpisodeActions.likedDramas()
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
                            finished: lastFinished(entry))
        }
        return result
    }

    /// 「已下完」= 该剧最后一集在磁盘上已下载（与下载页同源：SDEpisodeIndex 磁盘索引）。
    private static func lastFinished(_ entry: SDCachedDrama) -> Bool {
        guard let lastSort = entry.episodes.map(\.sort).max(),
              let name = entry.name else { return false }
        let onDisk = SDEpisodeIndex.downloadedSorts(seriesName: name)
        return onDisk.contains(lastSort)
    }

    private static func coverURL(site: String, dramaID: String, remote: String?) -> URL? {
        guard let remote, !remote.isEmpty else { return nil }
        return URL(string: remote)
    }
}
