import SwiftUI
import SwiftDownloadCore

// MARK: - Mac「下载」页（2026-12-11 用户拍板「增加如 iOS 一样的下载 tab」）
//
// iOS DownloadsView 的 Mac 版：顶部自绘分段（下载中 / 已下载），
// 「下载中」= 队列在飞任务 + 进度；「已下载」= 磁盘索引（剧 → 季 → 集）。
// 数据口径全部走 SwiftDownloadCore，不另起一份账本。

struct MacDownloadsView: View {
    enum Page: String, CaseIterable {
        case active = "下载中"
        case completed = "已下载"
    }

    @ObservedObject var service: DownloadService
    @State private var page: Page = .active
    @State private var items: [SDLibraryItem] = []
    @State private var expandedSeries: Set<String> = []
    @State private var pendingDelete: SDLibraryItem?
    @State private var activeTasks: [DownloadService.ActiveTask] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)
            content
        }
        .background(PaperColor.paper)
        .onAppear {
            refresh()
            refreshTasks()
        }
        .onReceive(Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()) { _ in
            refreshTasks()
        }
        .confirmationDialog("删除「\(pendingDelete?.title ?? "")」？",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let item = pendingDelete { SDLibrary.delete(item: item) }
                pendingDelete = nil
                refresh()
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
    }

    // MARK: - 头部

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("下载")
                    .font(PaperFont.serif(17))
                    .foregroundStyle(PaperColor.paperInk)
                Spacer()
            }
            HStack(spacing: 8) {
                segment(page == .active ? "下载中 \(activeTasks.count)" : "下载中",
                        selected: page == .active) { page = .active }
                segment(page == .completed ? "已下载 \(items.count)" : "已下载",
                        selected: page == .completed) { page = .completed; refresh() }
                Spacer()
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(PaperFont.cn(12, selected ? .semibold : .regular))
                .foregroundStyle(selected ? PaperColor.paperInk : PaperColor.paperInkSub)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 13)
                        .fill(selected ? PaperColor.paperChipSel : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13)
                        .stroke(selected ? Color.clear : PaperColor.paperFieldLine.opacity(0.8), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        switch page {
        case .active: activeList
        case .completed: completedList
        }
    }

    private var activeList: some View {
        Group {
            if activeTasks.isEmpty {
                emptyState("当前没有下载中的任务", "在浏览页嗅探到视频后点「下载视频」，任务会出现在这里")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(activeTasks) { task in
                            activeRow(task)
                        }
                    }
                }
            }
        }
    }

    private func activeRow(_ task: DownloadService.ActiveTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(task.title)
                    .font(PaperFont.cn(12))
                    .foregroundStyle(PaperColor.paperInk)
                    .lineLimit(1)
                Spacer()
                Text(task.isFailed ? "失败" : stateLabel(task))
                    .font(PaperFont.cn(10))
                    .foregroundStyle(task.isFailed ? PaperColor.paperCinnabar : PaperColor.paperFaint)
            }
            if task.isFailed {
                Text(task.errorMessage)
                    .font(PaperFont.cn(10))
                    .foregroundStyle(PaperColor.paperCinnabar)
                    .lineLimit(2)
            } else {
                // 进度条：纸底轨道 + 墨色填充
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(PaperColor.paperTrack)
                        Capsule().fill(PaperColor.paperTrackFill)
                            .frame(width: max(2, geo.size.width * task.progress))
                    }
                }
                .frame(height: 3)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
    }

    private func stateLabel(_ task: DownloadService.ActiveTask) -> String {
        switch task.state {
        case .waiting: return "排队中"
        case .parsing: return "解析中"
        case .downloading: return "下载中 \(task.current)/\(task.total)"
        case .saving: return "保存中"
        case .done: return "完成"
        case .failed: return "失败"
        }
    }

    private var completedList: some View {
        Group {
            if items.isEmpty {
                emptyState("还没有已下载的视频", "下载完成的视频会列在这里")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(seriesNames, id: \.self) { series in
                            let seasons = seasonNumbers(of: series)
                            seriesHeader(series)
                            if expandedSeries.contains(series) {
                                if seasons.isEmpty {
                                    ForEach(items.filter { $0.seriesName == series }) { item in
                                        row(item, indent: true)
                                    }
                                } else {
                                    ForEach(seasons, id: \.self) { season in
                                        seasonHeader(series, season: season)
                                        ForEach(items.filter { $0.seriesName == series && $0.seasonNumber == season }) { item in
                                            row(item, indent: true)
                                        }
                                    }
                                }
                            }
                        }
                        ForEach(standalone) { item in
                            row(item, indent: false)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private var seriesNames: [String] {
        Set(items.compactMap(\.seriesName)).sorted()
    }

    private func seasonNumbers(of series: String) -> [Int] {
        Set(items.filter { $0.seriesName == series }.compactMap(\.seasonNumber)).sorted()
    }

    private var standalone: [SDLibraryItem] {
        items.filter { $0.seriesName == nil }
    }

    private func seriesHeader(_ series: String) -> some View {
        let eps = items.filter { $0.seriesName == series }
        let expanded = expandedSeries.contains(series)
        return HStack(spacing: 6) {
            PaperChevronShape(pointsLeft: !expanded)
                .stroke(PaperColor.paperIcon, lineWidth: 1.2)
                .frame(width: 6.5, height: 13)
            Text(series)
                .font(PaperFont.cn(13))
                .foregroundStyle(PaperColor.paperInk)
            Text("\(eps.count) 集")
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperFaint)
            Spacer()
        }
        .padding(.horizontal, 22)
        .frame(height: 34)
        .contentShape(Rectangle())
        .onTapGesture {
            if expanded { expandedSeries.remove(series) } else { expandedSeries.insert(series) }
        }
    }

    private func seasonHeader(_ series: String, season: Int) -> some View {
        let eps = items.filter { $0.seriesName == series && $0.seasonNumber == season }
        return HStack(spacing: 6) {
            Text(String(format: "S%02d", season))
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperFaint)
            Text("\(eps.count) 集")
                .font(PaperFont.cn(10))
                .foregroundStyle(PaperColor.paperFaint)
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.leading, 14)
        .frame(height: 26)
    }

    private func row(_ item: SDLibraryItem, indent: Bool) -> some View {
        HStack(spacing: 8) {
            Text(item.title)
                .font(PaperFont.cn(12))
                .foregroundStyle(PaperColor.paperInk)
                .lineLimit(1)
            Spacer()
            if let size = item.sizeBytes, size > 0 {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(PaperFont.cn(10))
                    .foregroundStyle(PaperColor.paperFaint)
            }
            Button {
                reveal(item)
            } label: {
                Text("打开")
                    .font(PaperFont.cn(10))
                    .foregroundStyle(PaperColor.paperCinnabar)
            }
            .buttonStyle(.plain)
            .help("在 Finder 中显示")
            Button {
                pendingDelete = item
            } label: {
                Text("删除")
                    .font(PaperFont.cn(10))
                    .foregroundStyle(PaperColor.paperCinnabar)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.leading, indent ? 14 : 0)
        .frame(height: 30)
    }

    private func reveal(_ item: SDLibraryItem) {
        let target = item.kind == .hlsFolder ? item.url.deletingLastPathComponent() : item.url
        NSWorkspace.shared.activateFileViewerSelecting([target])
        print("MAC_DBG [Library] select \(target.path)")
    }

    private func emptyState(_ title: String, _ hint: String) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Text(title)
                .font(PaperFont.cn(13))
                .foregroundStyle(PaperColor.paperFaint)
            Text(hint)
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperFaint)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let scanned = SDLibrary.scan()
            DispatchQueue.main.async {
                items = scanned
                expandedSeries = Set(scanned.compactMap(\.seriesName))
            }
        }
    }

    private func refreshTasks() {
        let tasks = service.activeTasks()
        if tasks.map(\.id) != activeTasks.map(\.id) || tasks.map(\.current) != activeTasks.map(\.current) {
            activeTasks = tasks
        }
    }
}
