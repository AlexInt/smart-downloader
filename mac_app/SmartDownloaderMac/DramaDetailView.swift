import SwiftUI
import SwiftDownloadCore
import AppKit

// MARK: - Mac 剧集详情页（2026-12-11 按站点网页版重做：深色底 + 品红 CTA）
//
// 用户要求（2026-12-11）：「按这张图来做，注意 coverimage 不仅是剧集封面，还是整个剧集页的背景+模糊」。
// 于是本页不再走纸本浅色，改用网页版那套视觉：
//   整页 = 封面放大模糊铺满（深色蒙层压暗）→ 左侧海报 + 右侧剧名/标签胶囊/按钮行
//        → 基本信息（已更新至 N 集）→ 简介（可展开）→ 剧集选择（选集格）
//
// 封面为什么不是普通图片 URL：站点图床下发的封面是密文，只有 WebView 里站点 JS 解密后的
// 那张 `<img>` 才是真图——所以封面一律走 `MacCoverHarvester` 收割成本地文件（见 MacDramaCover.swift），
// 本页只认本地文件 URL。没有封面时退回纯深色渐变底，不露出破图。
//
// 数据与动作全在 `DramaDetailViewModel`；本页只负责渲染与转发意图。

/// 剧集页深色配色（局部 token，不进纸本 token 表：本页是「网页版观感」，不跟随外观切换）
private enum DramaDark {
    /// 站点主色（品红）
    static let accent = Color(red: 1.0, green: 0.16, blue: 0.42)
    static let ink = Color.white
    static let inkSub = Color.white.opacity(0.66)
    static let inkFaint = Color.white.opacity(0.4)
    static let card = Color.white.opacity(0.06)
    static let cardStrong = Color.white.opacity(0.12)
    static let border = Color.white.opacity(0.13)
    static let danger = Color(red: 1.0, green: 0.36, blue: 0.34)
    /// 站点主底色 #111111（main 上的 bg-[#111111]，蒙层也用这个色而不是纯黑）
    static let base = Color(red: 17.0 / 255, green: 17.0 / 255, blue: 17.0 / 255)
    static let pageTop = base
    static let pageBottom = base
}

struct DramaDetailView: View {
    @StateObject private var viewModel: DramaDetailViewModel
    var onClose: () -> Void = {}
    /// 「猜你喜欢」点卡：同站点切到另一部剧（由 App 层换目标，本页不自己导航）
    var onOpenDrama: (SDDramaTarget) -> Void = { _ in }

    init(target: SDDramaTarget,
         downloads: DownloadService,
         onClose: @escaping () -> Void = {},
         onOpenDrama: @escaping (SDDramaTarget) -> Void = { _ in }) {
        _viewModel = StateObject(wrappedValue: DramaDetailViewModel(target: target, downloads: downloads))
        self.onClose = onClose
        self.onOpenDrama = onOpenDrama
    }

    var body: some View {
        // 页面骨架 = 「ScrollView + safeAreaInset(顶栏) + GeometryReader 钉尺寸」。
        // 踩过的坑（2026-12-11）：把顶栏放进 ScrollView 外面的 VStack 里，页内容会被排到视口
        // 上方 250pt（实测 content global y=-224，界面只剩简介和选集）；而 ScrollView 的 ideal
        // 高度 = 内容高度，不钉死尺寸还会把窗口撑到 1349（屏幕才 949），顶部整块顶出可视区。
        GeometryReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    heroBlock
                    if let drama = viewModel.drama {
                        basicInfo(drama)
                        introBlock(drama)
                        episodeSection(drama)
                        relatedSection
                    } else if viewModel.isLoading {
                        placeholderSkeleton
                    } else {
                        emptyState
                    }
                }
                .padding(.horizontal, 34)
                .padding(.top, 10)
                .padding(.bottom, 34)
            }
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .frame(width: page.size.width, height: page.size.height)
            .background(backdrop)
            .clipped()
            .overlay(alignment: .bottom) { toast }
            // 删除确认：挂在页面根部（不是每个格子各挂一个），确认后才真删本地文件
            .alert("删除第 \(viewModel.pendingDeletion?.sort ?? 0) 集？",
                   isPresented: Binding(
                       get: { viewModel.pendingDeletion != nil },
                       set: { if !$0 { viewModel.cancelDelete() } }
                   ),
                   presenting: viewModel.pendingDeletion) { _ in
                Button("删除", role: .destructive) { viewModel.confirmDelete() }
                Button("取消", role: .cancel) { viewModel.cancelDelete() }
            } message: { episode in
                Text("会同时删除本集已下载到本地的文件，删除后需要重新下载。")
            }
            .onReceive(NotificationCenter.default.publisher(for: SDDramaUpdateChecker.didChange)) { _ in
                viewModel.refreshUpdateState()
            }
            .onReceive(NotificationCenter.default.publisher(for: SDDramaFavorites.didApplySync)) { _ in
                viewModel.reloadSyncedFavorite()
            }
            .onAppear {
                viewModel.load()
                #if DEBUG
                // 调试：验证「猜你喜欢」点卡的完整链路（模拟器/无人值守时点不了 UI）。
                // 等收割完成 → 取第一张卡 → 走与卡片按钮完全相同的代码路径。
                let args = ProcessInfo.processInfo.arguments
                if args.contains("-relatedTapFirst") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak viewModel] in
                        guard let viewModel, let first = viewModel.related.first,
                              let target = viewModel.relatedTarget(for: first) else {
                            print("MAC_DBG [Related] -relatedTapFirst 无推荐可点")
                            return
                        }
                        print("MAC_DBG [Related] -relatedTapFirst 卡面 id=\(first.videoID ?? -1) title=\(first.title ?? "nil") → target id=\(target.dramaID)")
                        onOpenDrama(target)
                    }
                }
                #endif
            }
        }
    }

    // MARK: - 背景（封面模糊铺满整页）

    /// 封面模糊铺满整页 —— 参数直接照抄站点 CSS（2026-12-11 从页面 computed style 读出来的）：
    ///   底图 `<img class="h-full w-full scale-110 object-cover blur-[8px]">`
    ///   覆盖层① `bg-gradient-to-r from-[#111111] via-[#111111cc] to-[#11111199]`（左→右：不透明 → 80% → 60%）
    ///   覆盖层② `absolute inset-x-0 bottom-0 h-[20rem] bg-gradient-to-t from-[#111111] to-transparent`
    /// 之前自己拍脑袋用 46/24/34pt 模糊 + 竖向压暗，所以怎么调都跟网页版不像。
    private var backdrop: some View {
        ZStack {
            if let cover = viewModel.coverURL, let image = NSImage(contentsOf: cover) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(1.10)                     // CSS scale-110
                    .blur(radius: 10, opaque: true)        // CSS blur-[8px]
            } else {
                DramaDark.base
            }

            // 覆盖层①：左→右，文字区直接压成底色，右侧留 40% 封面
            LinearGradient(stops: [
                .init(color: DramaDark.base, location: 0.0),                  // #111111
                .init(color: DramaDark.base.opacity(0.80), location: 0.55),    // #111111cc
                .init(color: DramaDark.base.opacity(0.60), location: 1.0)     // #11111199
            ], startPoint: .leading, endPoint: .trailing)

            // 覆盖层②：底部 200pt 渐回底色（CSS h-[20rem]）
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                LinearGradient(colors: [DramaDark.base.opacity(0), DramaDark.base],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 200)
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }

    // MARK: - 顶栏（导航返回 + 刷新 / 收藏 / 下载）

    /// 剧集页是导航页（不是浮窗）：左边返回，右边保留原有的刷新 / 收藏 / 下载全部三个动作图标
    private var header: some View {
        HStack(spacing: 10) {
            Button { onClose() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                    Text("返回")
                        .font(.system(size: 13))
                }
                .foregroundStyle(DramaDark.inkSub)
                .padding(.horizontal, 13)
                .frame(height: 36)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("返回上一页 (Esc)")

            if viewModel.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(DramaDark.inkSub)
            }

            Spacer()

            // 刷新（2026-12-12 用户要求放大：图标 13→16，圆片 30→38）
            Button { viewModel.load() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(DramaDark.inkSub)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.white.opacity(0.09)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("刷新")

            // 收藏（与下面按钮行的收藏同一状态）
            Button { viewModel.toggleFavorite() } label: {
                Image(systemName: viewModel.isFavorite ? "star.fill" : "star")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(viewModel.isFavorite ? DramaDark.accent : DramaDark.inkSub)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.white.opacity(0.09)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(viewModel.isFavorite ? "取消收藏" : "收藏")

        }
        .padding(.horizontal, 22)
        .frame(height: 58)
        .background(
            LinearGradient(colors: [Color.black.opacity(0.72), Color.black.opacity(0.0)],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    // MARK: - 头部：海报 + 剧名/标签/按钮

    private var heroBlock: some View {
        HStack(alignment: .top, spacing: 24) {
            poster
            // 剧名 / 标签 / 主按钮三段之间留足呼吸（2026-12-12 用户要求加大间距）：
            // 原来统一 spacing 14 挤在一起，28pt 剧名下面紧贴标签胶囊，标签下面又紧贴实心按钮。
            VStack(alignment: .leading, spacing: 0) {
                Text(viewModel.drama?.name ?? "剧集")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(DramaDark.ink)
                    .fixedSize(horizontal: false, vertical: true)

                tagsRow
                    .padding(.top, 20)

                actionRow
                    .padding(.top, 26)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
    }

    /// 左侧海报（封面同一张图；这一块不模糊）
    private var poster: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if let cover = viewModel.coverURL, let image = NSImage(contentsOf: cover) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        DramaDark.cardStrong
                        Image(systemName: "photo")
                            .font(.system(size: 22))
                            .foregroundStyle(DramaDark.inkFaint)
                    }
                }
            }
            .frame(width: 152, height: 208)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.10), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.5), radius: 14, y: 6)

            if let badge = viewModel.badgeText {
                Text(badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(DramaDark.accent))
                    .padding(7)
            }
        }
    }

    /// 标签胶囊（接口 tags 是数组，Mac 侧落库时已拼成空格分隔字符串）
    private var tagsRow: some View {
        let tags = (viewModel.drama?.tags ?? "")
            .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "，" })
            .map(String.init)
            .filter { !$0.isEmpty }
        return HStack(spacing: 8) {
            ForEach(tags, id: \.self) { tag in
                Text(tag)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DramaDark.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(DramaDark.accent.opacity(0.18)))
                    .overlay(Capsule().stroke(DramaDark.accent.opacity(0.35), lineWidth: 0.5))
            }
        }
    }

    /// 按钮行：只留唯一的主动作「下载全剧」（收藏在顶栏，不在这里重复）。
    /// 2026-12-12 用户要求删掉没用的按钮：顶栏「下载全部」与此处主按钮重复、
    /// 「播放」在 Mac 上只是绕回浏览页、「分享」实际只复制链接。
    private var actionRow: some View {
        HStack(spacing: 12) {
            Button { viewModel.downloadAll() } label: {
                HStack(spacing: 7) {
                    if viewModel.isFetchingLinks {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        // 下载语义的图标（原来是个「+」，看着像"添加"而不是"下载全部"）
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 12, weight: .bold))
                    }
                    Text(downloadAllTitle)
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 9).fill(DramaDark.accent))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.drama == nil || viewModel.isFetchingLinks || viewModel.allPlayableDownloaded)
            .opacity(viewModel.drama == nil || viewModel.allPlayableDownloaded ? 0.45 : 1)
            .help("把还没下载的可播集全部入队")

            Spacer(minLength: 0)
        }
    }

    /// 主按钮文案：站点的同类 CTA 是「一键追剧」，但这里真实的动作是把整剧下载到本地，
    /// 所以写「下载全剧」（原「一键下载」与图标语义重复，且"一键"是站点用语）。
    private var downloadAllTitle: String {
        if viewModel.drama == nil { return "下载全剧" }
        return viewModel.allPlayableDownloaded ? "已全部下载" : "下载全剧"
    }

    // MARK: - 基本信息

    private func basicInfo(_ drama: SDCachedDrama) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("基本信息")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DramaDark.ink)
                if let status = drama.updateStatus, !status.isEmpty {
                    Text(status)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DramaDark.accent)
                } else if let count = drama.episodeCount {
                    Text("共 \(count) 集")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DramaDark.accent)
                }
                if let count = drama.episodeCount, drama.updateStatus != nil {
                    Text("· 共 \(count) 集")
                        .font(.system(size: 12))
                        .foregroundStyle(DramaDark.inkFaint)
                }
                Spacer(minLength: 0)
            }
            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.5)
        }
    }

    // MARK: - 简介（可展开）

    private func introBlock(_ drama: SDCachedDrama) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let intro = drama.intro, !intro.isEmpty {
                Text(intro)
                    .font(.system(size: 12))
                    .foregroundStyle(DramaDark.inkSub)
                    .lineSpacing(5)
                    .lineLimit(isIntroExpanded ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { isIntroExpanded.toggle() }
                } label: {
                    Text(isIntroExpanded ? "收起" : "展开")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DramaDark.accent)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if let error = viewModel.errorMessage {
                errorBlock(error)
            }
        }
    }

    @State private var isIntroExpanded = false

    private func errorBlock(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("读取失败")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DramaDark.danger)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(DramaDark.inkSub)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
    }

    // MARK: - 剧集选择

    private func episodeSection(_ drama: SDCachedDrama) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("剧集选择")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DramaDark.ink)

            if drama.episodes.isEmpty {
                Text("暂无可下载剧集")
                    .font(.system(size: 12))
                    .foregroundStyle(DramaDark.inkFaint)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 10)], spacing: 10) {
                    ForEach(drama.episodes, id: \.id) { episode in
                        episodeCell(episode)
                    }
                }
                statusLine(drama)
            }
        }
    }

    // MARK: - 猜你喜欢（站点网页版选集下方那一栏）

    /// 数据链路：隐藏 WKWebView 收割网页版「猜你喜欢」→ `drama_related` 表 → ViewModel.related
    /// （见 MacDramaRelated.swift）。空数据时整块不占位，不显示空标题。
    private var relatedSection: some View {
        Group {
            if !viewModel.related.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("猜你喜欢")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DramaDark.ink)
                        Text("\(viewModel.related.count) 部")
                            .font(.system(size: 11))
                            .foregroundStyle(DramaDark.inkFaint)
                        Spacer(minLength: 0)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(viewModel.related, id: \.videoID) { item in
                                relatedCard(item)
                            }
                        }
                        .padding(5) // 给悬停放大和阴影留空间，不裁切边缘
                    }
                }
                .padding(.top, 32)
            }
        }
    }

    /// 一张推荐卡：海报 3:4 + 剧名 + 播放量/连载状态。点进去换到那部剧的原生剧集页。
    private func relatedCard(_ item: SDRecommendation) -> some View {
        Button {
            if let target = viewModel.relatedTarget(for: item) {
                print("MAC_DBG [Related] tap id=\(item.videoID ?? -1) title=\(item.title ?? "nil")")
                onOpenDrama(target)
            }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                relatedPoster(item)
                Text(item.title?.isEmpty == false ? item.title! : "剧集 \(item.videoID ?? 0)")
                    .font(.system(size: 12))
                    .foregroundStyle(DramaDark.ink)
                    .lineLimit(1)
                let card = SDDramaCardMetadata(playCount: item.playCount, playCountText: item.playCountText, tags: item.tags)
                Text(card.tags ?? "—").font(.system(size: 10)).foregroundStyle(DramaDark.inkFaint).lineLimit(1)
                HStack(spacing: 5) {
                    if card.playCount != nil {
                        let play = card.displayPlayCount
                        Image(systemName: "play.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(DramaDark.inkFaint)
                        Text(play)
                            .font(.system(size: 10))
                            .foregroundStyle(DramaDark.inkFaint)
                    }
                    if let badge = item.serializeStatusText, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 9))
                            .foregroundStyle(DramaDark.inkSub)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.white.opacity(0.10)))
                    }
                }
                .frame(height: 13)
            }
            .frame(width: 116, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PosterHoverButtonStyle())
        .help(item.title ?? "")
    }

    /// 推荐卡海报：库里的本地文件路径（收割时按 site#dramaID 哈希存的 JPEG）。
    /// 文件过期被清掉时退回占位块，不露破图。
    private func relatedPoster(_ item: SDRecommendation) -> some View {
        Group {
            if let path = item.cover, let image = NSImage(contentsOfFile: path) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)],
                                   startPoint: .top, endPoint: .bottom)
                    Image(systemName: "film")
                        .font(.system(size: 17))
                        .foregroundStyle(DramaDark.inkFaint)
                }
            }
        }
        .frame(width: 116, height: 155)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(DramaDark.border, lineWidth: 0.8)
        )
    }

    /// 选集格（深色版）：已下载 = 品红描边 + 勾；下载中 = 品红进度环；失败 = 红描边
    /// 选集格（深色版，状态语汇对齐 iOS `PaperEpisodeCell`）：
    ///   已下载 = 品红底 + 品红描边 + 品红数字 + 右下角「文件夹」角标（Mac 没有播放，点它去 Finder）
    ///   待下载 = 深灰底 + 灰白数字 + 右下角下载箭头角标
    ///   下载中 = 品红底 + 边缘进度环 + 「42/100」进度字
    ///   失败   = 红色底 + 红叹号角标
    /// 2026-12-11 用户反馈「未下载/已下载对比不明显」，所以背景/描边/数字三档全拉开，
    /// 并补上 iOS 那套角落角标（此前只有一行「已存」小字，远看分不出）。
    /// 点按语义同 iOS：已下载→本机打开（Mac = Finder 定位）、排队/下载中→不响应、
    /// 失败→重试、可下→入队；右键菜单同 iOS。
    private func episodeCell(_ episode: SDCachedEpisode) -> some View {
        let phase = viewModel.downloadPhase(episode)
        // 与 iOS 一致：排队中 / 未开放下载也允许点，点了给提示（不是点不动）
        let tapLocked = false
        return Button {
            viewModel.tapEpisodeDirect(episode)
        } label: {
            ZStack(alignment: .topTrailing) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(cellFill(phase, playable: episode.playable))
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(cellBorder(phase, playable: episode.playable),
                                lineWidth: cellBorderWidth(phase))

                    VStack(spacing: 1) {
                        Text("\(episode.sort)")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(textColor(phase, playable: episode.playable))
                        if case .active(let progress) = phase {
                            Text("\(Int(progress * 100))/100")
                                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.92))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    progressRing(phase)

                    // 右下角状态角标（iOS statusBadge 同语义；Mac 的「已下载」落点 = Finder）
                    statusBadge(phase, playable: episode.playable)
                        .padding(.trailing, 7)
                        .padding(.bottom, 5)
                }
                .frame(height: 62)

                // 接口标记的新集角标（左上角，iOS 是金底圆点「新」）
                if viewModel.hasEpisodeUpdate(episode.sort) || (!viewModel.isFavorite && episode.isNew) {
                    Text("新")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3).fill(PaperColor.paperGold))
                        .padding(.leading, 5)
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(tapLocked)
        // 已下载的集在右上角给一个直接删除的图标按钮（2026-12-12 用户要求）。
        // 挂在 Button 外层 overlay 上而不是塞进 label 里：按钮套按钮时内层收不到点击。
        .overlay(alignment: .topTrailing) {
            if case .done = phase {
                Button { viewModel.requestDelete(episode) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(DramaDark.danger))
                        .overlay(Circle().stroke(Color.white.opacity(0.40), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.50), radius: 2.5, y: 1)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                // 圆片中心压在格子的右上角上（20pt 圆片 → 右移/上移各半边长 10）。
                // 浮在角上比缩在格子里更像「关闭/删除」角标，也把可点面积加到 20pt。
                .offset(x: 10, y: -10)
                .help("删除本集（连同本地文件）")
            }
        }
        .contextMenu {
            switch phase {
            case .queued, .active:
                Button("取消下载") { viewModel.requestCancel(episode) }
            case .failed:
                Button("重试") { viewModel.downloadEpisode(episode) }
            case .unavailable:
                Button("文件在没接上的位置（接回磁盘后可打开）") {}
                    .disabled(true)
            case .done:
                Button("在 Finder 中显示") { viewModel.revealEpisode(episode) }
                Button("删除本集") { viewModel.requestDelete(episode) }
            case .idle:
                if episode.playable {
                    Button("下载") { viewModel.downloadEpisode(episode) }
                }
            }
        }
        .help(cellHelp(episode, phase: phase))
        .accessibilityLabel(cellHelp(episode, phase: phase))
    }

    /// 边缘进度环：**沿格子的圆角矩形走**（iOS `PaperEpisodeCell.progressRing` 就是
    /// `RoundedRectangle(cornerRadius:10).trim` + padding 1），不是内切一个圆——内切圆和格子
    /// 的圆角两条弧线各走各的，看起来就没贴着边缘。
    /// 颜色用纸白：格子底色本来就是品红调，再用品红画弧等于没有对比（用户 2026-12-11 实报）。
    @ViewBuilder
    private func progressRing(_ phase: EpisodeDownloadPhase) -> some View {
        switch phase {
        case .idle, .failed, .unavailable:
            EmptyView()
        case .queued:
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.28), lineWidth: 2)
                .padding(1)
        case .active(let progress):
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.white.opacity(0.16), lineWidth: 2)
                RoundedRectangle(cornerRadius: 10)
                    .trim(from: 0, to: max(0.02, progress))
                    .stroke(Color.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            .padding(1)
        case .done:
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.30), lineWidth: 1.2)
                .padding(1)
        }
    }

    /// 角落状态角标。统一做成**带底的圆片**：之前只是一枚 8pt 白色 40% 的箭头直接画在
    /// 近黑格子上，远看等于没有（用户 2026-12-11 实报「下载箭头不明显」）。
    /// 圆片底 + 高亮图标三个状态共用一套语汇，角落一眼能扫出来：
    ///   待下载 = 白底圆片 + 亮白下箭头（＝点我就下）
    ///   已下载 = 白底圆片 + 白文件夹（Mac 没有播放，落点是 Finder）
    ///   失败   = 红底圆片 + 白叹号
    @ViewBuilder
    private func statusBadge(_ phase: EpisodeDownloadPhase, playable: Bool) -> some View {
        switch phase {
        case .done:
            badgeChip(tint: Color.white.opacity(0.92),
                      background: Color.white.opacity(0.16)) {
                Image(systemName: "folder.fill").font(.system(size: 11, weight: .semibold))
            }
        case .failed:
            badgeChip(tint: .white,
                      background: DramaDark.danger) {
                Image(systemName: "exclamationmark").font(.system(size: 9, weight: .bold))
            }
        case .unavailable:
            // 外接盘没接上：虚线感的淡白圆片 + 断连硬盘图标（不抢品红，也不冒充已下载）
            badgeChip(tint: Color.white.opacity(0.75),
                      background: Color.white.opacity(0.10)) {
                Image(systemName: "externaldrive.badge.xmark")
                    .font(.system(size: 8.5, weight: .semibold))
            }
        case .idle:
            if playable {
                badgeChip(tint: .white,
                          background: Color.white.opacity(0.20)) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 10.5, weight: .semibold))
                }
            }
        case .queued, .active:
            EmptyView()   // 边缘进度环已经表达了
        }
    }

    private func badgeChip<Icon: View>(tint: Color, background: Color,
                                       @ViewBuilder icon: () -> Icon) -> some View {
        icon()
            .foregroundStyle(tint)
            .frame(width: 18, height: 18)
            .background(Circle().fill(background))
    }

    private func cellBorderWidth(_ phase: EpisodeDownloadPhase) -> CGFloat {
        if case .done = phase { return 1.4 }
        return 0.9
    }

    private func cellFill(_ phase: EpisodeDownloadPhase, playable: Bool) -> Color {
        switch phase {
        case .done: return Color.white.opacity(0.17)      // 已下载 = 浅纸白实底（不再用品红，2026-12-11 用户要求）
        case .queued, .active: return DramaDark.accent.opacity(0.14)
        case .failed: return DramaDark.danger
        case .unavailable: return DramaDark.inkFaint.opacity(0.18)
        case .unavailable: return Color.white.opacity(0.03)
        case .idle: return playable ? Color.white.opacity(0.045) : Color.white.opacity(0.02)
        }
    }

    private func cellBorder(_ phase: EpisodeDownloadPhase, playable: Bool) -> Color {
        switch phase {
        case .done: return Color.white.opacity(0.30)
        case .queued, .active: return DramaDark.accent.opacity(0.55)
        case .failed: return DramaDark.danger
        case .unavailable: return DramaDark.inkFaint.opacity(0.85)
        case .unavailable: return Color.white.opacity(0.14)
        case .idle: return playable ? Color.white.opacity(0.10) : Color.white.opacity(0.05)
        }
    }

    private func textColor(_ phase: EpisodeDownloadPhase, playable: Bool) -> Color {
        switch phase {
        case .done: return DramaDark.ink                   // 已下载数字 = 纸白
        case .queued, .active: return DramaDark.ink
        case .failed: return DramaDark.danger
        case .unavailable: return DramaDark.inkFaint
        case .idle: return playable ? DramaDark.ink.opacity(0.88) : DramaDark.inkFaint
        }
    }

    private func statusLine(_ drama: SDCachedDrama) -> some View {
        Group {
            if let failureText = viewModel.failureLineText {
                HStack(spacing: 10) {
                    Text(failureText)
                        .font(.system(size: 11))
                        .foregroundStyle(DramaDark.danger)
                        .lineLimit(2)
                    if let action = viewModel.failureActionTitle {
                        Button { viewModel.retryFailedEpisodes() } label: {
                            Text(action)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 6).fill(DramaDark.accent))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                Text(viewModel.hintText)
                    .font(.system(size: 11))
                    .foregroundStyle(DramaDark.inkFaint)
            }
        }
    }

    // MARK: - 空态 / 骨架 / 轻提示

    private var placeholderSkeleton: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)).frame(height: 14).frame(maxWidth: 420)
            RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.05)).frame(height: 14).frame(maxWidth: 320)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 10)], spacing: 10) {
                ForEach(0..<12, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 9)
                        .fill(Color.white.opacity(0.05))
                        .frame(height: 60)
                }
            }
            .padding(.top, 6)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("没有本地缓存")
                .font(.system(size: 13))
                .foregroundStyle(DramaDark.inkSub)
            Text("请检查网址后点右上角刷新")
                .font(.system(size: 11))
                .foregroundStyle(DramaDark.inkFaint)
        }
        .padding(.top, 12)
    }

    @ViewBuilder
    private var toast: some View {
        if let text = viewModel.toastText {
            VStack {
                Spacer()
                Text(text)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.72)))
                    .padding(.bottom, 22)
            }
            .transition(.opacity)
            .allowsHitTesting(false)
        }
    }

    private func cellHelp(_ episode: SDCachedEpisode, phase: EpisodeDownloadPhase) -> String {
        switch phase {
        case .done: return "已下载 · 点击在 Finder 中显示"
        case .queued: return "排队中"
        case .active(let p): return "下载中 \(Int(p * 100))%"
        case .failed: return "下载失败 · 点击重试"
        case .unavailable(let reason): return "文件在没接上的位置（\(reason)）· 接回磁盘后可打开"
        case .idle: return episode.playable ? "下载第\(episode.sort)集" : "该集暂不可播放"
        }
    }
}
