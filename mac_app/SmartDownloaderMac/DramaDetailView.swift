import SwiftUI
import SwiftDownloadCore

/// C3 Mac 原生剧集详情页：海报、简介、标签、选集格与下载入口。
struct DramaDetailView: View {
    @StateObject private var viewModel: DramaDetailViewModel
    var onClose: () -> Void = {}

    init(target: SDDramaTarget, downloads: DownloadService, onClose: @escaping () -> Void = {}) {
        _viewModel = StateObject(wrappedValue: DramaDetailViewModel(target: target, downloads: downloads))
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)
            content
        }
        .background(PaperColor.paper)
        .onAppear { viewModel.load() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Text("剧集")
                .font(PaperFont.serif(17))
                .foregroundStyle(PaperColor.paperInk)
            if viewModel.isLoading {
                ProgressView()
                    .controlSize(.small)
            }
            Spacer()
            Button {
                onClose()
            } label: {
                PaperCloseShape()
                    .stroke(PaperColor.paperIcon, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                    .frame(width: 15, height: 15)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("关闭 (Esc)")
            Button {
                viewModel.load()
            } label: {
                PaperReloadShape()
                    .fill(PaperColor.paperIcon)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .help("刷新")
            Button {
                viewModel.downloadAll()
            } label: {
                if viewModel.isFetchingLinks {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 52, height: 24)
                } else {
                    Text("下载全部")
                        .font(PaperFont.cn(12))
                        .foregroundStyle(PaperColor.paper)
                        .frame(width: 62, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(PaperColor.paperCinnabar))
                }
            }
            .buttonStyle(.plain)
            .disabled(viewModel.drama == nil || viewModel.isFetchingLinks
                      || viewModel.allPlayableDownloaded)
            // 收藏按钮（2026-12-11：与 iOS 剧集页同一张 drama_favorites 表，
            // 收藏后「我的」页收藏分类可见）
            Button {
                viewModel.toggleFavorite()
            } label: {
                // 收藏态用实心朱砂心，未收藏是线稿（Shape 两种模式分别画）
                if viewModel.isFavorite {
                    PaperHeartShape(filled: true)
                        .fill(PaperColor.paperCinnabar)
                        .frame(width: 16, height: 16)
                } else {
                    PaperHeartShape(filled: false)
                        .stroke(PaperColor.paperCinnabar, style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
                        .frame(width: 16, height: 16)
                }
            }
            .buttonStyle(.plain)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
            .help(viewModel.isFavorite ? "取消收藏" : "收藏")
        }
        .padding(.horizontal, 22)
        .frame(height: 48)
    }

    private var content: some View {
        // 左右布局（2026-12-11 用户拍板 m00528）：左侧信息栏（海报/剧名/简介/标签），
        // 右侧选集区。窄窗时自动回落为上下（流式布局，不写死坐标）。
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 20) {
                infoColumn
                    .frame(width: 260)
                Rectangle().fill(PaperColor.paperHairline).frame(width: 0.5)
                episodeColumn
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 16) {
                infoColumn
                episodeColumn
            }
        }
        .padding(22)
    }

    /// 左侧信息栏（海报 + 剧名 + 状态 + 标签 + 简介）
    private var infoColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = viewModel.errorMessage {
                errorBlock(error)
            }
            if let drama = viewModel.drama {
                cover(drama.cover)
                Text(drama.name ?? "未命名剧集")
                    .font(PaperFont.serif(18))
                    .foregroundStyle(PaperColor.paperInk)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if let status = drama.updateStatus, !status.isEmpty {
                        Text(status)
                    }
                    if let count = drama.episodeCount {
                        Text("\(count) 集")
                    }
                }
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperInkSub)
                if let tags = drama.tags, !tags.isEmpty {
                    Text(tags)
                        .font(PaperFont.cn(11))
                        .foregroundStyle(PaperColor.paperGold)
                        .lineLimit(2)
                }
                if let intro = drama.intro, !intro.isEmpty {
                    Text(intro)
                        .font(PaperFont.cn(11))
                        .foregroundStyle(PaperColor.paperInkSub)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if !viewModel.isLoading {
                VStack(spacing: 8) {
                    Text("没有本地缓存")
                        .font(PaperFont.cn(13))
                        .foregroundStyle(PaperColor.paperFaint)
                    Text("请检查网址后点击右上角刷新")
                        .font(PaperFont.cn(11))
                        .foregroundStyle(PaperColor.paperFaint)
                }
                .padding(.top, 40)
            }
        }
    }

    /// 右侧选集区
    private var episodeColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let drama = viewModel.drama {
                episodeSection(drama)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func errorBlock(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("读取失败")
                .font(PaperFont.cn(12, .semibold))
                .foregroundStyle(PaperColor.paperCinnabar)
            Text(message)
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperInkSub)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(PaperColor.paperField.opacity(0.7)))
    }

    private func cover(_ raw: String?) -> some View {
        Group {
            if let raw, let url = URL(string: raw) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Rectangle().fill(PaperColor.paperChipIdle)
                }
            } else {
                Rectangle().fill(PaperColor.paperChipIdle)
            }
        }
        .frame(width: 128, height: 176)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func episodeSection(_ drama: SDCachedDrama) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("选集")
                    .font(PaperFont.cn(14, .semibold))
                    .foregroundStyle(PaperColor.paperInk)
                if drama.episodes.isEmpty {
                    Text("暂无可下载剧集")
                        .font(PaperFont.cn(12))
                        .foregroundStyle(PaperColor.paperFaint)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 8)], spacing: 8) {
                        ForEach(drama.episodes, id: \.id) { episode in
                            episodeCell(episode)
                        }
                    }
                    statusLine(drama)
                }
            }
            .padding(.bottom, 8)
        }
    }

    /// 选集区底部状态行（对齐 iOS：失败横幅优先，否则共N集/已下载/下载中/失败 提示）
    @ViewBuilder
    private func statusLine(_ drama: SDCachedDrama) -> some View {
        if let failureText = viewModel.failureLineText {
            HStack(spacing: 8) {
                Text(failureText)
                    .font(PaperFont.cn(11))
                    .foregroundStyle(PaperColor.paperCinnabar)
                    .lineLimit(2)
                if let action = viewModel.failureActionTitle {
                    Button {
                        viewModel.retryFailedEpisodes()
                    } label: {
                        Text(action)
                            .font(PaperFont.cn(11, .semibold))
                            .foregroundStyle(PaperColor.paper)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6).fill(PaperColor.paperCinnabar))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        } else {
            Text(viewModel.hintText)
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperFaint)
        }
    }

    /// 选集格：视觉与直点交互对齐 iOS PaperEpisodeCell + DramaDetailEpisodeGrid。
    /// 直点 = 已下载→Finder 打开；排队/下载中→不响应；失败→重试；可下→入队。
    private func episodeCell(_ episode: SDCachedEpisode) -> some View {
        let phase = viewModel.downloadPhase(episode)
        let tapLocked: Bool = {
            switch phase {
            case .queued, .active: return true
            case .idle: return !episode.playable
            default: return false
            }
        }()
        return Button {
            viewModel.tapEpisodeDirect(episode)
        } label: {
            PaperEpisodeCell(sort: episode.sort,
                             phase: phase,
                             playable: episode.playable,
                             selection: .none)
        }
        .buttonStyle(.plain)
        .disabled(tapLocked)
        .contextMenu {
            switch phase {
            case .queued, .active:
                Button("取消下载") { viewModel.requestCancel(episode) }
            case .failed:
                Button("重试") { viewModel.downloadEpisode(episode) }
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
    }

    private func cellHelp(_ episode: SDCachedEpisode, phase: EpisodeDownloadPhase) -> String {
        switch phase {
        case .done: return "已下载 · 点击打开文件夹"
        case .queued: return "排队中"
        case .active(let p): return "下载中 \(Int(p * 100))%"
        case .failed: return "下载失败 · 点击重试"
        case .idle: return episode.playable ? "下载第\(episode.sort)集" : "该集暂不可播放"
        }
    }
}
