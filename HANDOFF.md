# HANDOFF.md — 交接文档

> 给接手的 AI 编码代理：**先读 `AGENTS.md`**（硬性禁止 + 架构/日志/网络/并发约定，最高优先级）。本文只讲「做到哪了 / 还剩什么 / 怎么验」。**实现细节与防回归约束在 AGENTS 与代码注释里，完整过程在 git 历史**，本文不重复每个 build 日志。
> 
> 最后更新：2026-11-21 · 全屏播放器 UI/手势对齐咪咕 + 音量手势设置与下载保留期配置已完成代码、待真机验证（见 §2 最新条）· 剧集页本剧下载管理 + 播放器「更多」自定义 popup + 竖屏播放页修订已完成代码、待真机验证 · 文档已按代码全量校准（2026-11-21）· 此前 30 个验证点 82 处已全部销账（用户逐一确认通过）· `feat/drama-page-paper` 已合并至 `main`，后续修复直接在 `main` 上提交 · 基准提交见 `git log -1`

## 1. 项目一览

智能 m3u8 视频下载器，跨平台多形态（CLI / 站点全自动 CLI `video_auto.py` / Streamlit GUI / Mac App / iOS App）。**近期全部工作聚焦 iOS**（`iOS/SmartDownloader/`，Xcode 26 folder-sync 工程，新 Swift 文件放入目录即自动编译）。用户只要求维护 iOS，勿主动改 Python 侧；例外：2026-11-14 用户点名把 iOS 下载逻辑同步到 Python CLI（已完成，见 §2 同名行），Python 下载核心自此与 iOS 同源。

iOS App：WKWebView 嗅探 + Swift 下载核心 + SQLite 剧集缓存 + 本地 HLS 离线播放。核心页面：浏览（WKWebView，`MainTab.browser`）、下载（`MainTab.downloads`）、我的（`MainTab.settings` 承载 `ProfileView`，设置页为其二级页）、沉浸式播放页（抖音式上下滑切集，fullScreenCover）。

## 2. 功能状态

### 已实现并真机验证（2026-11-16 用户逐点确认通过；逐条目排查链历史见 `docs/handoff/archive-2026-11.md`）

- **全局底座**：GCD 并发体系（代际令牌 / 后台化管线 / 主线程卡顿探针）· ZStack 保活容器 + 自定义 tab bar · 诊断日志体系（PLAYER_DBG 全链路）· 触觉 6 点位（AppHaptics 单一入口）· tab 切换卡顿已根治
- **浏览域**：WKWebView 嗅探 → 原生剧集页 · 快捷站点三态默认逻辑 · 「打开 Web 剧集页」开关 · 年龄门自动点击（当天不重复）· 广告清理 + 滚动锁解锁 · 滚动收起联动 · 滑动网页收键盘
- **下载域**：队列 / 6 并发切片 / IP 直连降级 · 同集去重三源收口 · 磁盘占用统计 + 容量排序 · 纸本视觉（自绘分段/行/编辑条）
- **剧集详情页**：纸本视觉 + 顶栏滚过海报双态 + 状态栏字色 · 下拉刷新三态（封面中心放大 / 失败不演「已更新」）· SWR 编排（缓存秒出 + 静默对账）· 封面证据链（主封面 / 推荐封面 / 本地缓存 / 错配根治）· 选集面板集号补全 1…N · 接口失败可复制错误详情 · 简介展开终态
- **播放域**：竖屏流（分页切集 / 横滑相对 seek / 长按 2x / 点按暂停 / 清屏 / 边界提示 / 选集面板与下载打通）· 横屏全屏（容器自转 / 切集冻帧不黑闪 / 锁定三重锁 / 控制层）· 秒开三件套 · 后台回来自愈 · 播放/暂停图标单视图重绘
- **我的域**：四分类分页左右滑 · 海报网格（PosterGrid 三处共用）· 滑动返回不卡顿（后台装配 + 代际令牌）
- **数据**：SQLite 三表 + DramaDatabase 单入口迁移 · 播放进度 / 剧级收藏入库 · 续播位置正确 · 同集只有一条记录

- **审查修复 6 条**（2026-11-20 本轮）：
  ① `DownloadTask.isCancelled` 由裸 Bool 改 NSLock 包裹的读写属性（主线程删除 / 后台管线读，消除数据竞争）；
  ② `DramaAPI.fetchInfo` 把「广告集过滤后为空」按 `DramaError.emptyEpisodes` 失败处理，不再让批量检查把 `latest_sort` 写成 0、也不让 SWR 删掉本地集；
  ③ `DramaUpdateChecker` 删掉 10 秒时间戳防抖，改靠 `running` 在飞标志吸收冷启动双触发——每次回前台都真查；
  ④ `DownloadEngine.parseByteRange` 空值不再 `parts[0]` 越界（曾复现 SIGTRAP），`coretest --library` 加回归断言；
  ⑤ `HTTPConnectionHandler` 的 NWConnection 从 `DispatchQueue.global()` 改私有串行队列，回调不再并发碰 `buffer`/`fileHandle`/`isFinished`；
  ⑥ `DramaAPI.apiPost` 请求回调开头调 `finishTasksAndInvalidate()`，避免 ephemeral session 持有 delegate 到 App 退出。
- 验证：Release build + analyze 通过；`coretest --library`（含新增 PARSE 断言）与 `deduptest` 5/5 全通过；畸形 BYTERANGE 最小复现退出码 133 → 0。

### 已完成代码、待真机验证（2026-11-22：加载暖光褐斑 + 占位页下载入口）

- **修复「刚拉起还没画面时上方一块棕色」**：`CAGradientLayer` 的 `type = .radial` 用 `startPoint(0.5,0.5) → endPoint(1,0.5)` 会让 y 轴半径退化为 0，把 350×scale 的暖光画成一块实色褐斑（用户实报截图）。改成 `endPoint(1,1)` 后恢复柔和径向光圈；三机型（17 Pro / SE3 / Max）加载态截图确认无硬边。
- **未下载集增加「下载本集」入口**：竖屏占位页在「该集尚未下载」下加胶囊按钮——可下载 →「下载本集」、失败 →「重新下载」、已入队/下载中 →「正在下载 N%」、站点未开放 → 不显示。判据与选集面板同源（`episodeItems`），点按走 `PlayerFeedViewModel.requestDownload(sort:source:)`（面板与占位页共用，后者额外弹 toast）。
- **下载完成自动接播放**：`refreshEpisodePanel` 检出当前集 `unavailable → available` 后 `schedulePageSettle`，不用用户再滑一下；卡片刷新靠新增 `downloadKey` 参与变化检测。
- **验证**：模拟器删掉样张第 02 集 + `-playerStart 2` 定帧，17 Pro / SE3 / Max 三档占位页按钮与文案正常、无裁切；Debug/Release + Analyze 通过。真机待验：点「下载本集」→ 入队 → 进度 → 下完自动开播。

### 已完成代码、待真机验证（2026-11-22：占位页下载入口 + 加载暖光修正）

- **未下载集给可点入口**（用户要求「能拉取到可下载资源就应增加点击下载的 UI」）：占位页按 `PortraitDownloadState` 四态渲染——可下载「下载本集」、失败「重新下载」、下载中「正在下载 42% / 完成后自动开始播放」、站点未开放不给按钮。点按走与选集面板同一个 `requestDownload(sort:source:)`，卡片不碰下载管线；下载完成后当前页自动接播（`schedulePageSettle` + `sort == currentSort` 守卫）。
- **加载态「顶部棕色块」修正**：根因是暖光层两处误差——① `CAGradientLayer` 径向渐变的 start/end 点在 y 轴相同 → 椭圆 y 半径退化为 0，渲染成实色褐斑；改正为 (0.5,0.5)→(1,1)。② 圆心曾被放到 22.5% 屏高（SwiftUI 版暖光 frame 是「高 45% 屏高且居中」，圆心应在 50% 屏高）。两处修完，加载/占位态是居中的柔和暖光，顶部不再有实色块。
- **调试**：`-playerDownloadState available|retry|downloading|unavailable`（配合 `-playerPreview -playerStart <未下载集>`）。
- **验证**：四态截图 + SE/17 Pro 两档均正常；Debug/Release + Analyze 通过。

### 已完成代码、待真机验证（2026-11-21：竖屏卡片 UIKit 化）

- **竖屏播放卡片整张换成 UIKit**：`player/PortraitPlayerCardView.swift`（卡片 + `PortraitCardModel` + `GradientView` + 简介展开控件）+ `player/PortraitCardGlyphs.swift`（图标）；原 `player/DramaPlayerView.swift` 删除，VM/Service/全屏侧零改动。
- **布局按用户要求用 Auto Layout**：390×840 画布内所有节点走 `pin(_:x:y:w:h:)`（设计坐标 → leading/top/width/height 约束），画布整体 `CGAffineTransform` 按 `min(w/390, h/840)` contain；随屏高/状态变的东西（压暗高度、暖光直径、全屏入口位置、进度填充/圆点/气泡 centerX）只改约束常量，无裸 frame。文本不写死高度（UILabel 垂直居中会让正文低 2pt，实测过）。
- **手势等价迁移**：点按暂停 / 长按 2x（0.30s / 44pt）挂卡片；`shouldReceive` 遇 `UIControl` 拒收 = SwiftUI「Button 优先」的等价物；连续手势仍在分页容器。
- **刷新**：订阅共享 VM `objectWillChange` 合并到下一拍刷新；快照（当前页/可播/toast）由容器 `update(model:)` 下发。缩略图沿用 `ScrubThumbnailService`（60ms 节流 + 1s 桶）。
- **色值/字体收口**：补 `DWUIColor.overlayChip / overlayActionScrim / textBody / textHint / video* / glow*` 镜像与 `DWFont.uiCN/uiEN/uiSerif`；原 `DramaPlayerView` 的两处裸 hex 提成 `overlayActionScrim` token。
- **验证**：与迁移前同参数截图逐元素比对（标题/简介/时间/轨道/胶囊/点赞收藏/全屏入口）**≤1px**；`snapshot3.sh` 三机型 × 播放页竖屏+全屏全 PASS 无裁切；Release 构建 + Analyze 通过；Debug 探针日志无 constraint 冲突。
- **真机待验**：点按暂停、长按 2x、点按钮不连带暂停、点选集/清屏/静音、拖动 seek 与翻页手感、进/出全屏。

### 已完成代码、待真机验证（2026-11-21：拖动预览缩略图）

- **竖屏 / 全屏拖动预览都加了缩略图**：时间气泡上方 120×68，底缘距气泡 4pt；竖屏与全屏共用 `ScrubThumbnailService`。
- **实现路线**：`AVAssetImageGenerator` 对本地 MPEG-TS HLS 不可用（独立进程 asset 都 load 失败），改用「静音第二只 AVPlayer + `AVPlayerItemVideoOutput`」暂停态 seek 取帧 → CIImage 缩到 240×135；缓存「片源 + 1s 桶」LRU 60 张，同桶多消费方按 key 广播；请求节流 60ms，失败静默回退纯气泡。
- **调试**：`-playerScrubPreview 0.42`（配 `-playerPreview`，全屏加 `-playerFullscreen -playerPinControls`）定帧验收。
- **验证**：模拟器截图已确认竖屏与全屏缩略图都在气泡上方正确出现；Debug/Release + Analyze 通过。

### 已完成代码、待真机验证（2026-11-21：深浅模式）

- **入口**：`AppearanceStore.mode`（跟随系统 / 浅色 / 深色，`Settings.appearance`）→ App 根 `preferredColorScheme`；设置页新增「显示 → 外观」，用统一 `HalfSheet` 选择。
- **token**：纸本 20 个颜色改为 `dwDynamic(light:dark:)` 成对（纸底 #14171A、墨字 #EDEAE2、朱砂 #C46F5D、金 #D3A64B、胶囊 #1E2224/#2A2E30、细线 #262A2B…），墨本轨与播放页不变。
- **剧集页**：保留 `preferredColorScheme(statusBarScheme)` 控状态栏，同时把内容环境 `.environment(\.colorScheme, appColorScheme)` 钉回 App 取值，避免浅色下滚到海报顶部纸面变深。
- **启动**：`LaunchBackground` 补 dark 外观；`LaunchSplashView` 的一笔墨改模板着色（`paperInk`），深色下翻纸白。
- **我的页顶栏月亮按钮接上**：原来是空实现的占位；现在浅色显示月亮、深色显示太阳，点一下在浅/深之间切换（退出「跟随系统」，三档选择仍在设置页）。
- **验证**：Debug/Release + Analyze 通过；模拟器深色下截了 下载空态 / 设置（含外观半屏）/ 剧集页，浅色回归截了设置页。

### 已完成代码、待真机验证（2026-11-21：设置返回 / 半屏统一 / 下载空态 / 剧集骨架屏）

- **设置页右滑返回**：新增与剧集页同款 `edgeBackGesture`（30pt 内起手、横向主导、过 80pt 或预测 180pt 才退，跟手位移 ≤160），不再依赖 `swipeBackEnabled`（隐藏导航栏时系统手势不可靠）。
- **设置页半屏统一**：启动进入与「未播放视频保留期」都改为 `HalfSheet` + `SettingsChoiceSheet`（标题左 / 关闭 X 右 / 纸底 / r20 / 52 行高 / 朱砂勾）；保留期不再用 `confirmationDialog`。三处 sheet 分挂三棵子树（编辑器-主视图、启动-导航栏、保留期-ScrollView）。
- **下载页无任务不显示「下载中 0」**：两个分段始终保留，空任务时也能落在「下载中」空页；分段文案为空时只写「下载中」（不拼 0）。
- **下载空态矢量图标**：新增 `PaperEmptyDownloadShape`（托盘 + 下箭头，1.4pt 线稿），`paperEmpty` 统一「图标 → 标题 → 提示」。
- **剧集页首次加载骨架屏**：`DramaDetailSkeleton` 按区块顺序摆 `paperChipSel` 块（海报/剧名/标签/简介/选集标题/6 列选集格/主按钮），1.0↔0.72 呼吸；新增定帧参数 `-dramaSkeletonPreview`。
- **骨架屏收尾按头部就绪判断**（2026-11-21 用户实报「骨架屏消失太早，只有选集出现」）：详情接口回来后不再立刻撤骨架——`holdLoadingForFirstPaint` 保持骨架，等 `harvestIfNeeded` 采集回调（封面/简介/推荐落库后）再 `finishFirstPaint`，最多 5s 超时。缓存命中且封面/简介都齐的路径仍然秒出。日志：`firstPaint HOLD / DONE / TIMEOUT`。
- **验证**：Debug/Release 构建 + Analyze 通过；模拟器截图已看：启动选择半屏、保留期半屏、下载空态（含矢量图标、无分段头）、剧集骨架屏。真机需复核设置页左缘返回手感。

### 已完成代码、待真机验证（2026-11-21：popup 箭头 + 纸本材质 + 进度条基准修正）

- **进度条基准改为「播放器视图底边」**：`DramaPlayerView.playerSurfaceBottomY` = 画布 770，`progressTrackBottomY` = 766（轨道 764…766、8pt 当前点 761…769，完整落在画面区内）。横屏片源在竖屏里 letterbox 时**不再**按画面底边算（此前会悬在屏幕中部）；完整进度条 / 时间 label / 预览气泡 / 清屏 2pt 细线全部改用新基准，模拟器截图已复核。
- **popup 加箭头**：`AnchoredMenuBubbleShape`（圆角矩形 + 14×7 顶部箭头，填充与描边同一条 Path）+ `AnchoredMenuArrow(tipX:)`；竖屏「更多」、下载页「排序」、全屏「更多」三处都已指到触发按钮。箭头高度计入总高，卡片本体位置不变。
- **纸本 popup 材质**：背景不透明 `paper`、描边 0.5 `paperRule`、圆角 8（与海报卡同值）、阴影 `paperInk@0.10 / r3 / y1.5`（替换原来 r14 的漂浮大阴影）、图标 14pt `.light`、选中勾改 `PaperCheckShape` 1.3pt 线稿。墨本（播放器）popup 维持 r14 + 深底 + 强阴影，两套不串。
- **popup 方位与图标**（2026-11-21 用户追加）：全屏「更多」的 popup 改到按钮**左侧**（右缘箭头，卡片右缘压进 44pt 命中框 3pt，尖点距可见「⋮」约 4.5pt）；竖屏「清屏模式 / 退出清屏」行图标换成与右下角清屏按钮同源的 `OverlayCleanScreenGlyph`（全屏 UIKit 侧用同一套 24 单位坐标画 UIImage）。
- **竖屏顶栏倍速文案不刷新修复**（2026-11-21 用户实报）：`PlayerFeedView` 只观察 `vm`，倍速在 `vm.playback` 上 → 面板/全屏抽屉改完倍速后顶栏仍显示「倍速」。新增 `TopBarRateTitle` 单独 `@ObservedObject` 观察 playback，只包那一个 Text；新增 `-playerRate 1.5` 样张参数（启动 2s 后切档）复现与验收，截图确认由「倍速」变「1.5×」。
- **验证**：Debug/Release 构建通过、Analyze 通过；下载页排序、竖屏更多、全屏更多、清屏细线、倍速文案五张模拟器截图已检查（箭头对齐、无折角、无浮层玻璃感；全屏箭头尖端已对准「⋮」中线）。真机只需复核手感与观感。

### 已完成代码、待真机验证（2026-11-21：滑动与 2x 冲突修复）

真机日志（用户提供，竖屏第 9 集段）定位到三处，已改：

- **长按 2x 判定 0.15s → 0.30s**（竖屏 `DramaPlayerView` + 全屏 `PlayerFullscreenController` 两处同值）：日志 `LONGPRESS began → LONGPRESS ended → seekPan began` 相邻，即「起手前顿一下」的横滑先起 2x、再被 44pt 打断，听感是滑一下先闪倍速。
- **竖向滑动不再被 seekPan 吞掉**：`seekPan` 起手禁系统分页 pan 后转纵向，方向过滤把它丢弃，整次触摸既不 seek 也不翻页（日志 `scrubCommit SKIP noPreview` + `willEndDragging vY=0.00 delta=0`）。① `shouldBegin` 收紧到 `|dx|>8 && |dx|>|dy|*1.6`；② `didSeekPan(.ended)` 在「从未进入横向分支」时按 28% 页高 / 600pt/s 走 `turnPageByFallbackIfNeeded` 手动翻页，越末页走 `onPullBeyondEnd()`。
- **左缘返回守卫改用触摸起点**（`location - translation`）：原来用 `.began` 位置，起点在 30pt 返回区内的手势漏判，返回时进度气泡闪一下（日志 `seekPan began x=36/34` → `scrubCancel interrupted`）。
- **日志**：`seekPan began` 改打起点坐标；每次手势重置 `lastLoggedSeek`（此前跨手势共用，中间 dx 被节流吞掉）。
- **验证**：Debug 构建 + Analyze 通过；手势类改动模拟器无法验证（合成事件进不了 App），需真机复测：顿一下再横滑不闪 2x、竖滑必翻页、左缘返回不出气泡。

### 已完成代码、待真机验证（2026-11-21：竖屏播放页 / 更新提示修订）

- **全屏长按 2x 提示**：`PlayerFullscreenControlsView.fastForwardPill`（黑 0.55 胶囊 + 金字）随 `isFastForwarding` 显隐，与竖屏 `fastForwardCapsule` 同语义。
- **竖屏简介**：剧名下方改为真实简介（`episode.caption`），默认 2 行、超出可展开到 4 行；删除「从第 1 集开始看」「热评」样张文案。
- **清屏按钮**：新增 `OverlayCleanScreenGlyph`，未清屏两枚箭头相对（向内）、清屏中朝外；不再只靠变金。
- **清屏进度**：清屏隐藏完整 HUD（无时间 label/圆点），改 2pt 细线，复用横屏 `miniProgressTrack` 口径；完整进度条/细线底边贴 `videoDisplayBottomY`（横屏片源 fit 后真实画面底边，竖屏 fill 为 770），不再写死 751/731。
- **翻页门槛**：`scrollViewWillEndDragging` 位移阈值 15%→28%、速度 0.3→0.6，轻拖/手抖回弹。
- **更新提示**：海报卡描边朱砂红→`paperGold` 金；剧集格（主屏 + 管理网格）左上角加金底「新」；进剧集页/刷新不再自动抬 baseline，只有实际播放更新集或点收藏才抬（`DramaUpdateStore.acknowledgeIfTracked` 只更新已有状态行）。
- **验证**：Debug/Release 构建通过、Analyze 通过；竖屏简介、清屏细线（贴画面底边）、全屏 2x 胶囊、金「新」角标截图已检查；真机需验证简介展开、清屏按钮、翻页手感与播放后金边消失。

### 已完成代码、待真机验证（2026-11-20：更新红边 + 旧集自动清理）

- **收藏更新提示**：`PosterCardModel.showsUpdateBorder` 替换 `showsUpdateDot`，整卡描边从 0.5pt `paperRule` 换成 1.5pt `paperGold` 金细边（2026-11-21 用户反馈朱砂红不明显后由红改金）；封面角红点移除。
- **启动清理旧集**：新增 `Downloads/StaleDownloadService.swift`，后台扫描「超过设置保留期 + 从未播放（无进度、未点赞/收藏）」的已下载集（默认 15 天，可在设置调整或关闭）；主线程由 `DownloadManager.removeStaleDownloads` 调既有 `deleteTasks(ids:)` 一次删文件 / 任务 / 行为数据。样张参数（`-dramaPreview` / `-playerPreview` / `-downloadsSeries`）跳过。冒烟：20 天未播集候选 1，落一次播放进度后候选 0。

### 已完成代码、待真机验证（2026-11-21：播放器无声修复）

- **音频会话**：`PlaybackPlayerService.activateAudioSession(reason:)` 在装载实际集时设置并激活 `AVAudioSession.Category.playback` + `.moviePlayback`；解决此前未配置会话、沿用系统默认类别时静音拨片可能令视频无声的问题。`teardown()` 用 `.notifyOthersOnDeactivation` 释放会话并让其他音频恢复。
- **诊断日志**：`PLAYER_DBG [Service] audioSession ACTIVE` 记录原因 / category / mode / 系统输出音量；失败会打 `[CHECK] audioSession ACTIVATE FAIL`。
- 验证：iOS Simulator Debug 构建通过；模拟器不能代表 iPhone 静音拨片、扬声器/蓝牙路由与硬件输出，需真机确认。App 自身静音偏好仍独立有效（喇叭带斜杠时仍会静音）。

### 已完成代码、待真机验证（2026-11-21：播放器「更多」自定义 popup）

- **开源调研**：对比 aheze/Popovers、qusc/SwiftUI-Popover、exyte/AnchoredPopup、DYPopoverView、Sheeeeeeeeet、ChidoriMenu；均能实现，但项目零第三方依赖，且横屏菜单要挂进旋转容器，最终自写。
- **竖屏**：`PlayerFeedView.moreButton` 从系统 `Menu` 改为普通 Button + `PlayerMoreMenu` overlay；卡片锚在三点下方，点空白关闭，项为从头播放/清屏/静音。
- **横屏**：`PlayerFullscreenController.presentMoreMenu` 从 `UIAlertController` 改为 `PlayerMoreMenuView`（UIKit Auto Layout + UIStackView），挂在全屏控制层内随容器旋转；项为下一集/清屏/静音。**先 addSubview 再 install**，否则跨 source 约束无共同祖先会崩（首轮截图实证并已修）；teardown/退出会收掉菜单。
- **共享样式**：`AnchoredMenuMetrics` + `AnchoredMenuTheme.playerInk`（SwiftUI）/ `PlayerMoreMenuStyle`（UIKit，几何同源）；下载页「已下载」排序也改用 `AnchoredMenu(theme:.paper)`，去掉系统 Menu/Picker，当前项打朱砂勾。
- **调试**：新增 `-playerMoreMenu`（竖屏；配合 `-playerFullscreen` 验横屏）与 `-downloadsSortMenu`（下载页已下载分段直接打开排序弹层）。
- **验证**：Debug/Release 构建通过、Analyze 通过；竖屏 popup 截图（锚在三点下方）、横屏 popup 截图（旋转后卡片/文案方向正确）、下载页排序弹层截图（纸本主题、当前项朱砂勾）通过；实体机点按项、点外关闭、旋转中开菜单仍待回归。

### 已完成代码、待真机验证（2026-11-21：剧集页本剧下载管理）

- **点击语义**：点「下载中/排队中」只提示，不再直接取消任务；取消改为长按菜单 → 确认。已下载点格子播放、长按可删本集；失败点格子直接重试（重取新鲜直链，不复用旧签名 URL）；未下载仍直点入队。
- **失败常驻**：选集区 hint 位在失败时显示「第X集失败：原因 + 重试」；多集显示「N 集失败 · 第X集：原因 + 查看」，打开管理面板并预选失败集。已下载集上的失败重下不报失败条。
- **管理面板**：选集行「管理」打开 `DramaEpisodeManagerSheet`（系统半屏 sheet，默认 medium、可拖到 large；全剧集 **6 列网格** 勾选，与内联 `selected` 分开的 `managedSelection`）；批量下载/删除/重试/取消按所选内容启用，失败集只进重试、不同时进下载；删除/取消均弹 alert 确认。标题区有摘要与「删除本剧已下载」。
- **状态区分**：管理网格与剧集页共用 `PaperEpisodeCell`：已下载淡朱砂底+墨三角、下载中进度环+42/100、失败朱砂叹号、未开放更淡无箭头、多选朱砂描边+右上勾；失败原因走「查看原因」弹窗，不再占列表行。关闭 X 32pt 框（12.8pt 可见）。
- **半屏组件统一**：新增 `Components/HalfSheet.swift`（`HalfSheet` 容器 + `.halfSheet` 修饰器），选集/倍速/剧集管理共用；**标题左、关闭右**，统一系统 sheet + 下拉把手 + r20 + 主题背景；关闭 X 全部 32pt 框。
- **失败角标换设计**：剧集页选集区不再画整圈红边（用户反馈「边缘红色很奇怪」），改成右下角朱砂叹号角标；选中失败格反相成纸白底 + 朱砂叹号。
- **竖屏返回 icon**：13×13 → 18×18，命中区仍 44。
- **竖屏面板统一**：竖屏选集与倍速从自绘 `BottomSheet` 改为系统 `.sheet`（选集 `[.medium,.large]`、倍速 `.height(340)`，均带下拉把手 + r20 + 主题色背景），与管理面板的弹出方式/动画一致；自绘 `BottomSheet` 已删除。
- **摘要与删除入口**：无失败时 hint 位显示「共 N 集 · 状态 · 已下载 X · 下载中 Y · 失败 Z」，右侧「删除」删除本剧全部已下载（确认）。
- **删除链路**：统一走 `DownloadManager.deleteDownloadedEpisodes(seriesName:sorts:)`——会话任务走 `deleteTasks`，历史库/无任务目录按 sanitize 后的剧名 + 集号兜底，最后 `pruneEmptySeriesDirectory` 清空剧目录壳；VM/View 不碰 FileManager。
- **为什么用 alert**：iOS 26 的 `confirmationDialog` 在该页面上下文只渲染了破坏性按钮、没露出「取消」；删除/取消确认改 `.alert`，两个按钮都可见。
- **验证**：Debug/Release 构建通过、Analyze 通过；iPhone 17 Pro 管理面板默认半屏 + large、6 列网格（30 集在 large 一屏看完）、多选勾/进度环/失败叹号、统一标题/关闭 X 均已截图；竖屏选集与倍速（同一 `HalfSheet`、半屏/340 高、r20、下拉把手、标题左/关闭右）已截图；SE3 / 17 Pro Max 管理面板半屏此前已过三机型检查。模拟器预置 `第02集/第08集` 目录跑 `-dramaAutoDeletePreview`，文件与剧目录均被删除（空壳清理也过）；点按/长按/真实失败重试仍需真机回归。
- **调试参数**：`-dramaFailurePreview` / `-dramaManagerPreview` / `-dramaManagerFocusFailures` / `-dramaManagerSelectPreview` / `-dramaManagerLargePreview` / `-dramaDeleteConfirmPreview` / `-dramaCancelConfirmPreview` / `-dramaAutoDeletePreview`（表见 AGENTS）。

### 已完成（2026-11-21：文档按代码校准）

- **口径**：以源码为唯一事实源，逐条核对 `AGENTS.md`、`HANDOFF.md`、`README.md`、`iOS/README.md`、`docs/agents/*`、`docs/database-design.html`、`docs/ios-player-comparison.html`、`specs/播放器旋转方案调研.md` 与 `docs/design/*` 的叙述；文档与代码不一致处一律改文档，未改业务行为（仅 `iOS/project.yml` 补 `SWIFT_STRICT_CONCURRENCY: minimal` 与工程保持一致，并新增 `iOS/smoke/DramaCoverCacheStub.swift` 作为 macOS 冒烟桩）。
- **主要修正**：运行形态 4→5；`designFrame` 行号与调用数；tab 数量（3 个，设置是「我的」二级页）与图标（`safari`/`arrow.down.circle`/`person`）；全屏控制层组成（底栏含点赞/收藏/倍速/清晰度/选集）与亮度钮已无「一键最亮」；全屏自动收起 5s、0.3s 四边位移、2pt 细进度线、空白单击只切显隐；手势 `maximumDistance` 44pt；「我的」筛选口径改名「已下完」；数据库 schema v4 + `drama_update_state` + WAL；冒烟依赖清单（`SMOKE_DEPS` + `DramaCoverCacheStub`）；`iOS/README` 剧集页/下载页使用方式按当前 UI 重写；修正 docs 中不存在的符号（`completedCellSpacing` / `introCollapsedHeight` / `downloadEpisodeFolders`）；`iOS-REVIEW` 标注为历史快照并列出已修/未修 P1。
- **验证**：`deduptest` 按文档命令编译并运行，5 组断言全 PASS；本次仅文档与工程配置，未改业务代码。

### 已完成代码、待真机验证（2026-11-21：全屏播放器 UI/手势 + 设置配置）

- **全屏控件**：顶栏/底栏/左栏/右栏按各自屏幕边缘位移显隐，0.3s easeInOut；空白区单击在显/隐间切换，不再改变播放状态（播放/暂停只由播放按钮负责）；呼出 5s 自动收起；未锁定收起态保留 2pt 细进度线，锁定态仍只显示解锁钮。
- **亮度/音量竖滑**：按 Migu velocity 增量（亮度 `/8000`、音量 `/10000`），竖直方向 20pt 死区；按起手左右侧锁定；竖滑时顶栏 alpha=0.4。横向 seek 保持原 6pt 轴锁与松手 seek。
- **全屏布局改 Auto Layout**：`PlayerFullscreenControlsView` 的 UIView 尺寸/位置由 `NSLayoutConstraint` 约束负责，设计画布几何只提供约束常量；边缘显隐仍用 0.3s transform 动画，不再在动画中的子视图上手写 `frame`。`PlayerFullscreenController` 的控制层根视图也改为四边约束铺满容器。
- **设置**：新增「全屏手势调节音量」开关，默认关闭；新增「未播放视频保留期」15/30/60/90 天及关闭选项。恢复默认会重置音量手势为关、保留期为 15 天。
- **底栏整排收起修正**：点赞/收藏/倍速/清晰度/选集此前被分到左右栏组，会横着滑走；现与进度条、时间、播放键统一归入底栏组，一起向下收起。左右组只保留亮度/锁定/音量。
- **亮度浮层省略号修复**：亮度/音量数字从 `9%` 变 `10%` / `99%` 变 `100%` 时，胶囊宽度此前只在全屏 layout 时重算，新文本会按旧宽度被 UILabel 截成「…」。现改为 `showAdjustFeedback` 每次改字即时调用 `layoutAdjustPill` 重算宽度，并关闭尾部省略。
- **验证**：Debug build 通过；PlayerPreferences/DownloadRetentionPreferences 最小测试确认默认 `false / 15` 且持久化读写通过；设置页 iPhone SE / 17 Pro / 17 Pro Max 三机型快照通过；iPhone 17 Pro Simulator 播放器样张可见态/收起态已检查，无 Auto Layout unsatisfiable 警告（播放器画面朝向受 App 锁竖屏与 simulator 姿态限制，需实体横向握持回归）；全屏音量需在设置打开后才响应。实体机手势仍待验证。

### 文档产出（2026-11-20）

- `docs/ios-player-comparison.html`：咪咕视频短视频播放器（`Pods/MGSquare` + `MGPublicUI` 分页 + `MGPlayerSDK` 头文件）与本项目 `player/` 的只读对比，覆盖架构/分页/播放器持有/手势/全屏/清晰度/数据/日志/取舍，并附逐条源码行号索引；第 13 章含 UI 显隐与手势时序，以及差异是否值得改的逐项判断。分页容器、预加载条数与去重短路均回源码二次核对。报告本身只做事实对照；对应的播放器/设置改动见 §2「2026-11-21：全屏播放器 UI/手势 + 设置配置」。

### 已完成代码、待真机验证（2026-11-20：收藏更新提示）

- **收藏更新检查**（本轮）：
  - 数据：`DramaDatabase` v4 新增 `drama_update_state`（`baseline_sort` = 用户已确认集号、`latest_sort` = 线上集号、`checked_at` / `fail_count`）；红点 = `latest > baseline` 现算，不落列。逻辑在 `Drama/DramaUpdateStore.swift`（读写）+ `Drama/DramaUpdateChecker.swift`（编排）。
  - 时机：`App.swift` 冷启动 `onAppear` + `scenePhase == .active`，**每次进 App / 回前台都查**，靠 `running` 在飞标志吸收冷启动双触发，单轮最多 30 部、串行 + 200~500ms 抖动；单剧失败 6/24/72h 退避，连续两次连接层失败中止本轮；样张模式（`-dramaPreview` / `-playerPreview`）零网络。
  - 边界：**只查收藏**；**只读不写 `drama_cache`**（批量接口偶发半截集列表，走 `saveInfo` 会删掉本地已下载集）；已完结剧跳过（沿用追更口径）。
  - 「已读」（2026-11-21 修订）：进剧集页/刷新只读状态、**不再自动抬 baseline**；只有实际播放更新集或点收藏时才抬；取消收藏删状态行；`ProfileViewModel` 收藏分类批量读状态，`PosterCardModel.showsUpdateBorder` 画金色细边。
  - 验收锚点：`PLAYER_DBG [Update]` 全链路日志（round begin / request / success / failure / backoff / abort / round end / acknowledge）；金边出现、进页保留、播放更新集后才消失需真机（要真实站点收藏）。

### 已完成代码、待真机验证（2026-11-16 本批：审查第一批 + 手势 A 档）

- **审查第一批止血 6 条**（`cbf0a6a`）：DownloadEngine `ipDirectHosts`/`dnsCache` 收敛进 `sharedStateLock`（外部一律走 `ipDirectContains/Insert` + `dnsCacheGet/Set` 四入口；`preferWebKit` 保持裸 Bool 良性竞争）· DramaFavorites 三方法补 `defer close`（此前每次调用泄漏一个连接）· `seek(fraction:)` 删 `isSeekGestureActive` 置位行（两条 pan 路径 `.began` 已各自置位；菜单「从头播放」无手势在跑，置位即泄漏 → 点按暂停与长按 2x 静默失效）· 全屏倍速文案走 `DramaPlayerViewModel.rateText`（删本地 `trimmed`，`"0$"` 字面量替换 bug 曾在这份拷贝复活成「2.00×」）· `detailFetchedAt` prepare 失败分支删显式 close（defer 已关，双 close）· 旧 UserDefaults 搬迁改「写失败保留源键不置迁移标记、下次启动幂等重试」（`execWrite`/`writeLegacy` 返回 Bool，`@discardableResult`）
- **手势 A 档**（本轮，行业基线已核不推翻拍板）：
  - **拖动中不实时 seek，松手才 seek**：`.changed` 只挂 `scrubPreview(fraction:)`（@Published `scrubPreviewFraction/Text`，目标时间由 VM 算好下发）；`.ended` → `commitScrubThenEndGesture()`（performSeek 带完成回调、落稳后 `flush()`）；`.cancelled/.failed` → `cancelScrubThenEndGesture()`（丢弃不 seek）。HUD 停留时序铁律：commit 里 performSeek 先行、收尾最后（showScrubHud 会 cancel 已排的 800ms 停留任务，反序 = HUD 永不淡出）。
  - **目标时间气泡**：竖屏 DramaPlayerView 气泡 y712 钳 45…345 防出屏；全屏 previewBubble 悬轨道目标点上方。两侧填充/圆点渲染统一 `previewFraction ?? progress`。
  - **全屏竖滑 = 左亮度右音量**（此前全屏竖滑完全空手）：容器旋转 ±90° 后本地 x = 视频横轴 = 用户感知左右、本地 ty 主导即竖滑；`PanAxis` 首个 ≥6pt 主导方向锁轴全程不换，锁轴那一刻定左右边中途不换；竖滑 branch guard `!isFastForwarding`（2x 先起独占）。
  - **亮度/音量 Service `PlayerBrightnessVolume`**（VM 不 import UIKit）：音量走隐藏 `MPVolumeView` slider（挂全屏容器，随容器销毁下次重挂）；亮度 `window.screen.brightness`；亮度钮已按用户拍板去掉「一键最亮」action（`03b7cd9`），当前点击只续期控制层显示。指示浮层 `adjustPill`/`showAdjustFeedback` 不进控件数组（控件收起时也有反馈）。
  - 顺手清两个存量警告：SwipeBackSupport 的 `as? UINavigationController`（UIKit 动态挂载误报，`(view as AnyObject) as?` 跳板保持同一运行时判定）、EpisodeDrawerPanel 的 no-op `as?`（直接 `panel?.revealCurrent()`）。
  - 真机回归锚点（PLAYER_DBG）：`scrubPreview` / `scrubCommit` / `scrubCancel` / `fullscreen seekPan axis=` / `fullscreen adjust side=` / `volumeBridge attached` / `brightness →`；约定全文见 `docs/agents/conventions-player.md` 第 2/4 条。

### 已完成代码（2026-11-16 第二批：审查第二批 7 条，全量构建 0 error / 0 warning）

- **P1-④ 追更 SQL 下沉**（`27ce095`）：ProfileViewModel 删 `import SQLite3` 与裸 SQL（AGENTS 5/7），追更查询原样搬入 `DramaCache.chasingRows()`（含「最后一集已下载」子查询，返回 `ChasingRow`）；`DramaCache.rows(for:)` 一次连接批量读多部剧——历史/收藏/点赞三分类此前逐条 load（每条各开各关连接）、`coverURL` 兜底还会再 load 一遍整剧（双重读放大），现 `load` 的逐剧读取体抽成私有 `readEntry(db:site:dramaID:)`、`coverURL(site:dramaID:remote:)` 由调用方带入远端 URL。
- **P1-⑤ 删 preferredColorScheme**（`ec66f32`）：环境值会沿 `navigationDestination`/`fullScreenCover` 传进墨本轨播放页，旧注释「不影响其它页」与事实不符；纸本页色值全写死，无需锁。
- **P1-⑧ prune 合批改队列**（`c6b125b`）：旧 `pruneScheduled` 布尔在同 runloop 两个 done 时丢弃第二个的去重请求（AGENTS 24 窄窗口复现路径）；改 `pendingPrunes` 队列 + 排水循环，排水途中入队的新 done 同轮处理。
- **P1-⑨ playIfDone 下沉 VM**（`9b7211f`）：新增 `SeriesDetailViewModel`（与列表页 `handleTap` 同范式），done 守卫/失败重试/HLS 选型/集号解析全部出 View；View 只发意图 + 绑定两个出口。
- **P1-⑬ 「已下完」口径**（`9a0410e`）：「我的」筛选按审查选项 B 改名「已下完/未下完」（判定 = 最后一集已下载，命名即口径）；播放口径「已看完」（距片尾 5s）保留在下载页逐集显示，两个词各管各的。
- **P1-⑭ 去重冒烟固化**（`c18a245`）：`iOS/smoke/deduptest.swift`（@main 包装），5 断言全 PASS（同集双目录只列一条+选无后缀 / 列表落点==preferredEpisodeFolder 判读 / 重试摘旧+不夺走能播的 done / keeper done 落盘后只留一条 / 散装不去重）；分册验收段引用具体文件名与编译命令，`pruneSupersededAttempts`/`loadLibrary`/`preferredEpisodeFolder`/`registerEpisode` 改动后必须重跑。
- **P1-⑪ DWUIColor 镜像收口**（`46b9e8c`）：DesignTokens 新增 `DWUIColor`（每 token 镜像 DWColor 同名同值），`UIColor(hex:)` 解析器全库唯一（删全屏控制层私设拷贝）；30 处裸 hex 收口（Drawers 17 / ControlsView 8 / Controller 2 / LaunchSplash 1）+ 新 token `drawerDim`；**漂移实证修复**：全屏选集描边 `#A04D42` → `episodeCellStroke`（#A05142）。DramaPlayerView 2 处属用户文件暂缓（待用户拍板）。
- **三机型快照首跑**（`docs` 提交，2026-11-16）：新建 SE 3 代 iOS 26.5 模拟器「SE3-快照」（iOS 26.5 无预置 SE，`simctl create`），矩阵脚本固化 `iOS/smoke/snapshot3.sh`（样张源自动发现 + install 后灌样张——重装 App 换数据容器清样张的坑写在脚本头），5 态 × 3 机型 15 张全 PASS、零布局问题，明细见 §5 第 5 项。

### 已完成代码 + 已真机验证（2026-11-16 本批：手势回归修复 + 竖屏布局改版 + B 档，用户确认「问题这批全收尾」）
- **真机回归反馈四修**：① 横滑起步圆点先向左缩——`pendingSeekFraction` 在飞目标锁，performSeek 置锁、seek 完成回调清锁，`syncTime` 锁期间显示锁定目标（tick 旧 media time 不回落），load/stop 清防遗留（`26392e6`）；② 连续横滑误触 2x——长按识别前最大位移收紧 44pt（竖屏 SwiftUI `maximumDistance` + 全屏 `allowableMovement`；当年放开是为保「2x 期间漂移不断」，漂移超限后 pan .changed 不再被 2x 独占挡、自然转拖动 seek，旧痛点在新架构下闭环，两侧同改 `8da2bfe`）；③ 静音时右半屏竖滑不再响应音量手势（用户拍板：静音下调音量听不到、浮层刷新无意义，`3568533`）；④ 亮度按钮删「一键最亮」action（用户拍板：行业无此交互，亮度由左半屏竖滑承担；icon/按钮保留等用户接其它用途，`03b7cd9`）
- **竖屏画面与选集区上下排布**（`d4de1eb`）：surface 高度改「选集胶囊顶部（画布 y=770）+ 画布纵向居中偏移」，画面不再铺到屏幕底；分页滚动层背景 .clear → `DWColor.background` 垫墨带（全屏宽、翻页连续，DramaPlayerView 零改动）；公式抽纯函数 `surfaceHeight(width:height:)` 供悬浮条/按钮共用
- **全屏入口按钮**（B 档，`2a79899`/`7a9d2e8`/`bb7befa`/`e1cb401`）：横屏片源时画面正下方居中、距底边 ~7pt，icon+「点击全屏」文字胶囊（墨底 0.30 + 白 0.45 描边）；`OverlayFullscreenGlyph` 斜向双箭头与「画面适配」四角框拉开形态距离；清屏态保留（用户拍板）；点击走 `enterFullscreen` 现有链路；竖屏片源/全屏中不显示。**旋转全屏保留**（用户拍板：重力自动进出与按钮共存，OrientationTrigger 不退役）
- **左缘返回回退简单版**（`03b7cd9` 跟手初版 → `2a833a8`/`fc54e9b` 回退）：用户实评「播放器是从底部弹出来的，不是从右向左的」——横向跟手与呈现轴错位；恢复拖过 50pt 即退（系统下滑消失动画，方向正确）；**其他 NavigationStack 页面系统跟手不受影响**
- **竖屏顶栏抽离页面级悬浮条**（`5b755da`，用户拍板「滑来一个更新一个的 UI 不行」）：返回/标题/倍速/更多四件从卡片抽到 PlayerFeedView 画布坐标悬浮条，翻页钉顶不动、停稳换数据；倍速钮直置 showRatePanel（onRequestRatePanel 回调参数删除）；清屏常驻语义继承。**坑已修**：悬浮条 GeometryReader 漏挂 `.ignoresSafeArea()` → geo 781 vs 全屏 874、缩放 0.93 vs 1.031 → 边距/顶距偏大字变小（`48c2bca`）
- 本批全部经用户真机验证通过（「问题这批全收尾」，2026-11-16）

### 架构评审 10 项（2026-11-23，用户「都做了」）

| # | 项 | 状态 | 提交 | 剩余 |
| --- | --- | --- | --- | --- |
| ① | 触摸仲裁：阈值 + 吞单击窗 + 轴锁/翻页判据 | ✅ 判据完成 | `b5665d4` / `2403cf8` | begin/changed/ended 串成完整状态机（手感类，等真机回归） |
| ② | 下载账本：删除回写镜像 + 磁盘索引 | ✅ 主体 | `f596336` / `b6bd898` | 启动清理并入 `DownloadedEpisodeIndex`；集目录时间/行为聚合 |
| ③ | 集身份：`task.sort` + `episodeSort` 唯一入口 | ✅ | `e7aa4c6` | 无 |
| ④ | 浏览页路由：一个策略（SPA 需注入 JS） | ❌ 未做 | — | 方案见 §6；要真机验，排在最后 |
| ⑤ | 底部栏：下载页补 detailActive + 切页签复位 | ✅ | `b6bd898` | 无（栏高常量仍为 62 + 3 页显式补，暂不合并） |
| ⑥ | 下载态派生 + 选集格判据 | ✅ | `04d8659` / `936df57` | 无 |
| ⑦ | 卡片快照：一条 `refreshKey` 取代 11 参数 + 5 缓存键 | ✅ | `5042085` | 无 |
| ⑧ | 图标：删 11 枚死图元（458→128 行） | ✅ | `46c8952` | 清屏/音量/星形的坐标仍分在 UIKit 两处，靠约定同步 |
| ⑨ | 半屏统一 | ✅ 浏览页 | `2ce2f9e` | 设置页快捷站点编辑框（有取消/完成主操作，样式未定，记为例外） |
| ⑩ | 播放器可测接缝 | ⚠️ 部分 | `2403cf8` | 倍速记账 / 片尾不复活 / seek 在飞锁 / 姿态滞后 → 纯状态机 + 冒烟 |

验证基线：`deduptest` 12/12（集号 2、下载态 3、手势判据 4、去重 5 的延伸）、`coretest` 端到端、Release 构建 + Analyze。

## 3. `player/` 模块架构地图

→ 已并入 `docs/agents/conventions-player.md` 顶部（改 player/ 前读那一个文件即可）。

## 4. 关键设计决策

→ 已并入 AGENTS「具体约定」各条与 `docs/agents/conventions-*.md`：原 1–7 与 AGENTS 重复（分页 UIKit / 禁连续手势 / 单播放器 / ZStack 保活 / 日志），4.8 进 `conventions-drama-profile.md`，4.9 进 `conventions-player.md`。此处不再重复维护。

## 5. 待办清单（按优先级，2026-11-16 同步）

| # | 事项 | 优先级 |
|---|---|---|
| 1 | ~~审查第一批止血~~ → **已完成**（`cbf0a6a`，2026-11-16，代码级验证通过，无真机专项） | ✅ |
| 2 | ~~手势 A 档~~ → **已完成 + 已真机验证**（2026-11-16 用户确认回归 1-7 全过：松手才 seek/气泡跟手、横滑不误触 2x、左亮度右音量、静音不响应、亮度钮去 action、全屏进出与切集回归） | ✅ |
| 3 | ~~手势 B 档待拍板~~ → **已完成**（2026-11-16 用户逐项拍板并验证）：① 全屏按钮 = 竖屏横屏片源画面下方 icon+「点击全屏」文字胶囊（墨底浅描边），点击走 enterFullscreen 链路，清屏保留、竖屏片源不显示；② **旋转全屏保留**（重力自动进出与按钮共存）；③ 左缘返回=简单版（拖过 50pt 即退，系统下滑消失）——横向跟手被用户否（「播放器是从底部弹出来的，不是从右向左的」，呈现轴错位），其他 NavigationStack 页面保持系统跟手不受影响。连同 A 档真机回归 1-7 全过（`8da2bfe` 圆点锁显示 `26392e6` 静音音量 `3568533` 亮度钮 `03b7cd9` 全屏钮 `2a79899/7a9d2e8/bb7befa/e1cb401` 左缘回退批次） | ✅ |
| 4 | ~~审查第二批（7 条）~~ → **已完成**（2026-11-16 逐条提交：④`27ce095` ⑤`ec66f32` ⑧`c6b125b` ⑨`9b7211f` ⑬`9a0410e` ⑭`c18a245` ⑪`46b9e8c`，全量构建 0 error / 0 warning；明细见 §2 第二批小节） | ✅ |
| 5 | ~~三机型快照首跑~~ → **已完成**（2026-11-16：`simctl create` 新建 SE 3 代 iOS 26.5 模拟器「SE3-快照」375×667，5 态 × 3 机型 15 张全 PASS——SE 播放页 0.79 contain 缩放控件完整无裁切（画布 310×667 水平居中留 ~33pt）、详情页安全区三档正确（顶部让出状态栏/灵动岛、页底无溢出）、下载页 3 列网格 103 / 112.7 / 125pt 全命中 (宽−44−20)/3；**零布局问题**。矩阵脚本固化 `iOS/smoke/snapshot3.sh`；坑：重装 App 换数据容器清样张，须 install 后再灌） | ✅ |
| 5b | **快照复验（画面/选集上下排布 d4de1eb）**：15 张全 PASS——17 Pro/SE 竖屏画面止于选集胶囊顶、底部墨带完整、控件无裁切；全屏铺满不受影响；顺手修脚本两 bug（无参数设备列表被并成串、样张源在待重装设备旧容器内须先拷中性位置） | ✅ |
| 6 | ~~竖屏播放卡片从 SwiftUI 换 UIKit~~ → **已完成（2026-11-21，用户拍板「必须使用 Auto Layout」）**：新增 `PortraitPlayerCardView`（画布内全约束 + 整块 transform 缩放）+ `PortraitCardGlyphs`，VM/Service 零改动，原 `DramaPlayerView.swift` 删除；模拟器三机型矩阵 PASS、与迁移前逐元素 ≤1px；**待真机手感/性能回归**（点按/长按/点按钮不连带暂停） | ✅ |
| 7 | ~~千行文件拆分~~ → **已完成**（2026-11-16 `b8be6e2`，执行者代理执行+主 agent 三重验证：构建过 / 简介禁区与下拉刷新 diff 零泄漏断言 / 三机型快照 15 张渲染一致）：DramaDetailView 1682 → 1134 行，拆出 DramaDetailPreview(63)/DramaDetailStates(81)/DramaDetailSections(173)/DramaDetailEpisodeGrid(287)；**下拉刷新整块未拆**（与 coverLayer.posterZoom 状态耦合，另轮处理）；建议真机抽测档案展开与下拉刷新。无障碍：**不允许做**（2026-11-21 用户指令：不指定就不允许做；评审 P1-⑫ 关闭） | ✅ |
| 8 | ❄️ **冻结（2026-11-16 用户指令：等后续安排）** 本地推荐算法（接入点 = `PlaybackQueueService.resolveNext/Previous`） | 冻结 |
| 9 | **A4 浏览页路由「有时原生有时 web」**：已定位为 SPA `pushState`（探针实测见 §6），方案已记录（`WKUserScript` 劫持 history 通知原生 + 关闭原生页清去重标记），**用户 2026-11-21「后续再说」——未开工** | 等确认 |
| 10 | **架构评审 10 项（2026-11-23 用户「都做了」批准，逐项提交）**：完成 8 / 10，明细见下方小节「架构评审 10 项」 | 进行中（⑩ 部分、④ 未做） |

## 6. 待查 / 已知问题

- **浏览页路由「有时原生有时 web」（已定位，未改，方案已记录 2026-11-21）**
  - **实测证据**（`iOS/smoke/wkrouteprobe.swift`，Mac WKWebView 跑 yeguodj 首页）：`anchors=381 / dramaAnchors=92`，卡片是真 `<a href="/drama/detail/N/">`，但合成点击后 `prevented=true, pushState=1, replaceState=1`，**全程没有任何 `nav=link` 的导航事件**；`decidePolicyFor` 只收到首页自身的 `nav=other` 与 `about:blank/about:srcdoc` 子帧。站点是 Vue/Nuxt，路由全走 `history.pushState`。
  - **结论**：原设想「主帧剧集 URL 一律 `.cancel` + 两路径共用去重标记」对这种站点**一条都命中不了**（`.other` 根本不会为剧集 URL 出现）。现状全靠 URL KVO 事后发现 → 网页版剧集页先渲染 → 再推原生 + `goBack()`；`goBack` 时机/历史栈一乱、或 `lastAutoDramaKey` 挡住二次点击，就停在网页版 → 表现成「有时原生有时 web」。
  - **已定方案（用户 2026-11-21 说「后续再说」，未开工）**：
    1. `WKUserScript`（`forMainFrameOnly: true`、`atDocumentStart`）包裹 `history.pushState/replaceState`：新 URL 能被 `DramaTarget.parse` 命中就 `postMessage` 通知原生，**照常调用原始 API**（不吞路由，避免破坏站点返回栈）；
    2. 宿主收到消息立即推原生剧集页，然后网页侧 `goBack()` 回列表；保留现有 `decidePolicyFor` 的 `linkActivated` 拦截（别的站点/别的位置仍有真链接）；
    3. 两条路径共用 `lastAutoDramaKey`，关闭原生页时清掉，顺手修「点同一部第二次没反应」；
    4. 验收：用 `wkrouteprobe <url> 5 click` 确认点击路径，再在模拟器看「点击 → 原生页出现 → 网页停在列表」。
  - 残余：hook 只能把闪烁压到一两帧，做不到零闪；零闪需吞掉 pushState（会坏站点路由），已否。
- **手势残余边界（可接受）**：带外慢速横向拖拽 >0.15s 仍可能起 2x（慢拖与「长按+慢漂移」不可区分，「先起者独占」的固有歧义）。
- **tags 数据源（已定案，细节见 `DramaDetailData` 代码注释）**：站点 detail 走 Nuxt `_payload.json`（devalue 扁平数组），非明文/非信封；解码链 明文→信封→payload，`via=plain|envelope|payload` 日志区分。旧缓存无 `tags_source` → 进页自动补采一次。
- **纸本轨字体（已定案 2026-11-14：保持系统字体）**：画布用 Noto Serif SC / Noto Sans SC，App 走系统字体（宋体/苹方）替代，纵向落位存在 ≤4pt 偏差。用户拍板不内置（省 10–20MB 包体），该偏差只在与设计稿逐像素并排比才看得出，接受。**若将来要 1:1 还原，改 `DWFont` 映射 + 打包字体文件即可，View 层不用动**（`DWFont.serif/cn` 本来就是唯一入口）。
- **`docs/design/gear-*`（已处理 2026-11-14）**：5 个工作稿已入库（`122ee41`），3 个 `.DRAFT-not-adopted` 废弃稿已删除。后续同类比稿：**采用稿入库、废弃稿即删**，不要留 DRAFT 后缀的文件堆在仓库里。

## 7. 验证与调试

编译 / 冒烟 / 真机日志命令 → AGENTS「常用命令」与「诊断日志约定」第 7 条；模拟器验收（装机/截图/Debug 参数/探针死路）→ AGENTS「模拟器视觉验收」节，此处不重复。

- 排障一律**先加 log 再请用户贴 log**，靠日志判读不靠猜（本项目协作模式）。
- **浏览页路由探针**（Mac 侧，不用手机/模拟器）：`swiftc -O -o wkrouteprobe wkrouteprobe.swift -framework AppKit -framework WebKit`（源码 `iOS/smoke/wkrouteprobe.swift`）→ `./wkrouteprobe "<首页 URL>" 5 click`。打印 `policy nav=link|other`、`CLICK prevented/push`，用来判站点卡片是真实链接还是 SPA 跳转。**只输出文本，不得截图浏览页**。
- App 内 DEBUG 路由探针：页面 commit 后 3s 把统计写 `Documents/routing-probe.log` 并打 `BROWSER: PROBE`（模拟器读不到 print、真机常锁屏，落盘是稳定通道）。
- 高频日志锚点：秒开 `preload OK` / `makeItem HIT|MISS` / `load OK waitedMs=`；交互 `TAP → togglePlayback` / `LONGPRESS began|ended` / `seekPan began` / `edgePan → back`；卡顿 `PERF_DBG mainStall ms=`（>100ms 真卡顿）。

## 8. 维护本文档

每完成一个任务：更新 §2 状态 / §5 待办，提交里带上本文档变更。**改架构约定改 `AGENTS.md`，改进度状态改本文档**；实现细节写进代码注释，不在此堆 build 日志。
