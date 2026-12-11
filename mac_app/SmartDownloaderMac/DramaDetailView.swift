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
            .disabled(viewModel.drama == nil || viewModel.isFetchingLinks)
        }
        .padding(.horizontal, 22)
        .frame(height: 48)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let error = viewModel.errorMessage {
                    errorBlock(error)
                }
                if let drama = viewModel.drama {
                    infoSection(drama)
                    episodeSection(drama)
                } else if !viewModel.isLoading {
                    VStack(spacing: 8) {
                        Text("没有本地缓存")
                            .font(PaperFont.cn(13))
                            .foregroundStyle(PaperColor.paperFaint)
                        Text("请检查网址后点击右上角刷新")
                            .font(PaperFont.cn(11))
                            .foregroundStyle(PaperColor.paperFaint)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                }
            }
            .padding(22)
        }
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

    private func infoSection(_ drama: SDCachedDrama) -> some View {
        HStack(alignment: .top, spacing: 16) {
            cover(drama.cover)
            VStack(alignment: .leading, spacing: 8) {
                Text(drama.name ?? "未命名剧集")
                    .font(PaperFont.serif(20))
                    .foregroundStyle(PaperColor.paperInk)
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
                        .font(PaperFont.cn(12))
                        .foregroundStyle(PaperColor.paperInkSub)
                        .lineSpacing(5)
                        .lineLimit(6)
                }
                Spacer(minLength: 0)
            }
        }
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
        VStack(alignment: .leading, spacing: 10) {
            Text("选集")
                .font(PaperFont.cn(14, .semibold))
                .foregroundStyle(PaperColor.paperInk)
            if drama.episodes.isEmpty {
                Text("暂无可下载剧集")
                    .font(PaperFont.cn(12))
                    .foregroundStyle(PaperColor.paperFaint)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], spacing: 8) {
                    ForEach(drama.episodes, id: \.id) { episode in
                        episodeCell(episode)
                    }
                }
            }
        }
    }

    private func episodeCell(_ episode: SDCachedEpisode) -> some View {
        let state = viewModel.episodeStates[episode.sort]
        let error = viewModel.episodeErrors[episode.sort]
        return Button {
            viewModel.downloadEpisode(episode)
        } label: {
            VStack(spacing: 4) {
                Text("第\(episode.sort)集")
                    .font(PaperFont.cn(12))
                    .lineLimit(1)
                Text(cellCaption(episode, state: state))
                    .font(PaperFont.cn(10))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 6).fill(cellBackground(episode, state: state)))
        }
        .buttonStyle(.plain)
        .disabled(!episode.playable || isLocked(state))
        .help(error ?? (episode.playable ? "下载第\(episode.sort)集" : "该集暂不可播放"))
    }

    private func cellCaption(_ episode: SDCachedEpisode, state: SDTaskSnapshot.State?) -> String {
        if episode.downloaded { return "已下载" }
        switch state {
        case .waiting: return "排队"
        case .parsing: return "解析"
        case .downloading: return "下载中"
        case .saving: return "保存"
        case .done: return "已下载"
        case .failed: return "失败重试"
        case nil: return episode.playable ? "下载" : "不可播"
        }
    }

    private func cellBackground(_ episode: SDCachedEpisode, state: SDTaskSnapshot.State?) -> Color {
        if episode.downloaded || state?.isFinished == true { return PaperColor.paperChipSel }
        if case .done = state { return PaperColor.paperChipSel }
        if case .downloading = state { return PaperColor.paperChipSel }
        if case .failed = state { return PaperColor.paperField }
        return episode.playable ? PaperColor.paperChipIdle : PaperColor.paperCanvas
    }

    private func isRetryable(_ state: SDTaskSnapshot.State) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private func isLocked(_ state: SDTaskSnapshot.State?) -> Bool {
        guard let state else { return false }
        return !isRetryable(state)
    }
}
