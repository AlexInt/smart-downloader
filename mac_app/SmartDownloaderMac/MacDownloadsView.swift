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

    let service: DownloadService
    @State private var page: Page = .active
    private struct SeasonGroup: Identifiable {
        let number: Int
        let items: [SDLibraryItem]
        var id: Int { number }
    }
    private struct SeriesGroup: Identifiable {
        let name: String
        let loose: [SDLibraryItem]
        let seasons: [SeasonGroup]
        let count: Int
        var id: String { name }
    }
    @State private var items: [SDLibraryItem] = []
    @State private var seriesGroups: [SeriesGroup] = []
    @State private var standalone: [SDLibraryItem] = []
    @State private var scanGeneration = 0
    @State private var lastLibraryRevision = -1
    @State private var expandedSeries: Set<String> = []
    @State private var pendingDelete: SDLibraryItem?
    @State private var deletionError: String?
    @State private var activeTasks: [DownloadService.ActiveTask] = []
    /// 下载根目录现状（外接盘没接上 → 回落态，页面顶部挂横幅）
    @State private var dirStatus: SDDownloadEngine.SDDownloadsDirStatus?
    /// 记录里指向的文件已经不在磁盘上的集数（「另有 N 集在没接上的位置」）
    @State private var missingRecorded = 0
    /// 横幅关闭：只关本次运行，状态反复时不再骚扰（2026-12-12 拍板）
    @State private var bannerDismissed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)
            content
        }
        .background(PaperColor.paper)
        .onAppear {
            if page == .completed { refresh() }
            refreshTasks()
            refreshDirStatus()
            // 下载目录可能被设置页/外接盘换过：进页再补扫一次存量封面
            MacDownloadCovers.backfillMissingCovers()
        }
        .onReceive(Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()) { _ in
            if page == .active { refreshTasks() }
            else if service.libraryRevision() != lastLibraryRevision { refresh() }
        }
        .confirmationDialog("删除「\(pendingDelete?.title ?? "")」？",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard let item = pendingDelete else { return }
                pendingDelete = nil
                DispatchQueue.global(qos: .utility).async {
                    let ok = SDLibrary.delete(item: item)
                    DispatchQueue.main.async {
                        if !ok { deletionError = "无法删除「\(item.title)」，文件和记录已保留。" }
                        refresh()
                    }
                }
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        }
        .alert("删除失败", isPresented: Binding(get: { deletionError != nil },
                                              set: { if !$0 { deletionError = nil } })) {
            Button("好") { deletionError = nil }
        } message: { Text(deletionError ?? "") }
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
                segment(page == .active ? "下载中 \(activeTasks.filter { !$0.isFailed }.count)" : "下载中",
                        selected: page == .active) { page = .active; refreshTasks() }
                segment(page == .completed ? "已下载 \(items.count)" : "已下载",
                        selected: page == .completed) { page = .completed; refresh() }
                Spacer()
            }
            if dirStatus?.isFallback == true, !bannerDismissed { fallbackBanner }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }

    /// 回落到默认目录时的细横幅：说清「为什么」「现在存哪」「还有多少集在没接上的位置」
    private var fallbackBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "externaldrive.badge.xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PaperColor.paperCinnabar)
            Text(bannerText)
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperInkSub)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                bannerDismissed = true
                print("MAC_DBG [DownloadDir] 横幅已关闭（本次运行不再提示）")
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(PaperColor.paperFaint)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("本次运行不再提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(PaperColor.paperField.opacity(0.55))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(PaperColor.paperFieldLine.opacity(0.8), lineWidth: 1)
        )
    }

    private var bannerText: String {
        var text = "选定的下载位置暂时用不了（\(dirStatus?.reason ?? "外接盘未连接")），现在先存到默认位置 "
            + shortDefaultDir
        if missingRecorded > 0 {
            text += "；另有 \(missingRecorded) 集在没接上的位置，接回磁盘就能打开"
        }
        return text
    }

    private var shortDefaultDir: String {
        let path = SDDownloadEngine.defaultDownloadsDir().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    /// 探一次目录现状 + 缺文件集数（不阻塞主线程，缺文件统计走后台）
    private func refreshDirStatus() {
        DispatchQueue.global(qos: .utility).async {
            SDDownloadEngine.invalidateDownloadsDirCache()
            let status = SDDownloadEngine.downloadsDirStatus()
            let missing = status.isFallback ? SDDramaCache.recordedFoldersMissingCount() : 0
            DispatchQueue.main.async {
                dirStatus = status
                missingRecorded = missing
            }
        }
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
                if task.isFailed {
                    Button("重试") { service.retry(id: task.id); refreshTasks() }.buttonStyle(.plain)
                } else {
                    Button("取消") { service.cancel(id: task.id) }.buttonStyle(.plain)
                }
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
                        ForEach(seriesGroups) { series in
                            seriesHeader(series)
                            if expandedSeries.contains(series.name) {
                                ForEach(series.loose) { item in row(item, indent: true) }
                                ForEach(series.seasons) { season in
                                    seasonHeader(season)
                                    ForEach(season.items) { item in row(item, indent: true) }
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

    private func seriesHeader(_ group: SeriesGroup) -> some View {
        let series = group.name
        let expanded = expandedSeries.contains(series)
        return HStack(spacing: 6) {
            PaperChevronShape(pointsLeft: !expanded)
                .stroke(PaperColor.paperIcon, lineWidth: 1.2)
                .frame(width: 6.5, height: 13)
            Text(series)
                .font(PaperFont.cn(13))
                .foregroundStyle(PaperColor.paperInk)
            Text("\(group.count) 集")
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

    private func seasonHeader(_ season: SeasonGroup) -> some View {
        HStack(spacing: 6) {
            Text(String(format: "S%02d", season.number))
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperFaint)
            Text("\(season.items.count) 集")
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
        lastLibraryRevision = service.libraryRevision()
        scanGeneration += 1
        let generation = scanGeneration
        DispatchQueue.global(qos: .utility).async {
            let scanned = SDLibrary.scan()
            // 一次分组在后台完成，SwiftUI body 不再为每部剧、每一季反复遍历全库。
            let bySeries = Dictionary(grouping: scanned.compactMap { item -> (String, SDLibraryItem)? in
                item.seriesName.map { ($0, item) }
            }, by: { $0.0 })
            let groups = bySeries.keys.sorted().map { name -> SeriesGroup in
                let episodes = bySeries[name, default: []].map { $0.1 }
                let bySeason = Dictionary(grouping: episodes.compactMap { item -> (Int, SDLibraryItem)? in
                    item.seasonNumber.map { ($0, item) }
                }, by: { $0.0 })
                let seasons = bySeason.keys.sorted().map { number in
                    SeasonGroup(number: number, items: bySeason[number, default: []].map { $0.1 })
                }
                return SeriesGroup(name: name, loose: episodes.filter { $0.seasonNumber == nil },
                                   seasons: seasons, count: episodes.count)
            }
            let loose = scanned.filter { $0.seriesName == nil }
            DispatchQueue.main.async {
                guard scanGeneration == generation else { return }
                let oldNames = Set(seriesGroups.map(\.name))
                let names = Set(groups.map(\.name))
                expandedSeries = expandedSeries.intersection(names).union(names.subtracting(oldNames))
                items = scanned
                seriesGroups = groups
                standalone = loose
            }
        }
    }

    private func refreshTasks() {
        let tasks = service.activeTasks()
        if tasks != activeTasks {
            activeTasks = tasks
        }
    }
}
