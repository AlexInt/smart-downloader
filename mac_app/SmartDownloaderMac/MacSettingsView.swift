import SwiftUI
import SwiftDownloadCore

// MARK: - Mac「设置」页（2026-12-11 用户拍板侧边栏时点「设置」没反应 → 补页面）
//
// 与 iOS 设置页逐组对齐（2026-12-11 用户「与 iOS 比设置里的内容缺的太多」），只落 Mac
// 真正有的能力（不编造 iOS 专属项——iOS 的「播放器 · 全屏手势调节音量」Mac 无原生播放器，不设）：
//   显示：外观（MacAppearanceStore，写入即下发 NSApp.appearance）
//   启动进入：启动时打开哪页（MacLaunchTab，下次启动生效）
//   浏览：打开 Web 剧集页开关（MacDramaRoutePreferences）
//   浏览页快捷站点：增删改 + 默认加载单选（MacQuickLinkStore）
//   下载管理：未播放视频保留期（DownloadPreferences.retentionDays）
//   关于：版本、下载目录、日志位置、恢复默认（全量回默认，先确认）
// 纸本视觉与其它页同一套 token。

struct MacSettingsView: View {
    @EnvironmentObject private var favoriteSync: FavoriteSyncAccountViewModel
    @State private var retentionDays: Int = DownloadPreferences.retentionDays
    @State private var showsRetentionPicker = false
    @State private var cleanMP4 = DownloadPreferences.cleanMP4
    @State private var confirmsMP4Cleanup = false
    /// 下载根目录（设置页点击行可改，2026-12-12 用户要求「默认下载资源地址可点击选择」）
    /// 现状快照：用户选的目录 / 实际生效目录 / 是否正在回落 / 原因（外接盘拔了就是回落态）
    @State private var downloadsDirStatus = SDDownloadEngine.downloadsDirStatus()
    @State private var downloadDirNote: String?
    /// 「打开 Web 剧集页」：关 = 点剧集链接推原生剧集页（默认），开 = 留在网页里
    /// （与 iOS 设置页同口径，架构评审 ④「浏览页路由一个策略」的开关侧）
    @State private var useWebDramaPage = MacDramaRoutePreferences.useWebDramaPage
    @State private var showsAppearancePicker = false
    @State private var showsLaunchPicker = false
    @State private var appearanceMode = MacAppearanceStore().mode
    @State private var launchTab = MacLaunchTab.current
    /// 浏览页快捷站点
    @State private var quickLinks: [MacQuickLink] = MacQuickLinkStore().load()
    @State private var defaultLinkID: UUID? = MacQuickLinkStore().resolvedDefaultID(in: MacQuickLinkStore().load())
    @State private var editingLink: MacQuickLink?
    @State private var editingName = ""
    @State private var editingURL = ""
    @State private var showsLinkEditor = false
    /// 恢复默认会把外观/启动页/路由开关/保留期/快捷站点一起回默认值，先确认
    @State private var showsRestoreConfirm = false
    /// 缓存：封面占用 + 清空确认 + 清完的提示（2026-12-12 用户要求加「清空缓存图片等资源」）
    @State private var coverCacheSummary = ""
    @State private var showsClearCacheConfirm = false
    @State private var cacheClearedNote: String?

    private static let retentionOptions = [0, 7, 15, 30, 90]

    private var appearanceModeLabel: String { appearanceMode.rawValue }
    private var launchTabLabel: String { launchTab.title }

    private func saveQuickLinks() {
        let store = MacQuickLinkStore()
        store.save(quickLinks)
        // 保存后若默认条目被删，清掉
        if let id = store.defaultID, !quickLinks.contains(where: { $0.id == id }) {
            store.defaultID = nil
        }
    }

    private func beginEdit(_ link: MacQuickLink?) {
        editingLink = link
        editingName = link?.name ?? ""
        editingURL = link?.url ?? ""
        showsLinkEditor = true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if favoriteSync.state.isSignedIn {
                        accountGroup
                    }
                    group("显示") {
                        row("外观", value: appearanceModeLabel) {
                            showsAppearancePicker = true
                        }
                        footnote("跟随系统，或强制浅色 / 深色。纸本 token 浅深成对，自动切换。")
                    }

                    group("启动进入") {
                        row("启动时打开", value: launchTabLabel) {
                            showsLaunchPicker = true
                        }
                        footnote("下次启动生效，当前会话不自动跳页。")
                    }

                    group("浏览") {
                        toggleRow("打开 Web 剧集页", isOn: $useWebDramaPage) {
                            MacDramaRoutePreferences.useWebDramaPage = useWebDramaPage
                            print("MAC_DBG [Settings] useWebDramaPage=\(useWebDramaPage)")
                        }
                        footnote("默认关闭：浏览页点到剧集会推入原生剧集页（可下载选集）。开启后剧集链接留在网页里打开。")
                    }

                    group("浏览页快捷站点") {
                        if quickLinks.isEmpty {
                            Text("还没有站点，点下面添加。")
                                .font(PaperFont.cn(11))
                                .foregroundStyle(PaperColor.paperInkSub)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(quickLinks) { link in
                            quickLinkRow(link)
                        }
                        Button { beginEdit(nil) } label: {
                            Text("+ 添加站点")
                                .font(PaperFont.cn(13))
                                .foregroundStyle(PaperColor.paperIcon)
                        }
                        .buttonStyle(.plain)
                        footnote("标签显示在网址栏下方，网址是点它要访问的地址；圆圈单选「默认加载」，再点一次取消默认。")
                    }

                    group("下载管理") {
                        row("下载目录", value: downloadsDirDisplay) {
                            chooseDownloadsDir()
                        }
                        if downloadsDirStatus.isFallback {
                            warningFootnote("当前不可用：\(downloadsDirStatus.reason ?? "位置异常")。这次下载改存到默认位置 \(defaultDirDisplay)，磁盘接回来会自动改回你选的位置。")
                        }
                        if downloadsDirStatus.configured != nil, !downloadsDirStatus.uuidAvailable {
                            footnote("这个位置取不到卷身份（网络卷等），只检查「目录在不在 + 能不能写」。")
                        }
                        if SDDownloadEngine.customDownloadsDir != nil {
                            Button {
                                applyDownloadsDir(nil)
                            } label: {
                                Text("恢复默认位置")
                                    .font(PaperFont.cn(12))
                                    .foregroundStyle(PaperColor.paperIcon)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 2)
                        }
                        if let note = downloadDirNote {
                            footnote(note)
                        }
                        footnote("点这一行选择保存位置（用户主目录内，或 /Volumes 下的移动硬盘），之后的新下载都存到这里；已下载的剧仍留在原目录。外接盘没接时会临时存到默认目录 \(defaultDirDisplay)。")
                        row("未播放视频保留期", value: retentionLabel) {
                            showsRetentionPicker = true
                        }
                        footnote("启动时自动清理超期且从未播放的已下载集；选「关闭」则保留全部。")
                        row("按保留期清理 MP4", value: cleanMP4 ? "开启" : "关闭") {
                            if cleanMP4 {
                                cleanMP4 = false
                                DownloadPreferences.cleanMP4 = false
                            } else { confirmsMP4Cleanup = true }
                        }
                        footnote("默认关闭。Mac 无法判断其他播放器里的观看记录。")
                    }

                    group("缓存") {
                        infoRow("剧集封面", value: coverCacheSummary)
                        Button {
                            showsClearCacheConfirm = true
                        } label: {
                            Text("清空缓存图片")
                                .font(PaperFont.cn(12))
                                .foregroundStyle(PaperColor.paperCinnabar)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                        if let note = cacheClearedNote {
                            footnote(note)
                        }
                        footnote("清理已缓存的剧集封面与网页缓存（图片、脚本等临时文件）；收藏、下载、登录状态都保留，图片会在下次打开剧集页时重新获取。")
                    }

                    group("关于") {
                        infoRow("版本", value: versionString)
                        infoRow("调试日志", value: MacDebugLogMirror.fileURL?.path ?? "未开启（Release）")
                        Button {
                            showsRestoreConfirm = true
                        } label: {
                            Text("恢复默认")
                                .font(PaperFont.cn(12))
                                .foregroundStyle(PaperColor.paperCinnabar)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
            }
        }
        .background(PaperColor.paper)
        .onAppear { refreshFromStores() }
        .confirmationDialog("清空缓存图片？", isPresented: $showsClearCacheConfirm, titleVisibility: .visible) {
            Button("清空缓存", role: .destructive) { performClearCache() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除已缓存的剧集封面（\(coverCacheSummary)）和网页缓存。收藏、下载、登录状态不受影响，图片下次打开剧集页会重新获取。")
        }
        .confirmationDialog("恢复默认设置？", isPresented: $showsRestoreConfirm, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) { performRestoreDefaults() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("外观、启动进入、剧集页开关、视频保留期限与快捷站点都会回到默认状态。")
        }
        .confirmationDialog("开启 MP4 自动清理？", isPresented: $confirmsMP4Cleanup, titleVisibility: .visible) {
            Button("开启", role: .destructive) {
                cleanMP4 = true
                DownloadPreferences.cleanMP4 = true
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("下次启动时，超期且没有本应用播放记录的剧集 MP4 会被删除。其他播放器的观看记录无法判断。")
        }
        .paperModal(isPresented: $showsRetentionPicker) {
            retentionPicker
                .frame(width: 300, height: 320)
        }
        .paperModal(isPresented: $showsAppearancePicker) {
            appearancePicker
                .frame(width: 300, height: 260)
        }
        .paperModal(isPresented: $showsLaunchPicker) {
            launchPicker
                .frame(width: 300, height: 300)
        }
        .paperModal(isPresented: $showsLinkEditor) {
            linkEditor
                // 编辑已有站点多一行「删除该站点」，比新增高 50pt
                .frame(width: 360, height: editingLink == nil ? 250 : 300)
        }
    }

    /// 进页时从各 Service 现读一遍（侧边栏切走再切回会重建视图，@State 初值可能来自旧存储）
    private func refreshFromStores() {
        retentionDays = DownloadPreferences.retentionDays
        cleanMP4 = DownloadPreferences.cleanMP4
        appearanceMode = MacAppearanceStore().mode
        launchTab = MacLaunchTab.current
        useWebDramaPage = MacDramaRoutePreferences.useWebDramaPage
        let store = MacQuickLinkStore()
        quickLinks = store.load()
        defaultLinkID = store.resolvedDefaultID(in: quickLinks)
        SDDownloadEngine.invalidateDownloadsDirCache()
        downloadsDirStatus = SDDownloadEngine.downloadsDirStatus()
        downloadDirNote = nil
        coverCacheSummary = MacCacheCleaner.coverSummary()
        cacheClearedNote = nil
        print("MAC_DBG [Settings] onAppear retention=\(retentionDays) appearance=\(appearanceMode.rawValue) launch=\(launchTab.title) links=\(quickLinks.count) coverCache=\(coverCacheSummary) downloadsDir=\(downloadsDirPath) fallback=\(downloadsDirStatus.isFallback)")
    }

    // MARK: - 头部

    private var header: some View {
        HStack {
            Text("设置")
                .font(PaperFont.serif(17))
                .foregroundStyle(PaperColor.paperInk)
            Spacer()
        }
        .padding(.horizontal, 22)
        .frame(height: 52)
    }

    // MARK: - 分组

    private var accountGroup: some View {
        group("账号") {
            infoRow("收藏同步账号", value: "已登录")
            Button { favoriteSync.signOut() } label: {
                Text("退出登录")
                    .font(PaperFont.cn(12))
                    .foregroundStyle(PaperColor.paperCinnabar)
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
            footnote("退出后，本机收藏仍会保留。")
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(PaperFont.cn(12, .semibold))
                .foregroundStyle(PaperColor.paperInkSub)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(PaperColor.paperField.opacity(0.5))
            )
        }
    }

    private func row(_ title: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 0) {
                Text(title)
                    .font(PaperFont.cn(13))
                    .foregroundStyle(PaperColor.paperInk)
                Spacer(minLength: 8)
                Text(value)
                    .font(PaperFont.cn(12))
                    .foregroundStyle(PaperColor.paperInkSub)
                PaperChevronShape(pointsLeft: false)
                    .stroke(PaperColor.paperLineIdle, lineWidth: 1.2)
                    .frame(width: 6, height: 12)
                    .padding(.leading, 6)
            }
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 自绘开关（纸本风：墨色轨道 + 纸白圆钮；开=朱砂底）
    private func toggleRow(_ title: String, isOn: Binding<Bool>, onChange: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(PaperFont.cn(13))
                .foregroundStyle(PaperColor.paperInk)
            Spacer(minLength: 8)
            Button {
                isOn.wrappedValue.toggle()
                onChange()
            } label: {
                ZStack(alignment: isOn.wrappedValue ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn.wrappedValue ? PaperColor.paperCinnabar : PaperColor.paperSwitchOff)
                        .frame(width: 40, height: 22)
                    Circle()
                        .fill(PaperColor.paperKnob)
                        .frame(width: 18, height: 18)
                        .padding(.horizontal, 2)
                }
                .frame(width: 40, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isOn.wrappedValue ? "已开启" : "已关闭")
        }
        .frame(height: 30)
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(PaperFont.cn(13))
                .foregroundStyle(PaperColor.paperInk)
            Spacer(minLength: 8)
            Text(value)
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperFaint)
                .lineLimit(1)
                .truncationMode(.head)
        }
        .frame(height: 26)
    }

    /// 红字说明（回落告警这类需要被看见的）
    private func warningFootnote(_ text: String) -> some View {
        Text(text)
            .font(PaperFont.cn(11))
            .foregroundStyle(PaperColor.paperCinnabar)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(PaperFont.cn(10))
            .foregroundStyle(PaperColor.paperFaint)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - 快捷站点行（与 iOS quickLinkRow 同口径）

    /// 单行：标签 + 默认标记 …… 网址 + 默认单选圆圈。
    /// 两个 Button 平级放 HStack 里（不嵌套）——整行进编辑器、圆圈改默认。
    private func quickLinkRow(_ link: MacQuickLink) -> some View {
        HStack(spacing: 8) {
            Button { beginEdit(link) } label: {
                HStack(spacing: 8) {
                    Text(link.name)
                        .font(PaperFont.cn(13))
                        .foregroundStyle(PaperColor.paperInk)
                        .lineLimit(1)
                    if isDefault(link) {
                        Text("默认")
                            .font(PaperFont.cn(9, .medium))
                            .foregroundStyle(PaperColor.paperCinnabar)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(PaperColor.paperCinnabar.opacity(0.16), in: Capsule())
                    }
                    Spacer(minLength: 8)
                    Text(link.url)
                        .font(PaperFont.cn(11))
                        .foregroundStyle(PaperColor.paperInkSub)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { toggleDefault(link) } label: {
                defaultDot(isOn: isDefault(link))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isDefault(link) ? "取消默认加载" : "设为默认加载")
        }
    }

    /// 默认单选圆圈（iOS DefaultDot 同语义，缩到行高 30 内）
    private func defaultDot(isOn: Bool) -> some View {
        ZStack {
            Circle()
                .stroke(isOn ? PaperColor.paperCinnabar : PaperColor.paperLineIdle, lineWidth: 1.2)
            if isOn {
                Circle().fill(PaperColor.paperCinnabar).frame(width: 8, height: 8)
            }
        }
        .frame(width: 14, height: 14)
    }

    private func isDefault(_ link: MacQuickLink) -> Bool { defaultLinkID == link.id }

    /// 单选：点别的覆盖，点已默认的 = 显式取消（回落恢复上次访问页）
    private func toggleDefault(_ link: MacQuickLink) {
        let next: UUID? = defaultLinkID == link.id ? nil : link.id
        defaultLinkID = next
        MacQuickLinkStore().defaultID = next
        print("MAC_DBG [Settings] defaultQuickLink=\(next?.uuidString ?? "nil")")
    }

    /// 列表变化后重算生效默认（与 iOS refreshEffectiveDefault 同规则）
    private func refreshEffectiveDefault() {
        let store = MacQuickLinkStore()
        if store.hasConfiguredDefault,
           let id = store.defaultID,
           !quickLinks.contains(where: { $0.id == id }) {
            store.defaultID = nil
        }
        defaultLinkID = store.resolvedDefaultID(in: quickLinks)
    }

    // MARK: - 外观 / 启动选择浮层

    private var appearancePicker: some View {
        VStack(alignment: .leading, spacing: 0) {
            pickerHeader("外观") { showsAppearancePicker = false }
            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)
            VStack(spacing: 0) {
                ForEach(MacAppearanceMode.allCases) { mode in
                    Button { selectAppearance(mode) } label: {
                        HStack {
                            Text(mode.rawValue)
                                .font(PaperFont.cn(13))
                                .foregroundStyle(PaperColor.paperInk)
                            Spacer()
                            if mode == appearanceMode {
                                PaperCheckShape()
                                    .stroke(PaperColor.paperCinnabar, lineWidth: 1.4)
                                    .frame(width: 12, height: 12)
                            }
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
            Spacer(minLength: 0)
        }
        .background(PaperColor.paper)
    }

    private func selectAppearance(_ mode: MacAppearanceMode) {
        appearanceMode = mode
        let store = MacAppearanceStore()
        store.mode = mode
        store.apply()                       // 写入即全局生效（与 iOS 外观同规，唯一入口 NSApp.appearance）
        showsAppearancePicker = false
    }

    private var launchPicker: some View {
        VStack(alignment: .leading, spacing: 0) {
            pickerHeader("启动进入") { showsLaunchPicker = false }
            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)
            VStack(spacing: 0) {
                ForEach(MacLaunchTab.allCases) { tab in
                    Button { selectLaunchTab(tab) } label: {
                        HStack {
                            Text(tab.title)
                                .font(PaperFont.cn(13))
                                .foregroundStyle(PaperColor.paperInk)
                            Spacer()
                            if tab == launchTab {
                                PaperCheckShape()
                                    .stroke(PaperColor.paperCinnabar, lineWidth: 1.4)
                                    .frame(width: 12, height: 12)
                            }
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)
            Spacer(minLength: 0)
        }
        .background(PaperColor.paper)
    }

    private func selectLaunchTab(_ tab: MacLaunchTab) {
        launchTab = tab
        MacLaunchTab.current = tab
        print("MAC_DBG [Settings] launchTab=\(tab.title)（下次启动生效，当前会话不跳页）")
        showsLaunchPicker = false
    }

    // MARK: - 站点编辑器（新增 / 修改共用）

    private var linkEditor: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button("取消") { showsLinkEditor = false }
                    .font(PaperFont.cn(13))
                    .foregroundStyle(PaperColor.paperIcon)
                Spacer(minLength: 8)
                Text(editingLink == nil ? "添加站点" : "编辑站点")
                    .font(PaperFont.serif(15))
                    .foregroundStyle(PaperColor.paperInk)
                Spacer(minLength: 8)
                Button("完成") { commitLink() }
                    .font(PaperFont.cn(13, .medium))
                    .foregroundStyle(canCommitLink ? PaperColor.paperCinnabar : PaperColor.paperLineIdle)
                    .disabled(!canCommitLink)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18)
            .frame(height: 44)

            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 20) {
                editorField("标签", placeholder: "例如 苹果", text: $editingName)
                editorField("网址", placeholder: "例如 https://example.com", text: $editingURL)
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)

            if editingLink != nil {
                Button("删除该站点") { deleteEditingLink() }
                    .font(PaperFont.cn(13))
                    .foregroundStyle(PaperColor.paperCinnabar)
                    .padding(.top, 18)
                    .padding(.leading, 18)
            }

            Spacer(minLength: 0)
        }
        .background(PaperColor.paper)
    }

    /// 纸本输入位：小号组标字 + 无边框输入 + 一条细线（与 iOS 站点编辑器同款）
    private func editorField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(PaperFont.cn(11))
                .foregroundStyle(PaperColor.paperInkSub)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(PaperFont.cn(14))
                .foregroundStyle(PaperColor.paperInk)
                .autocorrectionDisabled()
            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)
        }
    }

    private var canCommitLink: Bool {
        !editingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !Self.normalizedURL(editingURL).isEmpty
    }

    /// 完成编辑：清洗输入后写回列表并落盘（与 iOS commitDraft 同规则）
    private func commitLink() {
        let name = editingName.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = Self.normalizedURL(editingURL)
        guard !name.isEmpty, !url.isEmpty else { return }
        if let editingLink, let index = quickLinks.firstIndex(where: { $0.id == editingLink.id }) {
            quickLinks[index].name = name
            quickLinks[index].url = url
        } else {
            quickLinks.append(MacQuickLink(name: name, url: url))
        }
        saveQuickLinks()
        refreshEffectiveDefault()
        print("MAC_DBG [Settings] commitLink name=\(name) url=\(url) total=\(quickLinks.count)")
        showsLinkEditor = false
    }

    private func deleteEditingLink() {
        guard let editingLink else { return }
        quickLinks.removeAll { $0.id == editingLink.id }
        saveQuickLinks()
        refreshEffectiveDefault()
        print("MAC_DBG [Settings] deleteLink \(editingLink.name) total=\(quickLinks.count)")
        showsLinkEditor = false
    }

    /// 补全协议：与 iOS SettingsViewModel.normalizedURL 同规则，存下来的是可直接加载的完整地址
    private static func normalizedURL(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        return text.lowercased().hasPrefix("http") ? text : "https://" + text
    }

    // MARK: - 浮层通用头（标题左 / 关闭叉右）

    private func pickerHeader(_ title: String, onClose: @escaping () -> Void) -> some View {
        HStack {
            Text(title)
                .font(PaperFont.serif(15))
                .foregroundStyle(PaperColor.paperInk)
            Spacer()
            Button(action: onClose) {
                PaperCloseShape()
                    .stroke(PaperColor.paperIcon, lineWidth: 1.4)
                    .frame(width: 13, height: 13)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
    }

    // MARK: - 保留期选择

    private var retentionPicker: some View {
        VStack(alignment: .leading, spacing: 0) {
            pickerHeader("未播放视频保留期") { showsRetentionPicker = false }

            Rectangle().fill(PaperColor.paperHairline).frame(height: 0.5)

            VStack(spacing: 0) {
                ForEach(Self.retentionOptions, id: \.self) { days in
                    Button {
                        retentionDays = days
                        DownloadPreferences.retentionDays = days
                        showsRetentionPicker = false
                        print("MAC_DBG [Settings] retentionDays=\(days)")
                    } label: {
                        HStack {
                            Text(label(for: days))
                                .font(PaperFont.cn(13))
                                .foregroundStyle(PaperColor.paperInk)
                            Spacer()
                            if days == retentionDays {
                                PaperCheckShape()
                                    .stroke(PaperColor.paperCinnabar, lineWidth: 1.4)
                                    .frame(width: 12, height: 12)
                            }
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 6)

            Spacer(minLength: 0)
        }
        .background(PaperColor.paper)
    }

    private func label(for days: Int) -> String {
        days == 0 ? "关闭" : "\(days) 天"
    }

    private var retentionLabel: String {
        label(for: retentionDays)
    }

    private var versionString: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    /// 恢复出厂：设置页所有可见项一起回默认值（与 iOS restoreDefaults 同口径，
    /// 只重置一部分会让「恢复默认」名不副实）。默认：外观=跟随系统、启动=浏览、
    /// 剧集页=原生、保留期=15 天、快捷站点=内置列表。
    // MARK: - 下载目录

    /// 用户选的目录（没选过就是默认目录）
    private var downloadsDirPath: String {
        downloadsDirStatus.configured?.path ?? SDDownloadEngine.defaultDownloadsDir().path
    }

    /// 默认目录的短路径（回落提示用）
    private var defaultDirDisplay: String { shortPath(SDDownEngineDefaultDir.path) }

    private enum SDDownEngineDefaultDir {
        static var path: String { SDDownloadEngine.defaultDownloadsDir().path }
    }

    private func shortPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let shown = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
        return shown.count > 44 ? "…" + String(shown.suffix(43)) : shown
    }

    /// 长路径显示：中间截断，头尾都看得见（`~/Downloads/tx` 这类）
    private var downloadsDirDisplay: String { shortPath(downloadsDirPath) }

    /// 选目录：NSOpenPanel 只能选文件夹，且限用户主目录内（与 Python 版安全检查同口径）
    private func chooseDownloadsDir() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.message = "选择下载保存的位置（需在用户主目录内）"
        panel.directoryURL = URL(fileURLWithPath: downloadsDirPath, isDirectory: true)
        let response = panel.runModal()
        guard response == .OK, let url = panel.url else {
            print("MAC_DBG [Settings] 选择下载目录 取消/未选 response=\(response.rawValue)")
            return
        }
        applyDownloadsDir(url)
    }

    private func applyDownloadsDir(_ url: URL?) {
        if let error = SDDownloadEngine.setCustomDownloadsDir(url) {
            downloadDirNote = "没改成：" + error
            print("MAC_DBG [Settings] 下载目录 未生效 reason=\(error)")
            return
        }
        downloadsDirStatus = SDDownloadEngine.downloadsDirStatus()
        downloadDirNote = url == nil ? "已恢复默认位置：\(downloadsDirDisplay)" : "已改为：\(downloadsDirDisplay)"
        print("MAC_DBG [Settings] 下载目录 生效 path=\(downloadsDirPath) status=\(downloadsDirStatus.isFallback ? "回落" : "正常")")
        MacDownloadCovers.backfillMissingCovers()
    }

    /// 清空缓存：封面文件 + 网页缓存，清完刷新占用并给一行提示
    private func performClearCache() {
        print("MAC_DBG [Settings] 清空缓存 开始 cover=\(coverCacheSummary)")
        MacCacheCleaner.clear { report in
            coverCacheSummary = MacCacheCleaner.coverSummary()
            let size = MacCacheCleaner.sizeText(report.coverBytes)
            cacheClearedNote = "已清理 \(report.coverCount) 张封面（\(size)）与网页缓存。"
            print("MAC_DBG [Settings] 清空缓存 完成 covers=\(report.coverCount) bytes=\(report.coverBytes) 现在=\(coverCacheSummary)")
        }
    }

    private func performRestoreDefaults() {
        let appearanceStore = MacAppearanceStore()
        appearanceStore.mode = .system
        appearanceStore.apply()
        appearanceMode = .system

        MacLaunchTab.current = .browse
        launchTab = .browse

        MacDramaRoutePreferences.useWebDramaPage = false
        useWebDramaPage = false

        let linkStore = MacQuickLinkStore()
        linkStore.resetDefaults()
        quickLinks = MacQuickLinkStore.defaultLinks
        refreshEffectiveDefault()

        DownloadPreferences.retentionDays = 15
        DownloadPreferences.cleanMP4 = false
        cleanMP4 = false
        retentionDays = 15

        print("MAC_DBG [Settings] restoreDefaults → appearance=跟随系统 launch=浏览 webDrama=false retention=15 links=\(quickLinks.count)")
    }
}
