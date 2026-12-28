import Foundation
import Combine

/// 原生剧集页的 ViewModel（架构评估 P8 拆分）：
/// 剧集数据/下载状态/选择状态与全部编排（缓存优先加载、选集下载、播放入口）都在这里，
/// DramaNativePage 只渲染 + 转发用户意图。
/// 主线程约定：本类全部状态只在主线程访问（GCD 版，无线程标注）
final class DramaPageViewModel: ObservableObject {
    let target: DramaTarget
    private let manager: DownloadManager
    private let fromDownloadedLibrary: Bool
    /// 收藏持久化交给 Service（AGENTS.md 第 5 条：VM 不直接写 UserDefaults）
    private let favorites = DramaFavorites()
    /// 缓存路径打开的页面没有 session：下载/刷新时现建（每集下载前仍会重调接口取新鲜直链）
    private var session: DramaSession?
    /// 封面远程 URL（缓存命中的展示 URL 是本地文件，重试拉取需要记住远程源头）
    private var remoteCoverURL: URL?
    /// 当前展示的本地封面文件修改时间：收割覆盖写过文件后据此判断「要不要重建 AsyncImage」
    private var coverLocalStamp: Date?

    @Published private(set) var loading = true
    @Published private(set) var loadError: String?
    /// 错误详情（多行、可复制）：HTTP 状态 / Content-Type / 响应片段 / 站点身份 / 时间。
    /// 用户实报「未能读取数据，因为它的格式不正确」只说现象，看不出是拦截还是协议变了，
    /// 所以错误态必须把这一段爆出来（同一份也进 PLAYER_DBG 日志）
    @Published private(set) var loadErrorDetail: String?
    @Published private(set) var info: DramaInfo?
    @Published private(set) var downloadedSorts: Set<Int> = []
    /// 收藏更新状态：baseline = 用户已确认/看过的集号，latest = 线上集号。
    /// 进页只读不清；只有真正播放了更新集才抬高 baseline（2026-11-21 用户要求）。
    @Published private(set) var updateBaseline = 0
    @Published private(set) var updateLatest: Int?
    /// 未下载集的勾选状态（集 id 维度）；只经 tapEpisode / selectAll / clearSelection 修改
    @Published private(set) var selected: Set<Int> = []
    /// 管理模式（`DramaEpisodeManagerSheet`）的勾选集合，与内联展开的 `selected` 分开：
    /// 管理态要能勾已下载/失败集做删除/重试，内联下载选择只接受未下载集。
    @Published private(set) var managedSelection: Set<Int> = []
    /// 管理面板是否呈现（剧集页「管理」入口）；View 只绑定 sheet。
    @Published var showEpisodeManager = false
    /// 页面级确认：待取消的单集 / 待删除的已下载集。View 只负责弹确认框（alert），
    /// 真正执行在 `cancelPendingDownload` / `deletePendingDownloads`，避免误触直接删。
    @Published private(set) var pendingCancelSort: Int?
    @Published private(set) var pendingDeleteSorts: Set<Int> = []
    /// 确认框标题在登记时定格：执行动作会先清 pending 状态，若标题是计算属性，
    /// 收起动画里会闪成「第 0 集」。
    @Published private(set) var pendingCancelTitle = ""
    @Published private(set) var pendingDeleteTitle = ""
    /// 当前列表是否来自本地缓存（缓存优先，刷新按钮强制更新）
    @Published private(set) var fromCache = false
    /// 触发 onChange 重载的版本号（重试按钮）
    @Published private(set) var reloadID = UUID()
    /// 封面展示路径（用户拍板 2026-11-13）：按剧集 id 的本地缓存（≤15 天）直接用文件 URL
    /// 不联网；无缓存时远程 URL 兕底展示并后台拉取落盘，成功后切到本地文件；
    /// 拉取失败保留兕底/旧文件。三个赋值点（缓存预填/收割回填/刷新）统一走这里。
    private func applyCover(_ remoteString: String?) {
        guard let remoteString, let remote = URL(string: remoteString) else { return }
        remoteCoverURL = remote
        if let local = DramaCoverCache.validLocalURL(site: target.site, dramaID: target.dramaID) {
            let stamp = DramaCoverCache.modifiedAt(local)
            let rewritten = coverLocalStamp != nil && stamp != coverLocalStamp
            coverLocalStamp = stamp
            if coverURL != local {
                print("PLAYER_DBG [Entry] cover use cache id=\(target.dramaID)")
                coverURL = local
            } else if rewritten {
                // 收割把封面文件覆盖成新图（错图纠正）后，URL 没变、AsyncImage 不会自己重读，
                // 换 id 重建一次才会真正换图（2026-11-15：错图纠正必须当场可见）
                print("PLAYER_DBG [Entry] cover cache REWRITTEN id=\(target.dramaID) → reload")
                coverReloadToken += 1
            }
            return
        }
        if coverURL != remote {
            coverURL = remote
        }
        guard !coverFetchInFlight else {
            print("PLAYER_DBG [Entry] cover fetch SKIP reason=inFlight id=\(target.dramaID)")
            return
        }
        coverFetchInFlight = true
        DramaCoverCache.fetch(site: target.site, dramaID: target.dramaID, remote: remote) { [weak self] local in
            guard let self else { return }
            self.coverFetchInFlight = false
            guard let local else { return }
            self.coverURL = local
            self.coverReloadToken += 1   // 换 id 重建 AsyncImage 指向本地文件
        }
    }

    /// 头部元数据（缓存 + 后台收割）
    @Published private(set) var coverURL: URL?
    @Published private(set) var intro: String?
    /// 话题标签（DOM 收割，空格分隔；P7）
    @Published private(set) var tags: String?
    /// tags 来源（api = 定向提取；nil = 旧缓存）：旧来源自动补采一次的判定依据
    private var tagsSource: String?
    /// 本次访问是否已触发过详情采集（缓存分支与网络分支都会调 harvestIfNeeded）
    private var hasHarvestedThisVisit = false
    /// 上次后台对账时间：同一页面实例 60s 内不重复打下载接口（SWR 节流）
    private var lastRevalidatedAt: Date?
    /// 封面拉取在飞行中标志：三个赋值点先后走到 applyCover，不重复发同一请求
    private var coverFetchInFlight = false
    /// 首屏骨架屏等待：详情已回、封面/简介还没到时，等采集完成或最多 5s
    private var firstPaintWork: DispatchWorkItem?
    /// 已下载集点播的播放入口（View 据此 fullScreenCover；View 仅在 onClose 时置 nil）。
    /// didSet 探针：退出播放页的 5.2s 主线程冻结无我们日志，先把「绑定置 nil → fullScreenCover
    /// 收起 → 详情页重现」这条链路的时间戳钉出来，与 stallProbe 的 mainStall 对照判读
    @Published var playbackRequest: ImmersivePlaybackRequest? {
        didSet {
            print("PERF_DBG exit t=\(PERF.ms()) phase=playbackBinding \(oldValue != nil && playbackRequest == nil ? "cleared" : "changed")")
        }
    }

    // MARK: 剧集详情页（390×840 设计稿）交互状态

    /// 单选集（设计稿 radiogroup 语义）：点格子只改选中态，播放/下载统一由底部 CTA 触发
    @Published private(set) var selectedSort: Int?
    @Published var isDescriptionExpanded = false
    @Published private(set) var isFavorite = false
    /// 「查看全部 ›」内联展开 13 集以后的额外集（设计稿 all-open 语义，不再是 sheet）
    @Published var showAllEpisodesInline = false
    @Published private(set) var toastText: String?
    private var toastTask: DispatchWorkItem?
    /// 最近一条 toast 的令牌：只有持有当前令牌的任务才有权清除
    private var toastToken = UUID()
    /// 封面重试令牌：换值让 AsyncImage 换 id 重建，重新发起一次图片请求
    @Published private(set) var coverReloadToken = 0
    /// 首次库对账完成前不报「下载完成」，避免进页把已有文件误报成刚下完
    private var initialLibraryApplied = false

    // MARK: 「为你推荐」与「剧集档案」（数据全部来自本地 SQLite，离线可用）

    /// 推荐剧快照，按接口 position 保序；详情整包抓取完成后刷新
    @Published private(set) var recommendations: [RecommendedDrama] = []
    private var recommendationGeneration = 0
    private static let recommendationQueue = DispatchQueue(label: "drama.recommendation-cache", qos: .userInitiated)
    /// 详情整包派生的分组展示行（View 只渲染，不碰原始 DTO）
    @Published private(set) var archiveSections: [DramaArchiveSection] = []
    /// 点击推荐卡片要推入的新剧集页；View 只置位，导航由组装根挂 destination
    @Published var recommendedTarget: DramaTarget?

    init(target: DramaTarget, manager: DownloadManager, fromDownloadedLibrary: Bool = false) {
        self.target = target
        self.manager = manager
        self.fromDownloadedLibrary = fromDownloadedLibrary
        isFavorite = favorites.isFavorite(site: target.site, dramaID: target.dramaID)
        refreshUpdateState()
        // 每次进剧集页都重抓一次详情（整包落库）：清掉进程内去重标记，
        // 同一次访问内的重复触发仍由 hasHarvestedThisVisit 挡住
        DramaMetaHarvester.harvestedKeys.remove(target.id)
    }

    #if DEBUG
    /// 模拟器视觉验收专用（启动参数 `-dramaPreview`）：不经网络、不读库，
    /// 直接注入一屏固定样本，让纸本版剧集页能一次截全所有区块。
    /// Release 不编译，也不被任何真实业务路径调用。
    /// 骨架屏定帧：保持 loading、不注入数据（配合 `-dramaSkeletonPreview` 截图）
    func holdSkeletonPreview() {
        loading = true
        loadError = nil
        info = nil
    }

    func injectPreviewData() {
        loading = false
        loadError = nil
        isFavorite = false
        info = DramaInfo(
            name: "荒岛求生：离队赢家",
            updateStatus: "已完结",
            episodes: (1...30).map {
                ApiDramaEpisode(id: $0, sort: $0, playable: $0 != 7)
            }
        )
        intro = "一场突如其来的海难，把所有人都困在了这座荒岛。资源有限、规则失效，"
            + "被排挤的人反而成了唯一看清局势的人。他带着三个人离开人群，走了一条谁都不敢走的路。"
        tags = "都市 逆袭 已完结"
        downloadedSorts = [2, 8]
        selectedSort = 1
        if DramaDebugFlags.updatePreview {
            isFavorite = true
            updateBaseline = 8
            updateLatest = 12
        }
        // 「选中 + 下载」叠加态定帧（`-dramaRingPreview active|done`）：模拟器点不了格子、
        // 也造不出真实的下载进度，而这条叠加态的环色（朱砂底上必须是纸白）只能看屏幕验收。
        // active = 塞一个假任务让 downloadPhase(1) 返回 .active(0.42)；done = 把第 1 集算作已下载
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-dramaRingPreview") {
            let mode = index + 1 < args.count ? args[index + 1] : "active"
            if mode == "done" {
                downloadedSorts.insert(1)
            } else {
                let task = DownloadTask(url: "https://preview.local/1.m3u8",
                                        title: String(format: "第%02d集", 1),
                                        seriesName: info?.name,
                                        sort: 1)
                task.state = .downloading
                task.current = 42
                task.total = 100
                manager.register(task)
            }
            print("PLAYER_DBG [Entry] preview ring injected mode=\(mode) sort=1")
        }
        recommendations = [
            RecommendedDrama(videoID: 9001, title: "渡江 · 山河起甲", cover: nil,
                             tags: ["古装", "权谋"], playCount: 1_260_000,
                             playCountText: "126.0万", serializeStatusText: "已完结",
                             contentAccessType: "free"),
            RecommendedDrama(videoID: 9002, title: "长夜将明", cover: nil,
                             tags: ["悬疑", "年代"], playCount: 862_000,
                             playCountText: "86.2万", serializeStatusText: "已完结",
                             contentAccessType: "vip"),
            RecommendedDrama(videoID: 9003, title: "山南旧事", cover: nil,
                             tags: ["年代", "寻根"], playCount: 421_000,
                             playCountText: "42.1万", serializeStatusText: "连载中",
                             contentAccessType: "free"),
            RecommendedDrama(videoID: 9004, title: "一把破刀，砍到裂土封王", cover: nil,
                             tags: ["热血", "逆袭"], playCount: 2_304_000,
                             playCountText: "230.4万", serializeStatusText: "已完结",
                             contentAccessType: "free")
        ]
        archiveSections = [
            DramaArchiveSection(title: "基础信息", rows: [
                DramaArchiveRow(label: "剧集名称", value: "荒岛求生：离队赢家"),
                DramaArchiveRow(label: "总集数", value: "30 集 · 已完结"),
                DramaArchiveRow(label: "视频规格", value: "1080×1920 · 竖屏"),
                DramaArchiveRow(label: "数据来源", value: "本地留存 · 11月14日")
            ]),
            DramaArchiveSection(title: "互动数据", rows: [
                DramaArchiveRow(label: "播放量", value: "230.4 万"),
                DramaArchiveRow(label: "点赞 / 追剧", value: "18.6 万 / 4.2 万")
            ])
        ]
    }

    /// 失败态定帧（`-dramaFailurePreview`）：模拟器造不出真实失败任务，注入两条
    /// 不同原因的失败，用来验收选集区常驻失败条与管理面板的失败行。Release 不编译。
    func injectPreviewFailure() {
        guard let info else { return }
        for (sort, message) in [(5, "连接超时，请检查网络后重试"),
                                (9, "站点返回 403（签名过期）")] {
            let task = DownloadTask(url: "https://preview.local/\(sort).m3u8",
                                    title: String(format: "第%02d集", sort),
                                    seriesName: storageName(info.name),
                                    sort: sort)
            task.state = .failed(message)
            manager.register(task)
        }
        print("PLAYER_DBG [Entry] preview failure injected sorts=5,9")
    }

    /// 管理面板定帧（`-dramaManagerSelectPreview`）：预选「两集已下载 + 两集失败」，
    /// 让删除/重试按钮处于可用态，模拟器才能截到选中样式与批量按钮。
    func selectManagedSortsForPreview(_ sorts: Set<Int>) {
        managedSelection = Set((info?.episodes ?? [])
            .filter { sorts.contains($0.sort) }
            .map(\.id))
        print("PLAYER_DBG [Entry] preview manager selection=\(managedSelection.count)")
    }

    /// 错误态定帧（`-dramaErrorPreview`）：模拟器点不了「重试」，也造不出真实的
    /// WAF 拦截页——用启动参数把错误态摊开，核对详情块会不会撑破布局、
    /// 复制按钮在长文本下是否还在屏内。Release 不编译。
    func injectPreviewError() {
        loading = false
        info = nil
        loadError = "站点返回的不是接口数据（HTTP 403，text/html）"
        loadErrorDetail = [
            "HTTP 状态：403",
            "Content-Type：text/html; charset=utf-8",
            "响应长度：2618 字节",
            "响应片段：<!DOCTYPE html><html><head><title>403 Forbidden</title></head>"
                + "<body><center><h1>403 Forbidden</h1></center><hr><center>nginx</center>"
                + "</body></html>…",
            "站点：https://preview.local",
            "剧 ID：9001",
            "时间：2026-11-15 21:30:00",
        ].joined(separator: "\n")
    }
    #endif

    // MARK: - 派生状态

    /// 该剧仍在队列（等待/下载中）的集号。单一事实源是 manager.tasks，
    /// 用计算属性跟随状态变化，不另存状态，避免与队列状态不同步。
    var queuedSorts: Set<Int> {
        guard let info else { return [] }
        return manager.queuedEpisodeSorts(forSeries: storageName(info.name))
    }

    /// 单集下载阶段：磁盘是「已完成」的账本，进行中状态取自 DownloadTask 的
    /// state / current / total。manager 会转发每个任务的 objectWillChange，
    /// 详情页 onReceive 触发刷新时这里读到的就是实时进度。
    func downloadPhase(for sort: Int) -> EpisodeDownloadPhase {
        // 磁盘账本优先，其次「该集最新任务」（tasks 头插，first 即最新尝试）。
        // 状态 → 阶段的映射只有一份：EpisodePhaseResolver。
        guard let info else {
            return EpisodePhaseResolver.phase(available: downloadedSorts.contains(sort), taskState: nil)
        }
        let task = manager.tasks.first {
            $0.seriesName == storageName(info.name) && $0.episodeSort == sort
        }
        return EpisodePhaseResolver.phase(available: downloadedSorts.contains(sort),
                                          taskState: task?.state,
                                          current: task?.current ?? 0,
                                          total: task?.total ?? 0)
    }

    /// 「下载全部」是否置灰：全部**可播**集都已落盘（用户 2026-11-15 要求）。
    /// 只要还有一集可播且没下载，就仍可点——排队中的集也算「还没下载」，
    /// 按钮保持可点，点了会如实提示「没有可下载的剧集」（与 `downloadAll` 的过滤同口径）。
    /// 没有任何可播集时不置灰：那是「站点还没开放」的信息，不该由按钮状态表达。
    var allPlayableDownloaded: Bool {
        guard let info else { return false }
        let playable = info.episodes.filter(\.playable)
        guard !playable.isEmpty else { return false }
        return playable.allSatisfy { downloadedSorts.contains($0.sort) }
    }

    /// 可下载且未入队的集（已下载、排队中、付费锁定都排除）
    var selectableEpisodes: [ApiDramaEpisode] {
        guard let info else { return [] }
        let queued = queuedSorts
        return info.episodes.filter {
            $0.playable
                && !downloadedSorts.contains($0.sort)
                && !queued.contains($0.sort)
        }
    }

    /// 头部副标题（展示串派生）
    var headerSubtitle: String {
        guard let info else { return "" }
        let base = "\(fromCache ? "本地缓存 · " : "")共 \(info.episodes.count) 集 · 可下载 \(selectableEpisodes.count) 集"
        var text = downloadedSorts.isEmpty ? base : base + " · 已下载 \(downloadedSorts.count) 集"
        if !queuedSorts.isEmpty { text += " · 排队中 \(queuedSorts.count) 集" }
        return text
    }

    /// 设计稿 3 个标签胶囊。tags 是 API/DOM 提取的空格分隔串；无数据返回空数组（不造假标签）
    var tagChips: [String] {
        guard let tags, !tags.isEmpty else { return [] }
        return Array(tags.split(separator: " ").map(String.init).prefix(3))
    }

    // 「共 N 集」不再单独出文案（选集标题右侧那行已按用户要求删掉），
    // 集数只在下面 hintText 里与「已完结 · 已下载」并列出现一次。

    /// 前 12 集固定主屏，其余每 6 集一行内联展开（设计稿 13–68 集 = 10 行 × 56pt）
    var extraEpisodeRows: Int {
        guard let info else { return 0 }
        return (max(0, info.episodes.count - 12) + 5) / 6
    }

    var hasExtraEpisodes: Bool { extraEpisodeRows > 0 }

    /// 设计稿 hint 位：保留排版，文案改用真实数据（不编「每集约 2 分钟」这类无来源文案）。
    /// 2026-11-21 起把「下载中 / 失败」也并进来，作为本剧下载摘要的唯一一行。
    var hintText: String {
        var parts = ["共 \(info?.episodes.count ?? 0) 集"]
        if let status = info?.updateStatus, !status.isEmpty { parts.append(status) }
        if !downloadedSorts.isEmpty { parts.append("已下载 \(downloadedSorts.count)") }
        if !queuedSorts.isEmpty { parts.append("下载中 \(queuedSorts.count)") }
        let failed = failedEpisodes.count
        if failed > 0 { parts.append("失败 \(failed)") }
        return parts.joined(separator: " · ")
    }

    // MARK: - 本剧下载：失败可见性与管理模式

    /// 失败集（按集号升序）。扫一遍 tasks 而不是对每集调 downloadPhase：
    /// 进度 tick 时页面会频繁重算，30 集 × tasks 的重复查找没必要。
    /// tasks 头插 → 同一集先遇到的是最新一次尝试，旧的失败尝试自动跳过。
    var failedEpisodes: [(sort: Int, message: String)] {
        guard let info else { return [] }
        let validSorts = Set(info.episodes.map(\.sort))
        var seen = Set<Int>()
        var result: [(sort: Int, message: String)] = []
        for task in manager.tasks where task.seriesName == storageName(info.name) {
            guard case .failed(let message) = task.state,
                  let sort = task.episodeSort,
                  validSorts.contains(sort),
                  !downloadedSorts.contains(sort),
                  !seen.contains(sort) else { continue }
            seen.insert(sort)
            result.append((sort, message))
        }
        return result.sorted { $0.sort < $1.sort }
    }

    /// 页面选集区 prime 位的失败摘要：单集带原因，多集只报数量 + 第一条原因，
    /// 完整原因在管理面板逐行展示（一行 350pt 放不下长错误）。
    var failureLineText: String? {
        guard let first = failedEpisodes.first else { return nil }
        if failedEpisodes.count == 1 {
            return "第 \(first.sort) 集失败：\(first.message)"
        }
        return "\(failedEpisodes.count) 集下载失败 · 第 \(first.sort) 集：\(first.message)"
    }

    var failureActionTitle: String {
        failedEpisodes.count <= 1 ? "重试" : "查看"
    }

    /// 失败提示的右侧动作：单集直接重试，多集打开管理面板并预选失败集。
    func handleFailureBannerTap() {
        guard let first = failedEpisodes.first else { return }
        print("PLAYER_DBG [Entry] failure banner tap count=\(failedEpisodes.count) first=\(first.sort)")
        if failedEpisodes.count == 1 {
            retryFailed(sort: first.sort)
        } else {
            openManager(focusFailures: true)
        }
    }

    /// 打开本剧下载管理面板；focusFailures = 失败提示「查看」进来时预选失败集。
    func openManager(focusFailures: Bool = false) {
        if focusFailures {
            let sorts = Set(failedEpisodes.map(\.sort))
            managedSelection = Set((info?.episodes ?? [])
                .filter { sorts.contains($0.sort) }
                .map(\.id))
        } else {
            managedSelection.removeAll()
        }
        showEpisodeManager = true
        print("PLAYER_DBG [Entry] manager open focusFailures=\(focusFailures) "
              + "selected=\(managedSelection.count) failed=\(failedEpisodes.count)")
    }

    /// 面板关闭：清空管理勾选，避免下次打开还带着上一轮的选择。
    func closeManager() {
        showEpisodeManager = false
        managedSelection.removeAll()
        print("PLAYER_DBG [Entry] manager close")
    }

    func isManagedSelected(_ ep: ApiDramaEpisode) -> Bool {
        managedSelection.contains(ep.id)
    }

    func toggleManaged(_ ep: ApiDramaEpisode) {
        if managedSelection.contains(ep.id) {
            managedSelection.remove(ep.id)
        } else {
            managedSelection.insert(ep.id)
        }
        print("PLAYER_DBG [Entry] manager select sort=\(ep.sort) "
              + "selected=\(managedSelection.count)")
    }

    func selectAllManaged() {
        managedSelection = Set((info?.episodes ?? []).map(\.id))
        print("PLAYER_DBG [Entry] manager selectAll count=\(managedSelection.count)")
    }

    func clearManagedSelection() {
        managedSelection.removeAll()
        print("PLAYER_DBG [Entry] manager clearSelection")
    }

    private var managedSelectedEpisodes: [ApiDramaEpisode] {
        guard let info else { return [] }
        return info.episodes.filter { managedSelection.contains($0.id) }
    }

    var managedSelectedCount: Int { managedSelection.count }

    /// 管理面板「下载」只统计**未下载、未排队、且不是失败重试**的集；
    /// 失败集归「重试」按钮，避免同一个集同时被下载和重试两条路径提交。
    var managedDownloadableCount: Int {
        managedSelectedEpisodes.filter { isManagedDownloadable($0) }.count
    }

    private func isManagedDownloadable(_ ep: ApiDramaEpisode) -> Bool {
        guard ep.playable,
              !downloadedSorts.contains(ep.sort),
              !queuedSorts.contains(ep.sort) else { return false }
        if case .failed = downloadPhase(for: ep.sort) { return false }
        return true
    }

    var managedDownloadedCount: Int {
        managedSelectedEpisodes.filter { downloadedSorts.contains($0.sort) }.count
    }

    var managedFailedCount: Int {
        managedSelectedEpisodes.filter {
            if case .failed = downloadPhase(for: $0.sort) { return true }
            return false
        }.count
    }

    var managedActiveCount: Int {
        managedSelectedEpisodes.filter { queuedSorts.contains($0.sort) }.count
    }

    /// 单集在管理面板里的短状态（状态胶囊用；View 只读，不自己判 phase）。
    func episodeStatusText(for sort: Int) -> String {
        guard let ep = info?.episodes.first(where: { $0.sort == sort }) else { return "" }
        switch downloadPhase(for: sort) {
        case .done: return "已下载"
        case .failed: return "失败"
        case .active: return "下载中"
        case .queued: return "排队中"
        case .idle: return ep.playable ? "未下载" : "未开放"
        }
    }

    /// 管理面板第二行：状态细节（失败原因 / 下载进度 / 未下载提示）。
    /// 与短状态分开，行内才能用「胶囊 + 细节」两级区分，而不是所有状态一行灰字。
    func episodeDetailText(for sort: Int) -> String {
        guard let ep = info?.episodes.first(where: { $0.sort == sort }) else { return "" }
        switch downloadPhase(for: sort) {
        case .done:
            return "可播放"
        case .failed(let message):
            return message
        case .active:
            if let task = task(for: sort), task.total > 0 {
                return "\(task.current)/\(task.total) 片"
            }
            return "正在下载"
        case .queued:
            return "等待开始"
        case .idle:
            return ep.playable ? "勾选后可下载" : "站点暂未开放"
        }
    }

    /// 该集最新任务（tasks 头插，first 即最新尝试）。
    private func task(for sort: Int) -> DownloadTask? {
        guard let info else { return nil }
        return manager.tasks.first {
            $0.seriesName == storageName(info.name) && $0.episodeSort == sort
        }
    }

    // MARK: 管理面板动作

    func downloadManagedSelection() {
        let chosen = managedSelectedEpisodes.filter { isManagedDownloadable($0) }
        let requested = managedSelection.count
        managedSelection.removeAll()
        let accepted = enqueue(chosen, requested: requested)
        if accepted == requested, accepted > 0 {
            showToast("已加入下载队列：\(accepted) 集")
        }
    }

    func deleteManagedSelection() {
        let sorts = Set(managedSelectedEpisodes
            .filter { downloadedSorts.contains($0.sort) }
            .map(\.sort))
        guard !sorts.isEmpty else {
            showToast("所选集没有已下载内容")
            return
        }
        managedSelection.removeAll()
        deleteDownloaded(sorts: sorts)
    }

    func retryManagedSelection() {
        let failed = managedSelectedEpisodes.filter {
            if case .failed = downloadPhase(for: $0.sort) { return true }
            return false
        }
        guard !failed.isEmpty else {
            showToast("所选集没有失败任务")
            return
        }
        managedSelection.removeAll()
        let accepted = enqueue(failed, requested: failed.count)
        if accepted == failed.count, accepted > 0 {
            showToast("正在重试 \(accepted) 集")
        }
    }

    func cancelManagedSelection() {
        let sorts = Set(managedSelectedEpisodes
            .filter { queuedSorts.contains($0.sort) }
            .map(\.sort))
        guard !sorts.isEmpty else {
            showToast("所选集没有进行中的下载")
            return
        }
        managedSelection.removeAll()
        cancelDownloads(sorts: sorts)
    }

    /// 删除本剧全部已下载集（管理面板标题区入口；调用前 View 已弹确认）。
    func deleteAllDownloaded() {
        managedSelection.removeAll()
        deleteDownloaded(sorts: downloadedSorts)
    }

    // MARK: - 用户意图（主屏格子直点，已移除底部 CTA）

    func toggleDescription() { isDescriptionExpanded.toggle() }

    func toggleFavorite() {
        let next = !isFavorite
        guard favorites.setFavorite(next, site: target.site, dramaID: target.dramaID) else {
            showToast("无法保存收藏，请重试")
            return
        }
        isFavorite = next
        if isFavorite {
            // 加入收藏当场把「已确认集号」钉成当前看到的集号：收藏本身不算「有更新」
            DramaUpdateStore.acknowledge(site: target.site, dramaID: target.dramaID,
                                         sort: info?.episodes.map(\.sort).max() ?? 0)
        }
        refreshUpdateState()
        AppHaptics.light()   // 收藏切换：动作确认（行业惯例）
        showToast(isFavorite ? "已加入收藏" : "已取消收藏")
    }

    func reloadSyncedFavorite() {
        let current = favorites.isFavorite(site: target.site, dramaID: target.dramaID)
        guard isFavorite != current else { return }
        isFavorite = current
        refreshUpdateState()
    }

    /// 封面占位「点击重试」：重新走一次封面缓存拉取（有本地旧文件时拉取失败也保留旧图）；
    /// 连远程 URL 都没有时清掉进程内去重，重新收割元数据再回填头部
    func retryCover() {
        guard let remote = remoteCoverURL else {
            DramaMetaHarvester.harvestedKeys.remove(target.id)
            DramaMetaHarvester.harvest(target: target) { [weak self] in
                self?.preloadHeaderFromCache()
            }
            return
        }
        coverReloadToken += 1
        DramaCoverCache.fetch(site: target.site, dramaID: target.dramaID, remote: remote) { [weak self] local in
            guard let self, let local else { return }
            self.coverURL = local
            self.coverReloadToken += 1   // 换 id 重建 AsyncImage，指向本地文件
        }
    }

    /// 2 秒后自动消失（用户指定）。取消旧 WorkItem + UUID 令牌：连续提示时旧任务
    /// 因令牌不匹配不会误清新提示，最后一条只要令牌仍匹配就必须无条件清掉（不留永久挂着的 toast）。
    func showToast(_ text: String) {
        toastTask?.cancel()
        let token = UUID()
        toastToken = token
        toastText = text
        print("PLAYER_DBG [VM] drama showToast text=\(text)")
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.toastToken == token else {
                print("PLAYER_DBG [VM] drama showToast dismiss SKIP reason=staleToken")
                return
            }
            self.toastText = nil
            print("PLAYER_DBG [VM] drama showToast dismiss reason=timeout2s")
        }
        toastTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    /// 重试按钮：换 reload 版本号触发 onChange 重新加载
    func reload() { reloadID = UUID() }

    /// 强制更新：走网络拉取并按集 ID 合并新集（保留下载标记）；详情采集也强制重抓
    /// - Parameters:
    ///   - quiet: 静默刷新。下拉刷新必须用它——`loading` 一置真整页会退回骨架屏，
    ///     海报和页内容当场消失，指示器还悬在上头，等于自己把自己拆了。
    ///     静默模式下网络失败也不撕页面（有内容就只弹提示条）。
    ///   - completion: 拉取结束回调，**带成功布尔**（成功与失败都回）。下拉刷新靠它
    ///     区分「已更新」与「失败」——曾经失败也回调、页面一律演「已更新」，
    ///     网络断了反而告诉用户更新成功，是明确的谎报。
    func refresh(quiet: Bool = false, completion: ((Bool) -> Void)? = nil) {
        fetchAndCache(forceHarvest: true, quiet: quiet, completion: completion)
    }

    func selectAll() { selected = Set(selectableEpisodes.map(\.id)) }
    func clearSelection() { selected.removeAll() }

    /// 提交下载所选：过滤选中集中已排队/已下载的集，立即清空选择防连点二次提交。
    /// 返回真正入队的集数，调用方据此决定是否再补成功提示（避免被部分跳过提示覆盖）。
    @discardableResult
    func startDownload() -> Int {
        guard let info else { return 0 }
        let requested = selected.count
        let chosen = info.episodes
            .filter { selected.contains($0.id) && $0.playable
                && !downloadedSorts.contains($0.sort)
                && !queuedSorts.contains($0.sort) }
            .sorted { $0.sort < $1.sort }
        selected.removeAll()
        return enqueue(chosen, requested: requested)
    }

    /// 统一入队：建 session、过滤空批、提示部分跳过，最后交给既有调度器。
    /// 直点、下载全部、管理面板、失败重试都走这里，保证并发上限与新鲜直链口径一致。
    @discardableResult
    private func enqueue(_ chosen: [ApiDramaEpisode], requested: Int) -> Int {
        guard !chosen.isEmpty else {
            if requested > 0 {
                print("PLAYER_DBG [CHECK] enqueue DROP-ALL reason=notPlayable requested=\(requested)")
                showToast("所选 \(requested) 集暂无可下载项（站点未开放或已在队列）")
            }
            return 0
        }
        guard let info else { return 0 }
        // 缓存路径打开的页面没有 session：现建一个（每集下载前仍会重调接口取新鲜直链）
        let session = self.session ?? DramaSession(target: target)
        self.session = session
        AppHaptics.light()   // 入队确认：用户动作已被接受（行业惯例轻触）
        if chosen.count < requested {
            // 部分选中集因站点权限/重复被过滤：如实报告，不再静默丢弃
            print("PLAYER_DBG [CHECK] enqueue DROP-PARTIAL requested=\(requested) chosen=\(chosen.count)")
            showToast("已入队 \(chosen.count) 集，\(requested - chosen.count) 集跳过（未开放或已在队列）")
        }
        print("PLAYER_DBG [Entry] enqueue count=\(chosen.count) requested=\(requested)")
        SeriesDownloadCoordinator.start(target: target, seriesName: storageName(info.name),
                                        episodes: chosen, manager: manager, session: session)
        return chosen.count
    }

    // MARK: - 格子直点 / 批量 / 推荐跳转

    /// 主屏选集格子直点（2026-11-21 语义修订）：
    /// 已下载 → 播放；下载中/排队 → 只提示，长按菜单才取消（点一下不再直接删任务）；
    /// 失败 → 直接重试；未下载且可播 → 直接下载该集；锁定 → 如实提示。
    /// 「查看全部」面板仍用 tapEpisode 的多选语义，两条路径互不干扰。
    func tapEpisodeDirect(_ ep: ApiDramaEpisode) {
        if downloadedSorts.contains(ep.sort) {
            selectedSort = ep.sort
            makePlaybackRequest(for: ep)
        } else if queuedSorts.contains(ep.sort) {
            print("PLAYER_DBG [Entry] tapEpisodeDirect SKIP reason=alreadyQueued sort=\(ep.sort)")
            showToast("第 \(ep.sort) 集正在下载，长按可取消")
        } else if case .failed = downloadPhase(for: ep.sort) {
            retryFailed(sort: ep.sort)
        } else if !ep.playable {
            print("PLAYER_DBG [CHECK] tapEpisodeDirect REFUSE reason=notPlayable sort=\(ep.sort) id=\(ep.id)")
            showToast("第 \(ep.sort) 集站点未开放下载")
        } else {
            selectedSort = ep.sort
            selected = [ep.id]
            let accepted = startDownload()
            if accepted > 0 {
                showToast("已加入下载队列：第 \(ep.sort) 集")
            }
        }
    }

    /// 设计稿「下载全部」：把全部可下且未入队的集一次交给 SeriesDownloadCoordinator
    ///（仍是最多 2 集并行、每集下载前重取新鲜直链），不绕过现有调度。
    func downloadAll() {
        guard let info else { return }
        let pending = info.episodes.filter {
            $0.playable && !downloadedSorts.contains($0.sort) && !queuedSorts.contains($0.sort)
        }
        guard !pending.isEmpty else {
            showToast("没有可下载的剧集")
            return
        }
        selected = Set(pending.map(\.id))
        let accepted = startDownload()
        if accepted == pending.count {
            showToast("已加入下载队列：\(accepted) 集")
        }
    }

    // MARK: - 单集取消 / 删除 / 重试（页面与确认弹窗共用）

    /// 页面长按「取消下载」：只登记待确认，View 弹确认框后才真正删任务。
    func requestCancel(sort: Int) {
        pendingCancelSort = sort
        pendingCancelTitle = "取消第 \(sort) 集下载？"
        print("PLAYER_DBG [Entry] requestCancel sort=\(sort)")
    }

    func clearPendingCancel() {
        // 标题保留到下一次 requestCancel：清空会在 alert 收起动画里闪成空标题。
        pendingCancelSort = nil
    }

    func cancelPendingDownload() {
        guard let sort = pendingCancelSort else { return }
        clearPendingCancel()
        cancelDownloads(sorts: [sort])
    }

    /// 页面长按「删除本集」：与取消分开确认，避免把「删任务」和「删已下载文件」混成一步。
    func requestDelete(sorts: Set<Int>) {
        pendingDeleteSorts = sorts
        pendingDeleteTitle = "删除已下载的 \(sorts.count) 集？"
        print("PLAYER_DBG [Entry] requestDelete sorts=\(sorts.sorted())")
    }

    func clearPendingDelete() {
        // 同上：标题保留，等下一次 requestDelete 覆盖。
        pendingDeleteSorts = []
    }

    func deletePendingDownloads() {
        let sorts = pendingDeleteSorts
        clearPendingDelete()
        deleteDownloaded(sorts: sorts)
    }

    /// 取消一批进行中的下载：复用 DownloadManager.remove —— 它置 isCancelled、删半成品、
    /// 清行为数据并移出队列；引擎在切片间隙检查 isCancelled 后收尾。
    func cancelDownloads(sorts: Set<Int>) {
        guard !sorts.isEmpty, let info else { return }
        let tasks = manager.tasks.filter {
            $0.seriesName == storageName(info.name)
                && !$0.state.isFinished
                && ($0.episodeSort.map(sorts.contains) ?? false)
        }
        guard !tasks.isEmpty else {
            showToast("所选集不在下载队列")
            return
        }
        for task in tasks { manager.remove(task) }
        AppHaptics.warning()
        let cancelledSorts = tasks.compactMap {
            DownloadManager.episodeSort(fromFolderName: $0.title)
        }
        print("PLAYER_DBG [Entry] cancelDownloads count=\(tasks.count) sorts=\(cancelledSorts.sorted())")
        showToast(tasks.count == 1
                  ? "已取消第 \(cancelledSorts.first ?? 0) 集下载"
                  : "已取消 \(tasks.count) 集下载")
    }

    /// 删除一批已下载集：文件 / tasks / 行为数据三处收口交给 DownloadManager，
    /// VM 只负责刷新磁盘账本与提示。任务不在册的历史目录由 Manager 兜底删除。
    func deleteDownloaded(sorts: Set<Int>) {
        guard !sorts.isEmpty, let info else { return }
        let deletedCount = manager.deleteDownloadedEpisodes(seriesName: storageName(info.name), sorts: sorts)
        guard deletedCount > 0 else {
            showToast("没有找到可删除的下载记录")
            return
        }
        refreshDownloadedSorts()
        AppHaptics.warning()
        print("PLAYER_DBG [Entry] deleteDownloaded count=\(deletedCount) sorts=\(sorts.sorted())")
        showToast("已删除 \(deletedCount) 集下载")
    }

    /// 单集失败重试：重新走 enqueue（重取新鲜直链），不复用失败任务的旧签名 URL。
    func retryFailed(sort: Int) {
        guard let ep = info?.episodes.first(where: { $0.sort == sort }) else { return }
        let accepted = enqueue([ep], requested: 1)
        if accepted > 0 {
            showToast("正在重试第 \(sort) 集")
        }
    }

    /// 推荐卡片点击：站点地址从当前页 target 推导，代码内不硬编码站点（AGENTS.md 第 2 条）。
    /// 只置位，导航由 DramaNativePage 挂的 navigationDestination 负责。
    func openRecommendation(_ item: RecommendedDrama) {
        let next = DramaTarget(site: target.site, dramaID: String(item.videoID))
        print("PLAYER_DBG [Entry] reco tap -> \(next.id) title=\(item.displayTitle)")
        recommendedTarget = next
    }

    /// 推荐与档案都读本地 SQLite：drama_related 快照 + api_detail 整包解码，离线可用。
    /// 进页先读一次（有缓存即可显示），详情收割完成后再读一次拿最新字段。
    func refreshRecommendations() {
        recommendationGeneration += 1
        let generation = recommendationGeneration
        let site = target.site, dramaID = target.dramaID
        Self.recommendationQueue.async { [weak self] in
            let cards = DramaCache.relatedDramas(site: site, dramaID: dramaID)
            let fetchedAt = DramaCache.load(site: site, dramaID: dramaID)?.fetchedAt
            let sections = DramaArchive.sections(from: DramaCache.detailData(site: site, dramaID: dramaID),
                                                  fetchedAt: fetchedAt)
            DispatchQueue.main.async {
                guard let self, self.recommendationGeneration == generation else { return }
                self.recommendations = cards
                self.archiveSections = sections
                print("PLAYER_DBG [Entry] reco refresh count=\(cards.count) archiveSections=\(sections.count)")
            }
        }
    }

    // MARK: - 加载编排

    func load() {
        loading = true
        loadError = nil
        selected = []
        // 缓存优先（SWR，用户拍板 2026-11-13）：同一剧集第二次打开直接读本地展示，
        // 同时后台拉下载接口对账（revalidateIfNeeded），不再「不点 ↻ 就永远旧」
        if let entry = DramaCache.load(site: target.site, dramaID: target.dramaID),
           let info = DramaCache.dramaInfo(from: entry) {
            self.info = info
            fromCache = true
            refreshUpdateState()
            applyLibraryState(for: info)
            // 首屏观感（2026-11-21 用户实报「骨架屏消失太早」）：缓存有封面和简介就
            // 立即放行（SWR 秒出）；缺任一项说明头部还没齐，保持骨架屏等采集补上
            let headerMissing = coverURL == nil || intro == nil
            if headerMissing && !fromDownloadedLibrary {
                holdLoadingForFirstPaint()
            } else {
                loading = false
            }
            #if DEBUG && targetEnvironment(simulator)
            if fromDownloadedLibrary && ProcessInfo.processInfo.arguments.contains("-downloadManagementPreview") {
                // Synthetic download-library acceptance must not contact a site.
                finishFirstPaint()
                return
            }
            #endif
            harvestIfNeeded { [weak self] in self?.finishFirstPaint() }
            revalidateIfNeeded()
            return
        }
        fetchAndCache()
    }

    /// 读取收藏更新状态：进页/刷新只读，不再自动把 baseline 抬到最新。
    /// 用户实际播放了某一集后，`acknowledgeUpdate(seen:)` 才把它抬到该集号。
    func refreshUpdateState() {
        guard isFavorite else {
            updateBaseline = 0
            updateLatest = nil
            return
        }
        let key = "\(target.site)#\(target.dramaID)"
        let state = DramaUpdateStore.states(for: [(target.site, target.dramaID)])[key]
        let cacheMax = info?.episodes.map(\.sort).max() ?? 0
        updateBaseline = state?.baselineSort ?? cacheMax
        updateLatest = state?.latestSort
        print("PLAYER_DBG [Update] page state baseline=\(updateBaseline) latest=\(updateLatest.map(String.init) ?? "nil")")
    }

    /// 某一集是否属于「未看过的更新集」：收藏剧 + latest > baseline + 该集号在区间内。
    func hasEpisodeUpdate(sort: Int) -> Bool {
        guard isFavorite, let latest = updateLatest else { return false }
        return sort > updateBaseline && sort <= latest
    }

    /// 真正播放了某一集：把已读基线抬到该集号（只升不降），更新角标随播放逐步消失。
    private func acknowledgeUpdate(seen sort: Int) {
        guard sort > 0, isFavorite, sort > updateBaseline else { return }
        DramaUpdateStore.acknowledge(site: target.site, dramaID: target.dramaID, sort: sort)
        updateBaseline = sort
        print("PLAYER_DBG [Update] page acknowledge sort=\(sort) baseline=\(updateBaseline)")
    }

    /// SWR 后台对账：进页即用缓存展示，同时拉下载接口（集列表/可播标记/剧名）——
    /// 失败静默保留缓存；成功与内存 info 归一化对比，**有 diff 才落库+刷新**
    /// （无 diff 不写库不重绘）。60s 内存节流防快速进出页打爆接口；↻ 刷新按钮
    /// 走 fetchAndCache(forceHarvest:) 强制路径，不经这里。
    private func revalidateIfNeeded() {
        if let last = lastRevalidatedAt, Date().timeIntervalSince(last) < 60 {
            print("PLAYER_DBG [Entry] revalidate SKIP reason=ttl \(Int(Date().timeIntervalSince(last)))s<60s")
            return
        }
        lastRevalidatedAt = Date()
        print("PLAYER_DBG [Entry] revalidate begin cachedEpisodes=\(info?.episodes.count ?? 0)")
        let session = self.session ?? DramaSession(target: target)
        self.session = session
        session.fetchInfo { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let fresh):
                // 归一化：把本地下载状态并进 fresh，对比才是「远端是否真的有变化」
                //（fresh 自接口来，downloaded/folder 恒为空，不并集则每次都假 diff）
                let merged = self.mergedWithLocalState(fresh)
                // 只刷新更新状态，不自动回执：用户还没看新集时红边/「新」标记要保留
                self.refreshUpdateState()
                guard merged != self.info else {
                    print("PLAYER_DBG [Entry] revalidate NO-DIFF episodes=\(fresh.episodes.count)")
                    return
                }
                let oldSorts = self.info?.episodes.map(\.sort) ?? []
                let newSorts = Set(fresh.episodes.map(\.sort))
                let added = newSorts.subtracting(oldSorts).sorted()
                let removed = Set(oldSorts).subtracting(newSorts).sorted()
                DramaCache.saveInfo(site: self.target.site, dramaID: self.target.dramaID, info: merged)
                self.info = merged
                self.fromCache = false
                self.applyLibraryState(for: merged)
                self.refreshRecommendations()
                print("PLAYER_DBG [CHECK] revalidate UPDATED episodes=\(fresh.episodes.count) added=\(added) removed=\(removed)")
            case .failure(let error):
                print("PLAYER_DBG [Entry] revalidate FAIL keep-cache err=\(error.localizedDescription)")
            }
        }
    }

    /// 把当前内存 info 的下载状态（downloaded/folder，按集 id）并进接口 fresh 数据：
    /// 接口不携本地下载态，直接对比/赋值会把已下载集抹成未下载
    private func mergedWithLocalState(_ fresh: DramaInfo) -> DramaInfo {
        let oldByID = Dictionary(self.info?.episodes.map { ($0.id, $0) } ?? [],
                                 uniquingKeysWith: { a, _ in a })
        let episodes = fresh.episodes.map { ep -> ApiDramaEpisode in
            guard let old = oldByID[ep.id] else { return ep }
            return ApiDramaEpisode(id: ep.id, sort: ep.sort, playable: ep.playable,
                                downloaded: old.downloaded, folder: old.folder)
        }
        return DramaInfo(name: fresh.name, updateStatus: fresh.updateStatus, episodes: episodes)
    }

    /// 缓存里已有的封面/简介/标签先上头部（无网络也能显示）
    func preloadHeaderFromCache() {
        if let entry = DramaCache.load(site: target.site, dramaID: target.dramaID) {
            applyCover(entry.cover)
            if let introText = entry.intro, !introText.isEmpty { intro = introText }
            // 空串 = 采集失败，不是「已缓存」：归 nil 才能让 harvestIfNeeded 继续收割
            tags = entry.tags.flatMap { $0.isEmpty ? nil : $0 }
            tagsSource = entry.tagsSource
        }
        // 有缓存就先亮出推荐与档案，不等后台收割
        refreshRecommendations()
    }

    /// 任一任务状态变化时重算已下载集；新落盘的集给一条完成 toast（下载提示）。
    /// 只做内存比对，不每 tick 写库。
    private var seriesScanGeneration = 0
    private var applyingLibraryState = false
    func refreshDownloadedSorts() {
        guard !applyingLibraryState, let info else { return }
        let name = storageName(info.name)
        seriesScanGeneration &+= 1
        let generation = seriesScanGeneration
        manager.scanEpisodeFolders(forSeries: name) { [weak self] folders in
            guard let self, self.seriesScanGeneration == generation,
                  self.info.map({ self.storageName($0.name) }) == name else { return }
            let fresh = Set(folders.keys)
            let newlyDone = fresh.subtracting(self.downloadedSorts)
            self.downloadedSorts = fresh
            if self.fromDownloadedLibrary, let info = self.info {
                self.info = self.addingLocalOnlyEpisodes(to: info, folders: folders)
            }
            if self.initialLibraryApplied, let sort = newlyDone.min() {
                self.showToast("第 \(sort) 集下载完成")
            }
        }
    }

    private func fetchAndCache(forceHarvest: Bool = false,
                               quiet: Bool = false,
                               completion: ((Bool) -> Void)? = nil) {
        if !quiet { loading = true }
        loadError = nil
        loadErrorDetail = nil
        print("PLAYER_DBG [Entry] fetch begin quiet=\(quiet) forceHarvest=\(forceHarvest) site=\(target.site) dramaID=\(target.dramaID)")
        let session = DramaSession(target: target)
        self.session = session
        session.fetchInfo { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let info):
                self.info = info
                self.fromCache = false
                self.lastRevalidatedAt = Date()   // 刚与服务器对过账，同实例 60s 内不再重复拉
                DramaCache.saveInfo(site: self.target.site, dramaID: self.target.dramaID, info: info)
                // 只刷新更新状态，不自动回执（同上）
                self.refreshUpdateState()
                self.applyLibraryState(for: info)
                self.refreshRecommendations()
                if !quiet {
                    // 详情回来了但封面/简介/推荐还在采集：骨架屏继续显示，等采集完成
                    // 或 5s 超时，避免出现「只有选集、头部全空」的半成品页
                    self.holdLoadingForFirstPaint()
                }
                self.harvestIfNeeded(force: forceHarvest) { [weak self] in
                    self?.finishFirstPaint()
                }
                print("PLAYER_DBG [Entry] fetch OK quiet=\(quiet) name=\(info.name) episodes=\(info.episodes.count)")
                completion?(true)
            case .failure(let error):
                // 有缓存时网络失败不白屏：回退缓存继续用
                let hadMemoryInfo = self.info != nil
                let detail = Self.diagnosticText(for: error, target: self.target)
                let cached = DramaCache.load(site: self.target.site, dramaID: self.target.dramaID)
                    .flatMap { DramaCache.dramaInfo(from: $0) }
                if let cached {
                    self.info = cached
                    self.fromCache = true
                    self.applyLibraryState(for: cached)
                }
                // 静默刷新（下拉刷新）：页面上已经有内容，不能因为一次网络抖动
                // 就整页换成错误态——只弹一条提示条，用户自己决定要不要再拉。
                // **无条件弹**（旧版只在「无缓存且已有内存内容」时弹，有缓存时静默吞掉，
                // 下拉刷新失败就成了什么都不发生，用户以为刷过了）。
                // 提示条带上错误摘要：只说「刷新失败」等于把真实原因藏起来，
                // 用户没法判断是站点拦截、网络断了还是协议变了
                if quiet, self.info != nil {
                    self.showToast("刷新失败：\(Self.shortReason(for: error))")
                    self.loadErrorDetail = detail
                } else if self.info == nil {
                    self.loadError = error.localizedDescription
                    self.loadErrorDetail = detail
                }
                print("PLAYER_DBG [Entry] fetch FAIL quiet=\(quiet) hasCache=\(cached != nil) hadMemoryInfo=\(hadMemoryInfo) error=\(error.localizedDescription)")
                print("PLAYER_DBG [CHECK] Entry errorDetail\n\(detail)")
                if !quiet { self.loading = false }
                completion?(false)
            }
        }
    }

    // MARK: - 失败诊断（错误态详情块 + 日志共用）

    /// 失败详情：网络层事实（状态码/类型/响应片段）+ 站点身份 + 时间。
    /// 一次失败就是一条可复制的证据链，不靠追问「你那边显示什么」。
    static func diagnosticText(for error: Error, target: DramaTarget) -> String {
        var lines: [String] = []
        if let drama = error as? DramaError {
            lines.append(drama.diagnostic)
        } else {
            let ns = error as NSError
            lines.append("类型：\(ns.domain)(\(ns.code))")
            lines.append("描述：\(error.localizedDescription)")
            if let debug = ns.userInfo[NSDebugDescriptionErrorKey] {
                lines.append("调试：\(debug)")
            }
        }
        lines.append("站点：\(target.site)")
        lines.append("剧 ID：\(target.dramaID)")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        lines.append("时间：\(formatter.string(from: Date()))")
        return lines.joined(separator: "\n")
    }

    /// 提示条的一句话原因（提示条只有一行，取错误描述并截断）
    static func shortReason(for error: Error) -> String {
        let text = error.localizedDescription
        return text.count > 28 ? String(text.prefix(28)) + "…" : text
    }

    private var resolvedStorageName: String?
    private func storageName(_ displayName: String) -> String {
        resolvedStorageName ?? displayName
    }

    private func applyLibraryState(for info: DramaInfo) {
        let name = DramaCache.storageName(for: info.name, target: target)
        resolvedStorageName = name
        applyingLibraryState = true
        seriesScanGeneration &+= 1
        let generation = seriesScanGeneration
        manager.scanEpisodeFolders(forSeries: name, collectLegacy: true) { [weak self] folders in
            guard let self, self.seriesScanGeneration == generation,
                  self.resolvedStorageName == name else { return }
            self.applyingLibraryState = false
            self.downloadedSorts = Set(folders.keys)
            let visible = self.addingLocalOnlyEpisodes(to: info, folders: folders)
            if self.fromDownloadedLibrary { self.info = visible }
            self.ensureSelection(for: visible)
            self.initialLibraryApplied = true
            DramaCache.reconcileDownloaded(site: self.target.site, dramaID: self.target.dramaID, folders: folders)
        }
    }

    private func addingLocalOnlyEpisodes(to info: DramaInfo, folders: [Int: String]) -> DramaInfo {
        guard fromDownloadedLibrary else { return info }
        let online = info.episodes.filter { $0.id > 0 }
        let known = Set(online.map(\.sort))
        let local = folders.compactMap { sort, folder -> ApiDramaEpisode? in
            guard sort > 0, !known.contains(sort) else { return nil }
            return ApiDramaEpisode(id: -sort, sort: sort, playable: false, downloaded: true, folder: folder)
        }
        return DramaInfo(name: info.name, updateStatus: info.updateStatus, episodes: (online + local).sorted { $0.sort < $1.sort })
    }

    /// 详情页默认选中集：优先第一个已下载（可直接播），否则第一集。刷新换集后若旧选中集
    /// 已不在列表里也重新落位。无「上次观看」数据源，不编造续播集号。
    private func ensureSelection(for info: DramaInfo) {
        if let sort = selectedSort, info.episodes.contains(where: { $0.sort == sort }) { return }
        selectedSort = info.episodes.first { downloadedSorts.contains($0.sort) }?.sort
            ?? info.episodes.first?.sort
    }

    /// 每次进剧集页的后台采集闸门（用户拍板 2026-11-13）：详情整包 15 天内抓过就不再
    /// 重抓（cover/intro/推荐/档案全在本地库，离线可用）——不再「每次进页都请求」；
    /// 过期或从未抓过才触发；↻ 刷新按钮 force 绕过闸门强制更新。
    /// 同一次访问内只抓一次（缓存分支与网络分支都会调到这里）。
    private func harvestIfNeeded(force: Bool = false, completion: (() -> Void)? = nil) {
        // force（↻ 刷新）先于访问去重判定：force 的语义是绕过全部闸门强制重抓，
        // 曾把 guard 放在 force 判断之前导致 ↻ 的强制采集被 alreadyThisVisit 吞掉（真机日志实证）
        guard !hasHarvestedThisVisit || force else {
            print("PLAYER_DBG [Entry] harvest SKIP reason=alreadyThisVisit")
            completion?()
            return
        }
        hasHarvestedThisVisit = true
        // 15 天新鲜度闸门（用户拍板 2026-11-13）+ 封面文件必须存在：详情再新，
        // 封面从未落盘（CDN 密文拉不到/收割 canvas 未导出）就不能跳过收割 ——
        // 否则缓存路径永远拿不到封面，用户看到的永远是远程密文兕底
        if !force, let fetchedAt = DramaCache.detailFetchedAt(site: target.site, dramaID: target.dramaID) {
            let age = Date().timeIntervalSince(fetchedAt)
            let days = Int(age / 86400)
            let coverOK = DramaCoverCache.validLocalURL(site: target.site, dramaID: target.dramaID) != nil
            if age < DramaCoverCache.maxAge && coverOK {
                print("PLAYER_DBG [Entry] harvest SKIP reason=fresh \(days)d<=15d cover=ok")
                completion?()
                return
            }
            print("PLAYER_DBG [Entry] harvest trigger reason=\(age < DramaCoverCache.maxAge ? "coverMissing" : "stale") \(days)d cover=\(coverOK ? "ok" : "missing")")
        } else {
            print("PLAYER_DBG [Entry] harvest trigger reason=noRecord cover=\(DramaCoverCache.validLocalURL(site: target.site, dramaID: target.dramaID) != nil ? "ok" : "missing")")
        }
        print("PLAYER_DBG [Entry] harvest trigger reason=\(force ? "forceRefresh" : "staleOrMissing") cover=\(coverURL != nil) intro=\(intro != nil) tags=\(tags != nil)")
        DramaMetaHarvester.harvest(target: target) { [weak self] in
            guard let self else { return }
            if let entry = DramaCache.load(site: self.target.site, dramaID: self.target.dramaID) {
                applyCover(entry.cover)
                if let introText = entry.intro, !introText.isEmpty { self.intro = introText }
                self.tags = entry.tags.flatMap { $0.isEmpty ? nil : $0 }
                self.tagsSource = entry.tagsSource
            }
            // 详情整包这时才落库，推荐剧 / 档案字段在此刷新为最新值
            self.refreshRecommendations()
            completion?()
        }
    }

    // MARK: - 首屏骨架屏等待

    /// 详情已回但头部还没齐（封面/简介缺失）：先别撤骨架屏，等采集回调或 5s 超时。
    /// 只对非静默加载生效；`info == nil` 时本来就在骨架屏，不需要处理。
    private func holdLoadingForFirstPaint() {
        guard info != nil else { return }
        loading = true
        firstPaintWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            print("PLAYER_DBG [Entry] firstPaint TIMEOUT cover=\(self.coverURL != nil) intro=\(self.intro != nil) reco=\(self.recommendations.count) → 显示半成品页")
            self.finishFirstPaint()
        }
        firstPaintWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
        print("PLAYER_DBG [Entry] firstPaint HOLD cover=\(coverURL != nil) intro=\(intro != nil) reco=\(recommendations.count)")
    }

    /// 采集回调 / 超时 / 早退分支都走这里：只撤骨架屏，幂等。
    private func finishFirstPaint() {
        firstPaintWork?.cancel()
        firstPaintWork = nil
        guard loading else { return }
        print("PLAYER_DBG [Entry] firstPaint DONE cover=\(coverURL != nil) intro=\(intro != nil) reco=\(recommendations.count)")
        loading = false
    }

    /// 已下载集：拉起沉浸式竖屏播放页。全剧集数同步与滑动调度交给 PlaybackQueueService。
    /// 简介取自本地 SQLite 缓存（离线可用），不额外发网络请求。
    private func makePlaybackRequest(for ep: ApiDramaEpisode) {
        guard let info else {
            print("PLAYER_DBG [Entry] playDownloaded ABORT reason=infoNil ep=\(ep.sort)")
            return
        }
        acknowledgeUpdate(seen: ep.sort)
        let intro = DramaCache.load(site: target.site, dramaID: target.dramaID)?.intro
        print("PLAYER_DBG [Entry] playDownloaded ep=\(ep.sort) series=\(info.name) knownSorts=\(info.episodes.count) site=\(target.site) dramaID=\(target.dramaID) intro=\(intro == nil ? "nil" : "yes")")
        playbackRequest = ImmersivePlaybackRequest(
            seriesName: storageName(info.name),
            intro: intro,
            tags: tags,
            startSort: ep.sort,
            knownSorts: info.episodes.map(\.sort),   // 剧集页已持有全剧集数，直接同步给调度 service
            target: target                            // 站点/剧 id 直达，行为数据不靠剧名猜
        )
    }
}
