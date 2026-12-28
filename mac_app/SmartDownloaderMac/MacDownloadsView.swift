import SwiftUI
import AppKit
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
    var onOpenDrama: (SDDramaTarget) -> Void = { _ in }
    var dataRevision: Int = 0
    @State private var page: Page = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-downloadLibraryPreview") { return .completed }
        #endif
        return .active
    }()
    @State private var previewOpened = false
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
        let displayName: String
        let dramaTarget: SDDramaTarget?
        var metadata: SDDramaCardMetadata
        let metadataTarget: SDDramaTarget?
        let season: Int?
        let cover: NSImage?
        let bytes: Int64
        let newest: Date
        var allItems: [SDLibraryItem] { loose + seasons.flatMap(\.items) }
        var id: String { "\(name.utf8.count):\(name):\(season.map(String.init) ?? "legacy")" }
    }
    @State private var items: [SDLibraryItem] = []
    @State private var seriesGroups: [SeriesGroup] = []
    @State private var standalone: [SDLibraryItem] = []
    @State private var scanGeneration = 0
    @State private var lastLibraryRevision = -1
    @State private var expandedTasks: Set<String> = []
    @State private var selectedSeries: String?
    @State private var search = ""
    private enum LibrarySort: String, CaseIterable {
        case newest = "最新下载", oldest = "最早下载", largest = "容量从大到小", smallest = "容量从小到大"
        case playHigh = "播放数从高到低", playLow = "播放数从低到高"
    }
    @AppStorage("MacDownloads.librarySort") private var sort: LibrarySort = .newest
    @State private var editing = false
    @State private var selectedCards = Set<String>()
    @State private var pendingBulk: [SDLibraryItem] = []
    @State private var pendingCancel: [String] = []
    @State private var pendingFailureRemoval: [String] = []
    @State private var cleanupSummary = DownloadPreferences.lastCleanupSummary
    @State private var scanRunning = false
    @State private var scanPending = false
    @State private var libraryLoaded = false
    @State private var pendingDelete: SDLibraryItem?
    @State private var deletionError: String?
    @State private var activeTasks: [DownloadService.ActiveTask] = []
    @State private var taskCovers: [String: NSImage] = [:]
    @State private var taskMetadata: [String: SDDramaCardMetadata] = [:]
    @State private var loadingCoverKeys = Set<String>()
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
            refresh()
            refreshTasks()
            refreshDirStatus()
            // 下载目录可能被设置页/外接盘换过：进页再补扫一次存量封面
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-downloadLibraryPreview") { return }
            #endif
            MacDownloadCovers.backfillMissingCovers()
        }
        .onReceive(Timer.publish(every: 0.8, on: .main, in: .common).autoconnect()) { _ in
            if page == .active { refreshTasks() }
            if service.libraryRevision() != lastLibraryRevision { refresh() }
        }
        .onChange(of: search) { _ in selectedCards = [] }
        .onChange(of: dataRevision) { _ in refresh() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            SDDownloadEngine.invalidateDownloadsDirCache(); refreshDirStatus(); refresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            SDDownloadEngine.invalidateDownloadsDirCache(); refreshDirStatus(); refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: DownloadPreferences.cleanupDidFinish)) { _ in
            cleanupSummary = DownloadPreferences.lastCleanupSummary; refresh()
        }
        .confirmationDialog("取消所选下载任务？", isPresented: Binding(get: { !pendingCancel.isEmpty }, set: { if !$0 { pendingCancel = [] } }), titleVisibility: .visible) {
            Button("取消下载", role: .destructive) { pendingCancel.forEach(service.cancel); pendingCancel = []; refreshTasks() }
            Button("继续下载", role: .cancel) { pendingCancel = [] }
        }
        .confirmationDialog("移除失败记录及其未完成文件？", isPresented: Binding(get: { !pendingFailureRemoval.isEmpty }, set: { if !$0 { pendingFailureRemoval = [] } }), titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                let ids = pendingFailureRemoval; pendingFailureRemoval = []
                DispatchQueue.global(qos: .utility).async {
                    let failed = ids.filter { !service.dismissFailure(id: $0) }
                    DispatchQueue.main.async {
                        if !failed.isEmpty { deletionError = "\(failed.count) 条失败记录未能移除，源文件已保留。" }
                        refreshTasks()
                    }
                }
            }
            Button("取消", role: .cancel) { pendingFailureRemoval = [] }
        }
        .confirmationDialog("删除所选 \(pendingBulk.count) 个已下载视频？", isPresented: Binding(get: { !pendingBulk.isEmpty }, set: { if !$0 { pendingBulk = [] } }), titleVisibility: .visible) {
            Button("删除视频", role: .destructive) {
                let chosen = pendingBulk; pendingBulk = []
                DispatchQueue.global(qos: .utility).async {
                    let failures = chosen.filter { !SDLibrary.delete(item: $0, allowedRoots: SDDownloadEngine.libraryRoots()) }
                    DispatchQueue.main.async {
                        if !failures.isEmpty { deletionError = "\(failures.count) 个文件删除失败" }
                        selectedCards = []; editing = false; refresh()
                    }
                }
            }
            Button("取消", role: .cancel) { pendingBulk = [] }
        }
        .confirmationDialog("删除「\(pendingDelete?.title ?? "")」？",
                            isPresented: Binding(get: { pendingDelete != nil },
                                                 set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                guard let item = pendingDelete else { return }
                pendingDelete = nil
                DispatchQueue.global(qos: .utility).async {
                    let ok = SDLibrary.delete(item: item, allowedRoots: SDDownloadEngine.libraryRoots())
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
                segment(page == .completed ? "已下载 \(seriesGroups.count + standalone.count)" : "已下载",
                        selected: page == .completed) { page = .completed; selectedSeries = nil; refresh() }
                Spacer()
            }
            if dirStatus?.isFallback == true, !bannerDismissed { fallbackBanner }
            if let cleanupSummary {
                Text(cleanupSummary).font(PaperFont.cn(10)).foregroundStyle(PaperColor.paperFaint)
            }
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

    private struct TaskGroup: Identifiable {
        let id: String
        let series: String?
        let title: String
        let tasks: [DownloadService.ActiveTask]
    }

    private func taskGroups(_ tasks: [DownloadService.ActiveTask]) -> [TaskGroup] {
        Dictionary(grouping: tasks, by: { $0.seriesName.map { "series:" + $0 } ?? "task:" + $0.id }).map { key, values in
            let series = values.first?.seriesName
            return TaskGroup(id: key, series: series,
                             title: seriesGroups.first(where: { $0.name == series || ($0.name == SDDownloadEngine.macSeriesStem(series ?? "") && $0.season == SDDownloadEngine.seasonNumber(fromSeriesName: series)) })?.displayName ?? values.first?.displaySeries ?? series ?? values.first?.title ?? "",
                             tasks: values)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private var activeList: some View {
        let running = activeTasks.filter { !$0.isFailed }
        let failed = activeTasks.filter(\.isFailed)
        return Group {
            if activeTasks.isEmpty {
                emptyState("当前没有下载中的任务", "从浏览页或剧集页添加下载")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if !running.isEmpty {
                            Text("下载中 · \(running.count) 集").font(PaperFont.serif(13)).foregroundStyle(PaperColor.paperInk)
                            ForEach(taskGroups(running)) { group in taskGroupRow(group, failed: false) }
                        }
                        if !failed.isEmpty {
                            HStack {
                                Text("失败 · \(failed.count) 集").font(PaperFont.serif(13)).foregroundStyle(PaperColor.paperCinnabar)
                                Spacer()
                                Button("全部重试") { failed.forEach { service.retry(id: $0.id) } }.buttonStyle(.plain)
                                Button("移除全部失败") { pendingFailureRemoval = failed.map(\.id) }.buttonStyle(.plain)
                            }.font(PaperFont.cn(11))
                            ForEach(taskGroups(failed)) { group in taskGroupRow(group, failed: true) }
                        }
                    }.padding(22)
                }
            }
        }
    }

    private func taskGroupRow(_ group: TaskGroup, failed: Bool) -> some View {
        let entry = group.series.flatMap { series in seriesGroups.first { $0.name == SDDownloadEngine.macSeriesStem(series) && $0.season == SDDownloadEngine.seasonNumber(fromSeriesName: series) } }
        let expanded = expandedTasks.contains(group.id + (failed ? "-failed" : "-active"))
        let key = group.id + (failed ? "-failed" : "-active")
        let related = group.series.map { series in activeTasks.filter { $0.seriesName == series } } ?? group.tasks
        let season = SDDownloadEngine.seasonNumber(fromSeriesName: group.series)
        let taskSorts = Set(related.compactMap(\.episodeSort))
        let complete = Set((entry?.allItems ?? []).filter { ($0.seasonNumber ?? 1) == season }
            .compactMap(\.episodeSort)).subtracting(taskSorts).count
        let active = related.filter { !$0.isFailed }.count
        let errors = related.filter(\.isFailed).count
        let count = complete + active + errors
        let progress = (Double(complete) + related.filter { !$0.isFailed }.map(\.progress).reduce(0, +)) / Double(max(1, count))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                poster(entry?.cover ?? group.series.flatMap { taskCovers[$0] }, title: group.title).frame(width: 54, height: 72)
                VStack(alignment: .leading, spacing: 7) {
                    Button {
                        if expanded { expandedTasks.remove(key) } else { expandedTasks.insert(key) }
                    } label: {
                        HStack {
                            Text(group.title).font(PaperFont.serif(14, .medium)).lineLimit(1)
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 10))
                        }.foregroundStyle(PaperColor.paperInk)
                    }.buttonStyle(.plain)
                    if let stats = entry?.metadata ?? group.series.flatMap({ taskMetadata[$0] }),
                       stats.playCount != nil || stats.tags != nil {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill").font(.system(size: 8))
                            Text(stats.displayPlayCount)
                            if let tags = stats.tags { Text("· " + tags).lineLimit(1) }
                        }.font(PaperFont.cn(10)).foregroundStyle(PaperColor.paperFaint)
                    }
                    Text(group.series == nil ? stateLabel(group.tasks[0]) : "已完成 \(complete)/\(count) 集 · 下载中 \(active) · 失败 \(errors)")
                        .font(PaperFont.cn(11)).foregroundStyle(PaperColor.paperInkSub)
                    ProgressView(value: min(1, progress)).tint(PaperColor.paperCinnabar)
                }
                Spacer()
                if failed {
                    Button("重试") { group.tasks.forEach { service.retry(id: $0.id) } }
                    Button("移除") { pendingFailureRemoval = group.tasks.map(\.id) }
                } else {
                    Button("取消下载") { pendingCancel = group.tasks.map(\.id) }
                }
            }.font(PaperFont.cn(11)).buttonStyle(.plain)
            if expanded { ForEach(group.tasks) { activeRow($0) } }
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 10).fill(PaperColor.paperField.opacity(0.55)))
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
                    Button("取消") { pendingCancel = [task.id] }.buttonStyle(.plain)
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
        VStack(alignment: .leading, spacing: 12) {
            if let name = selectedSeries, let group = seriesGroups.first(where: { $0.id == name }) {
                HStack {
                    Button { selectedSeries = nil } label: { Label("返回下载库", systemImage: "chevron.left") }.buttonStyle(.plain)
                    Text(group.displayName).font(PaperFont.serif(16, .medium))
                    Spacer()
                    Text("\(group.count) 集").font(PaperFont.cn(11)).foregroundStyle(PaperColor.paperFaint)
                }.padding(.horizontal, 22).padding(.top, 12)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(group.loose.sorted(by: episodeOrder)) { item in row(item, indent: false) }
                        ForEach(group.seasons) { season in
                            seasonHeader(season)
                            ForEach(season.items.sorted(by: episodeOrder)) { item in row(item, indent: true) }
                        }
                    }.padding(.vertical, 8)
                }
            } else {
                HStack {
                    TextField("搜索已下载", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    Spacer()
                    Menu(sort.rawValue) { ForEach(LibrarySort.allCases, id: \.self) { value in Button(value.rawValue) { sort = value } } }
                    Button(editing ? "完成" : "编辑") {
                        editing.toggle(); if !editing { selectedCards = [] }
                    }.buttonStyle(.plain)
                    if editing {
                        Button("删除所选 (\(selectedCards.count))") {
                            pendingBulk = seriesGroups.filter { selectedCards.contains("series:" + $0.id) }.flatMap(\.allItems)
                                + standalone.filter { selectedCards.contains("item:" + $0.id) }
                        }.buttonStyle(.plain).foregroundStyle(PaperColor.paperCinnabar).disabled(selectedCards.isEmpty)
                    }
                }.font(PaperFont.cn(12)).padding(.horizontal, 22).padding(.top, 12)
                if items.isEmpty {
                    emptyState(libraryLoaded ? "还没有已下载的视频" : "正在读取下载库", "下载完成的视频会列在这里")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 142, maximum: 220), spacing: 16)], spacing: 18) {
                            ForEach(filteredGroups) { group in
                                libraryCard(id: "series:" + group.id, title: group.displayName,
                                            countText: "\(group.count) 集", sizeText: ByteCountFormatter.string(fromByteCount: group.bytes, countStyle: .file), image: group.cover, metadata: group.metadata) {
                                    openGroup(group)
                                }
                                .contextMenu {
                                    if !editing {
                                        Button("在 Finder 中显示") { revealGroup(group) }
                                        if group.dramaTarget != nil {
                                            Button("查看本地文件") { selectedSeries = group.id }
                                        }
                                    }
                                }
                            }
                            ForEach(filteredLoose) { item in
                                libraryCard(id: "item:" + item.id, title: item.title,
                                            countText: "本地文件", sizeText: item.sizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—", image: nil) { reveal(item) }
                                .contextMenu {
                                    if !editing { Button("在 Finder 中显示") { reveal(item) } }
                                }
                            }
                        }.padding(22)
                    }
                }
            }
        }
    }

    private var filteredGroups: [SeriesGroup] {
        let groups = seriesGroups.filter { search.isEmpty || $0.displayName.localizedCaseInsensitiveContains(search) }
        if sort == .playHigh || sort == .playLow {
            return SDDramaCardMetadata.ordered(groups.sorted { $0.id < $1.id }, ascending: sort == .playLow) { $0.metadata.playCount }
        }
        return groups.sorted {
            switch sort {
            case .newest: if $0.newest != $1.newest { return $0.newest > $1.newest }
            case .oldest: if $0.newest != $1.newest { return $0.newest < $1.newest }
            case .largest: if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            case .smallest: if $0.bytes != $1.bytes { return $0.bytes < $1.bytes }
            case .playHigh, .playLow: break
            }
            return $0.id < $1.id
        }
    }
    private var filteredLoose: [SDLibraryItem] {
        standalone.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }.sorted {
            switch sort {
            case .newest: return ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
            case .oldest: return ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast)
            case .largest: return ($0.sizeBytes ?? 0) > ($1.sizeBytes ?? 0)
            case .smallest: return ($0.sizeBytes ?? 0) < ($1.sizeBytes ?? 0)
            case .playHigh, .playLow: return $0.title < $1.title
            }
        }
    }
    private func episodeOrder(_ lhs: SDLibraryItem, _ rhs: SDLibraryItem) -> Bool {
        if lhs.episodeSort != rhs.episodeSort { return (lhs.episodeSort ?? Int.max) < (rhs.episodeSort ?? Int.max) }
        return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }

    private func poster(_ image: NSImage?, title: String) -> some View {
        GeometryReader { geo in
            ZStack {
                Rectangle().fill(PaperColor.paperChipIdle)
                if let image { Image(nsImage: image).resizable().scaledToFill() }
                else { Image(systemName: "film").font(.system(size: 18)).foregroundStyle(PaperColor.paperFaint) }
            }.frame(width: geo.size.width, height: geo.size.height).clipped()
        }.clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func libraryCard(id: String, title: String, countText: String, sizeText: String, image: NSImage?, metadata: SDDramaCardMetadata = SDDramaCardMetadata(), action: @escaping () -> Void) -> some View {
        Button {
            if editing {
                if selectedCards.contains(id) { selectedCards.remove(id) }
                else { selectedCards.insert(id) }
            } else { action() }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                poster(image, title: title).aspectRatio(0.75, contentMode: .fit)
                    .overlay(alignment: .topTrailing) {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(countText).font(PaperFont.cn(11, .semibold))
                            Text(sizeText).font(PaperFont.cn(10))
                        }
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
                        .padding(6)
                    }
                    .overlay(alignment: .topLeading) {
                        if editing {
                            Image(systemName: selectedCards.contains(id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(PaperColor.paperCinnabar).padding(8)
                        }
                    }
                Text(title).font(PaperFont.cn(12)).foregroundStyle(PaperColor.paperInk).lineLimit(1)
                Text(metadata.tags ?? "—").font(PaperFont.cn(10)).foregroundStyle(PaperColor.paperFaint).lineLimit(1)
                HStack(spacing: 4) {
                    Image(systemName: "play.fill").font(.system(size: 8))
                    Text(metadata.displayPlayCount).font(PaperFont.cn(10, .medium)).lineLimit(1)
                }.foregroundStyle(PaperColor.paperFaint)
            }.contentShape(Rectangle())
        }.buttonStyle(PosterHoverButtonStyle(enabled: !editing)).help(title)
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
            Text(item.episodeSort.map { "第 \($0) 集" } ?? item.title)
                .font(PaperFont.cn(12))
                .foregroundStyle(PaperColor.paperInk)
                .lineLimit(1)
            Spacer()
            Text(item.url.deletingLastPathComponent().path).lineLimit(1)
                .truncationMode(.middle).font(PaperFont.cn(9)).foregroundStyle(PaperColor.paperFaint)
                .help(item.url.path)
            if let size = item.sizeBytes, size > 0 {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(PaperFont.cn(10))
                    .foregroundStyle(PaperColor.paperFaint)
            }
            Button {
                reveal(item)
            } label: {
                Text("在 Finder 中显示")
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

    private func openGroup(_ group: SeriesGroup) {
        print("MAC_DBG [Library] route destination=\(group.dramaTarget == nil ? "local-files" : "native-drama")")
        if let target = group.dramaTarget { onOpenDrama(target) }
        else { selectedSeries = group.id }
    }

    private func revealGroup(_ group: SeriesGroup) {
        let targets = group.allItems.map { item in
            item.kind == .hlsFolder ? item.url.deletingLastPathComponent() : item.url
        }
        NSWorkspace.shared.activateFileViewerSelecting(targets)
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

    private static let posterImages: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()
    private static func cachedImage(_ url: URL) -> NSImage? {
        let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = (url.path + "#\(stamp)") as NSString
        if let image = posterImages.object(forKey: key) { return image }
        guard let image = NSImage(contentsOf: url) else { return nil }
        posterImages.setObject(image, forKey: key)
        return image
    }

    private func refresh() {
        if scanRunning { scanPending = true; return }
        scanRunning = true
        lastLibraryRevision = service.libraryRevision()
        scanGeneration += 1
        let generation = scanGeneration
        DispatchQueue.global(qos: .utility).async {
            let scanned = SDLibrary.scanAll()
            // 一次分组在后台完成，SwiftUI body 不再为每部剧、每一季反复遍历全库。
            let bySeries = Dictionary(grouping: scanned.compactMap { item -> (String, SDLibraryItem)? in
                item.seriesName.map { ($0, item) }
            }, by: { $0.0 })
            let groups = bySeries.keys.sorted().flatMap { name -> [SeriesGroup] in
                let all = bySeries[name, default: []].map { $0.1 }
                let buckets = Dictionary(grouping: all, by: \.seasonNumber)
                return buckets.keys.sorted { ($0 ?? 0) < ($1 ?? 0) }.map { season in
                    let episodes = buckets[season] ?? []
                    // Season-aware identity, not the physical stem alone; legacy flat files are valid.
                    let target = SDDramaCache.downloadedDramaTarget(seriesName: name,
                        episodeSorts: episodes.map(\.episodeSort), macSeason: season, requireCompleteMapping: false)
                    let identity = target.flatMap { SDDramaCache.seriesIdentity(site: $0.site, dramaID: $0.dramaID) }
                        ?? (season == nil ? SDDramaCache.seriesIdentity(forSeriesName: name) : nil)
                    let metadataTarget = identity.map { SDDramaTarget(site: $0.site, dramaID: $0.dramaID, episodeNumber: 1) }
                    let displayName = identity.flatMap { SDDramaCache.load(site: $0.site, dramaID: $0.dramaID)?.name }
                        ?? (season.map { "\(name) · S\($0)" } ?? name)
                    let coverURL = identity.flatMap { MacDramaPoster.cached(site: $0.site, dramaID: $0.dramaID) }
                    let folderCover = episodes.first.map { $0.url.deletingLastPathComponent().appendingPathComponent("cover.jpg") }
                    let image = (coverURL ?? folderCover).flatMap { Self.cachedImage($0) }
                    let seasons = season.map { [SeasonGroup(number: $0, items: episodes)] } ?? []
                    return SeriesGroup(name: name, loose: season == nil ? episodes : [],
                                       seasons: seasons, count: episodes.count, displayName: displayName,
                                       dramaTarget: target, metadata: SDDramaCardMetadata(), metadataTarget: metadataTarget, season: season,
                                       cover: image, bytes: episodes.reduce(0) { $0 + ($1.sizeBytes ?? 0) },
                                       newest: episodes.compactMap(\.createdAt).max() ?? .distantPast)
                }
            }
            let partition = Dictionary(grouping: groups) { group in
                group.dramaTarget.map { "drama:\($0.site)#\($0.dramaID)" } ?? "local:\(group.id)"
            }
            let merged = partition.values.compactMap { parts -> SeriesGroup? in
                guard let base = parts.sorted(by: { ($0.season != nil ? 0 : 1, $0.id) < ($1.season != nil ? 0 : 1, $1.id) }).first else { return nil }
                guard parts.count > 1 else { return base }
                let bySeason = Dictionary(grouping: parts.flatMap(\.seasons), by: \.number)
                return SeriesGroup(name: base.name, loose: parts.flatMap(\.loose),
                    seasons: bySeason.keys.sorted().map { SeasonGroup(number: $0, items: bySeason[$0, default: []].flatMap(\.items)) },
                    count: parts.reduce(0) { $0 + $1.count }, displayName: base.displayName,
                    dramaTarget: base.dramaTarget, metadata: base.metadata, metadataTarget: base.metadataTarget,
                    season: base.season, cover: base.cover ?? parts.compactMap(\.cover).first,
                    bytes: parts.reduce(0) { $0 + $1.bytes }, newest: parts.map(\.newest).max() ?? base.newest)
            }
            let metadata = SDDramaCache.cardMetadata(for: merged.compactMap { $0.metadataTarget.map { ($0.site, $0.dramaID) } })
            let enriched = merged.map { group -> SeriesGroup in
                var copy = group
                if let target = group.metadataTarget { copy.metadata = metadata["\(target.site)#\(target.dramaID)"] ?? SDDramaCardMetadata() }
                return copy
            }
            let loose = scanned.filter { $0.seriesName == nil }
            DispatchQueue.main.async {
                guard scanGeneration == generation else { return }
                scanRunning = false
                libraryLoaded = true
                items = scanned
                seriesGroups = enriched
                standalone = loose
                #if DEBUG
                let args = ProcessInfo.processInfo.arguments
                if args.contains("-downloadLibraryPreview"), !previewOpened,
                   let index = args.firstIndex(of: "-downloadLibraryPreviewSeries"), index+1 < args.count,
                   let group = enriched.first(where: { $0.displayName == args[index+1] }) {
                    previewOpened = true
                    openGroup(group)
                }
                #endif
                if scanPending { scanPending = false; refresh() }
            }
        }
    }

    private func refreshTasks() {
        let tasks = service.activeTasks()
        if tasks != activeTasks { activeTasks = tasks }
        for task in tasks {
            guard let series = task.seriesName, taskCovers[series] == nil, !loadingCoverKeys.contains(series),
                  let site = task.site, let dramaID = task.dramaID else { continue }
            loadingCoverKeys.insert(series)
            DispatchQueue.global(qos: .utility).async {
                let image = MacDramaPoster.cached(site: site, dramaID: dramaID).flatMap { NSImage(contentsOf: $0) }
                let metadata = SDDramaCache.cardMetadata(for: [(site,dramaID)])["\(site)#\(dramaID)"]
                DispatchQueue.main.async {
                    if let image { taskCovers[series] = image }
                    if let metadata { taskMetadata[series] = metadata }
                }
            }
        }
    }
}
