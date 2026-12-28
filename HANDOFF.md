# HANDOFF.md — 交接文档（当前状态）

> 给接手的 AI 编码代理：**规则先读 `AGENTS.md`**（硬性禁止 / 架构 / 日志 / 网络 / 并发约定）。
> 本文只回答「现在是什么状态、还剩什么、哪些没验」。过程与取舍在 `.agent-memory/sessions/`，
> 逐条历史在 `docs/handoff/archive-2026-11*.md`，实现细节在代码注释——**本文不写变更日志**。

最后更新：2026-12-12 · iOS 已接入共享包 `SwiftDownloadCore`（索引 / 数据库 / 海报缓存 / 浏览页脚本 / 收藏与追更 / 剧集缓存 / 行为数据 / 站点接口 / 封面收割 / 下载管线十块下沉，核心 51 单测全过，模拟器夹具验过「我的」四分类，datatest 33 断言覆盖写路径；真机已确认续播位置与已下载列表；真实站点接口与封面收割均实测通过；iOS 真机下载与 Mac App 内下载用户确认正常）· 2026-12-11 iOS 浏览页初始加载 -999 刷屏已修（真机复跑 -999 报错 122→0 条）· 2026-12-04 浏览页年龄门「只剩半透明背板」定位到广告词表误删年龄门正文（已修，合成页 + 真实站点 Mac 复跑通过，iOS 真机待验）· 2026-12-02 横屏（全屏）UI + 手势四项缺陷已定位并修 · 「偶发两条竖线」仍未复现，已埋取证通道 · Mac App A/B/C1/C2/C3 完成，真实站点端到端已验（视觉与手感待点验）· iOS 架构评审 10 项完成 8 项（见 §7）

## 1. 一句话现状

iOS App 主线可用：浏览嗅探 → 原生剧集页 → 选集下载 → 本地 HLS 离线播放 → 下载管理/我的。
近期在做「结构收敛」而不是新功能：合并重复规则、补冒烟、把播放器与下载账本的接缝收口。
2026-12-12 起主线是**两平台共用一份逻辑**：iOS 已依赖 `SwiftDownloadCore`（索引/数据库/海报缓存/
浏览页脚本/收藏与追更/剧集缓存/行为数据/站点接口/封面收割/下载管线已下沉）；iOS 的 UI 任务队列（增删/重试/库扫描）与界面状态强耦合，留在 App 层不迁。

Mac App 已切原生 Swift 壳 + WKWebView + `SwiftDownloadCore`：A/B（下载域）、C1（SQLite 数据层）、
C2（站点接口）、C3（原生剧集详情页）已完成；真实站点端到端（登录 → 直链 → 下载 → MP4）
2026-12-11 已验证（见 §3），App 内视觉与部分交互待点验。

## 2. 去哪查

| 想了解 | 去哪 |
| --- | --- |
| 功能有哪些 / 怎么用 | `AGENTS.md`「项目概述」+ 源码；逐条历史 `docs/handoff/archive-2026-11*.md` |
| 规则、铁律、踩过的坑 | `AGENTS.md` + `docs/agents/conventions-*.md` |
| Mac/iOS 功能对齐状态 | `TODO.md`（唯一打勾清单）；`SwiftDownloadCore/README.md`（核心能力地图） |
| 这次为什么这么做 / 踩了什么 | `.agent-memory/index.md` → 最近 3 篇 `sessions/` |
| 已验证 / 未测 / 待办 / 已知问题 | **本文**（唯一状态来源） |
| 播放器架构地图 | `docs/agents/conventions-player.md` 顶部 |
| 编译、冒烟、真机日志、模拟器验收命令 | `AGENTS.md`「常用命令」「模拟器视觉验收」 |

## 3. 已验证 / 未测

**统一原生海报卡及悬停**：Mac 下载、我的、猜你喜欢统一使用 `MacPosterCard`；iOS 三处统一使用 `PosterCardView`，每张封面右上角按实际来源展示集数/占用、观看进度/收藏或连载状态/VIP，底部固定剧名、标签、播放数，编辑勾选左上角、更新金边保留。鼠标/触控板悬停使用深浅反差底色、1pt 中性色细边、2% 放大及 160ms 过渡，编辑禁用；下载容量后台统计。推荐老库播放文本为「6.6W播放」等，统一解析并显示「6.6万」；同站点同 ID 已有详情/推荐缓存后台批量补齐，缺失仍如实显示「—」，不增加网络请求；新标签列表只使用已核实的标签。iOS 奇数推荐卡修复列尾 Spacer 压缩海报尺寸。
- 验证：共享核心 98/98（含旧 W播放 格式、角标和推荐缺字段回填），Mac/iOS Simulator Debug 构建成功。Mac 实际共用 SwiftUI 组件离屏渲染深浅两态、正常/悬停/收藏金边/推荐角标；iOS 专用模拟器实际点击已下载→合成剧集→推荐并滚动核对总计 3 张（6.6万、250.0万、未知占位），收藏角标与下载墙也实测。真实鼠标指针事件和 iPhone/iPad 真机待验；未修改用户运行的 App、未访问真实站点。

**2026-12-28 播放数、标签与下载入口补齐**：双端已下载、我的海报及下载中剧组显示站点播放数和标签，沿用推荐播放图标与紧凑卡片；已下载和我的均加播放数升降序，未知值始终在已知数据之后，不伪造数字。共享缓存复用详情字段、旧整包与同站点同 ID 推荐，缺失时显示「—」，后台批量读取，不额外发站点请求。Mac 实际库有旧平铺目录，之前只允许单季标准 MP4 路由导致漏项；修复旧布局识别，分季匹配真实剧 ID，同一已知剧的不同物理目录合并，已知剧优先进入详情；本地未收录集在详情展示，不能关联的文件保留文件列表，右键仍可浏览物理文件。iOS 类似优先真实身份并保留不适用的文件回退。
- 验证：共享核心 97/97，包含实际磁盘扫描→旧平铺/分季→原生目标及回退、标签和播放量解析、缓存缺字段和升降序；Mac/iOS Simulator Debug 构建通过。专用 iOS 模拟器合成样张实截已下载与收藏，播放数降序、标签、缺值末尾均正确。Mac 独立测试实例无法稳定呈现窗口，未完成 UI 点击验收；磁盘、身份和路由目标已通过核心测试，未替换用户日常运行的 App 或请求真实站点。

**2026-12-28 已下载卡片路由统一**：Mac/iOS 有可靠剧集归属的下载海报直接进入原生剧集详情；iOS 下载入口优先本地缓存，不因封面或简介缺失阻塞首屏。没有匹配剧集、重复或未知集号、Mac 多季混合目录/历史 HLS 和 iOS 普通视频等不能由单个原生剧集页完整呈现的条目仍进本地文件列表。Mac 海报右键 Finder 定位；从剧集页返回重新扫描本地库，编辑多选仍只勾选不导航。
- 验证：SwiftDownloadCore 93/93（新增同名冲突、季号及缺失/重复集号路由测试），Mac/iOS Simulator Debug 构建通过。专用 iOS 模拟器合成文件和虚拟站点缓存实测同一路由：已知剧进入原生详情、第一集显示已下载且其余五集显示下载态，无身份剧回退本地列表；两态实截核对，未访问真实站点。不替换用户运行中的 App；Mac 实际鼠标操作和 iPhone 真机待验。

**2026-12-28 Mac 收藏更新提醒补齐**：启动/回前台后台串行检查收藏，单轮最多 30 部；失败 6/24/72h 退避、连续两次连接失败中止，线上结果只写更新状态，不覆盖剧集详情或下载记录。收藏和追更有新集显示海报金边，选集标记「新」，新集未下载不再判定已下完。新收藏记录当前已知集；没有可用本地集数的旧收藏以首次成功检查为种子。Mac 无原生播放器，右键「标为已读」才清除提醒（进详情不清除）。
- 验证：共享核心 92/92，含新集、标为已读、完结跳过、失败退避、取消收藏中止写回和轮次上限；Mac/iOS Simulator Debug 构建成功。未连接真实站点、未操作用户运行中的 App，Mac 实际前台触发与界面显示待用户使用验收。

**2026-12-28 下载管理与“我的”收口（第四轮）**：Mac/iOS 下载中按剧汇总、进度、展开单集、整剧取消和失败重试/移除；Mac 已下载改自适应海报墙、搜索/时间/容量排序、多选删除，详情按季/集排序、Finder 定位；iOS 增搜索及安全可见范围全选、确认删除，保留三列海报墙。自动清理显示实际删除数和空间。Mac 原生选集取短期地址前真实入队、独立失败状态、取消后不启动下载；失败转封装写独立恢复标记，重新启动可用完整本地 HLS 重试；已完成库跨当前下载位置与默认回落目录，保留不同位置的物理文件。两端“追更”限主动收藏的连载剧，全部已知集与总集数均满足才判定“已下完”；iOS 历史按最近记录继续观看，Mac 不虚构外部播放器历史/点赞，隐藏两个无可靠来源的入口。强化剧集下载/播放/Finder 标识。其他浏览、设置、播放器改动依用户要求搁置。
- 验证：SwiftDownloadCore 89/89，通过取链中取消不进入网络下载、独立失败、双根合并、全剧完成和最近观看顺序用例；Mac/iOS Simulator Debug 构建通过；Mac 隔离合成下载压力、失败保留、独立取消、重试复用 HLS、新 DownloadService 恢复失败转封装不重新下载均通过。新建独立 iPhone 17 Pro 模拟器，仅注入无真实视频和封面样张，实截下载中/已下载两态，校正剧数、重复集计数与卡片文案；不截图浏览页面。
- 局限：未替换正在运行的程序，未用真实站点、实际外接盘和 iPhone 真机交互验收；普通未完成网络任务不承诺断点续传，完整 HLS 转封装才可跨重启恢复。Mac 没有内置播放器。用户原有两个未提交文件保留。

**2026-12-28 第三轮自用功能修复**：Mac 剧集以磁盘完整 MP4 实际路径对账、浮层能关联缓存中的集身份，删除前复核实际路径；重封装使用隐藏工作目录，初始化片段与临时 MP4 不计作视频。失败任务保留在下载列表（最近 512 个终态），可重新取链接重试，完整 HLS 转封装失败可直接重试；共享 HTTP 请求逐任务检查取消、ffmpeg 进程可终止；队列历史限制 512，释放已结束引擎状态。iOS 自动清理在删除前再核对期限、互动、播放记录及本次会话打开过的资源；前台恢复重扫，外部删掉的会话内已下载条目不再保留。
- 实测：SwiftDownloadCore 84/84（含挂起 HTTP 取消、运行中的转封装取消、历史上限、实际文件路径与临时文件排除）；Mac/iOS Simulator Debug 构建成功。Mac 合成压力 1920 片 / 84 次状态更新 / 16 个错误终态 / 主线程心跳最大间隔 54ms；3 条真实合成片输出及失败后的 HLS 重试通过；iOS 隔离 deduptest 全通过，包括外部删除、清理候选生成后打开播放与关闭清理。
- 未实测：用户真实外接盘、真实资源站、iOS 真机手势与从系统文件 App 切回；失败 HLS 在当前运行中可直接重试，崩溃或退出后仍保留隐藏工作目录，不承诺任务跨重启自动恢复。DNS 系统解析本身不可即时取消。未改登录、未覆盖用户正在运行的 App 或两处原有 iOS 未提交改动。

**2026-12-28 第二轮自用功能修复**：Mac WebView 下载态 SQLite/磁盘读取移后台（合并重复导航、代次及 URL 校验）；iOS 库快照和剧集目录扫描/旧散装收编移后台，保持已有任务 ID，不让扫描中删除的文件复活。WebKit 请求独立完成闸门、超时/任务取消真正停止 WKDownload 并清理临时文件。SQLite v6 新增独立 series_storage 归属表，按站点+剧 ID 预留稳定目录，同名冲突分配独立目录，既有无主歧义目录不自动移动或认领。回环播放服务限制 32 连接、32KiB 请求头、10s 未完整请求及 15s 发送停滞，连接及时释放。修正倒置竖屏姿态、长按识别前位移 44→12pt（识别后独占规则未改），统一 Mac 剧集链接/SPA 路由去重与 iOS 显式路由入口。
- 实测：SwiftDownloadCore 79/79、PlayerCore 23/23；Mac、iOS Simulator Debug 双端构建成功；Mac 16 任务压力 1,920 次切片 / 84 次状态推送 / 16 个终态 / 主线程最大间隔 51ms，真实合成片 remux 成功；iOS 合成库 coretest --library、deduptest（含刷新中删除不复活）通过；本地播放服务随机回环端口验证 Range、超大请求、连接上限、10s 未完整请求断开和正常恢复均通过。
- 未实测：真机实际 WebKit 取消、真实站点 SPA 路由、缓慢手势体感及实际大型库 UI；不截图网页、不接触真实下载/正在运行的应用。长按之前 44pt 改为 12pt 的实际手感需要真机确认。
- 功能提交 bbe919c、e6220ba、004f1b5、cb180e2、cdd077b；用户明确授权本轮完成直接 push 原分支。原有两个 iOS 未提交修改保留。


**2026-12-28 功能 Bug 修复（自用范围，不改登录）**：共享核心保护历史下载，完整 HLS/MP4 落位后才替换；修正季/集路径、异常清单、HTTP Range 和取消边界。Mac 独立任务 ID、取消、状态恢复及删除失败反馈；iOS 限制任务并发和刷新、释放观察者、区分真实删除/取消；播放器拒绝过时 seek 回调；SQLite 整批失败回滚；Python 异步队列、切片和同名输出冲突。MP4 保留期新增明确开启选项，默认关闭，避免误删外部播放器已看视频。
- 实测：SwiftDownloadCore 77/77，Python 下载回归 3/3，Mac/iOS Simulator Debug 构建成功，JS 语法检查通过。Mac 隔离冒烟 40,000 进度事件合并成 4 次；16 个任务 1,920 切片事件产生 92 次状态推送，16 个终态全部保留，主线程最大间隔 31ms。三条无声合成片真实 remux、取消单任务、失败/取消 remux 保留旧文件均通过。
- 未测：不碰真实下载目录和站点，不替换运行中的应用，真实长时大库界面、实际站点和 iOS 真机播放仍待人工验收。所有变更分功能本地提交，不 push；原有 iOS 工程与 8s watchdog 改动未纳入。
- 提交：49f151b、34bd2dc、8a98826、5a12b56、40ce67e、71b34a8、8bf1f3e。


**2026-12-28 Mac 多任务下载卡顿**：共享下载核心保持 4 集 / 每集 6 工作线程 / 全局 12 切片，不再每片派发阻塞线程；Mac 进度推送合并到 200ms，状态边界即时送达，侧栏只跟踪任务数量，列表分组及封面磁盘操作移到后台，MP4 串行导出。Mac Debug 构建通过，共享核心 71 个测试通过；隔离压力测试 16 任务、1920 切片进度、63 次界面状态推送、16 失败终态齐全，主线程心跳最大间隔 65ms（另一次 37ms）；3 个本地合成视频真实重封装、清理 HLS 通过。复测入口 `bash mac_app/smoke/download-performance/run.sh`。未启动/替换用户正在使用的 App，实际大库点击手感与 iOS 真机仍待升级后验收。


**2026-12-15 收藏共享**：iOS 与 macOS 复用邮箱密码注册、登录、Keychain 会话和 SQLite v5 收藏同步。共享核心 68 个 XCTest 在 SwiftPM、iOS 模拟器和 macOS 均通过。两端 App 构建通过，正常启动并打开未登录的「账号与同步」。同一授权测试账号从两套隔离的共享客户端连生产，验证了登录、收藏及剧名与集数、取消、重连收敛、退出重登和会话续期。断网及本地到期由测试注入，测试收藏已同步为墓碑。真机界面验收见 §4。

**2026-12-15 iOS Xcode Run**：Xcode 26.6 在独立 GUI 实例中识别两个本地包，Run 已在 iPhone 17 Pro（iOS 26.5）模拟器进入「账号与同步」。以本机现有个人开发签名临时指定 Team，命令行成功构建、安装并启动 iPhone 17 真机 App。GUI 真机目标目前只提示选择 Team。

**2026-12-12 共享包迁移（iOS 接入 `SwiftDownloadCore`，与 Mac 共用一份逻辑）**：iOS 工程已依赖本地包
`../SwiftDownloadCore`（与 `PlayerCore` 同一套写法）。五块下沉：

1. 磁盘索引：删 iOS 自抄 `DownloadedEpisodeIndex`，Downloader / PlaybackQueueService 改走 `SDEpisodeIndex`
   —— iOS 从此也带季号判定（修掉 Mac 同日发现的 S01 显示 S02 已下载）。
2. 数据库：schema/迁移归 `SDDramaDatabase`，iOS `DramaDatabase` 444→229 行适配器（只留旧 UserDefaults →
   SQLite 搬迁）；迁移前用脚本逐表逐列比对，7 张表建表列与提升列全一致，`user_version=4`。
3. 海报缓存与剧名归一化：`SDPosterCache`（site#dramaID 哈希键、15 天、可 overwrite:false）与
   `SDTitleMatch`；Mac `MacCoverCache`、iOS `DramaCoverCache` 各自只留平台目录与网络兜底。
4. 浏览页脚本：`AdCleanerScript` / `AgeGateScript` 迁进核心（`public enum`），Mac 侧两条跨目录引用删除。
5. 收藏与追更：iOS `DramaFavorites` 74→26 行委派 `SDDramaFavorites`；`DramaUpdateStore` 213→192 行，
   读取走 `SDDramaUpdate`，iOS 独有的「收藏 JOIN 缓存」候选列表留一层。

验证：Mac / iOS 双端构建通过，核心 34 个既有单测全过（本轮补充后共 40 个）；核心首次被 iOS 编译暴露的
`FileManager.homeDirectoryForCurrentUser`（iOS 无此 API）已按平台分支修掉。
**未做任何运行时回归**——已下载列表、播放定位、收藏/追更读写都只验到编译。

**2026-12-12 下午（缓存与行为数据也进核心）**：先补核心缺口，再把 iOS 两份自抄 Service 换成适配器。

- 核心新增：`saveEpisodeList`（下载接口的集列表合并：新增入、消失删、保留下载标记与详情元数据，
  **不覆盖** cover/intro/tags/episode_count）、`savePageMeta`、`chasingRows` + `SDChasingRow`、
  `detailFetchedAt`、`seriesIdentity(site:)`、`reconcileDownloaded(foldersBySort:)`；
  `markDownloaded` 改 upsert（下载回调可能早于集列表落库）；补 `SDDramaDatabase.transaction`。
- iOS `DramaCache` 809→336 行：只剩模型映射、本地封面替换、冒烟隔离库路径；第一次取库路径时
  补跑 iOS 独有的旧 UserDefaults 搬迁（核心直连数据库，不经过 `DramaDatabase.open()`）。
- iOS `EpisodeActionsStore` 317→150 行：读写全部委派 `SDEpisodeActions`；**本地表键格式留在 iOS**
  （旧数据是带前导 `/` 的相对路径，核心 `relativePath` 不带，直接换会读不到旧进度）。
- 验证：核心 41 个 XCTest 全过（新增 7 条：集列表合并、markDownloaded 补建行、按集号对账、
  追更行、页面元数据保留标签、按 site 取身份、saveDetail 对已有行 upsert）；iOS 模拟器 BUILD SUCCEEDED；
  灌入夹具剧后「我的」四分类实测 `历史=1 收藏=1 追更=1 点赞=1`，无崩溃。
- iOS 冒烟恢复：新增 `iOS/smoke/build.sh`（先把 `SwiftDownloadCore` / `PlayerCore` 编成模块再链
  iOS 源码，替代写死的 SMOKE_DEPS）；`deduptest 12/12`、`coretest --library` PASS，
  顺带跑通了缓存适配器的 `saveInfo` / `savePageMeta` 路径。
- 新增 `datatest`（33 断言）：从适配器入口覆盖 saveInfo / markDownloaded / 按集号对账 / savePageMeta /
  saveDetail 字段映射 / detailData 回读 / 推荐列表 / 进度·点赞·收藏·历史 / 本地表键格式 / 删除。
  **它抓到一个真 bug**：`saveDetail` 走 upsert 时把 `api_detail` / `detail_fetched_at` 排除在更新列外，
  行先被 `saveInfo` 建过的剧详情整包永远写不进去（核心已修 + 补单测）。
- **2026-12-12 真机验证（iPhone 17，用户实测）**：Xcode GUI 构建运行正常；**续播位置**（播到一半退出再进，
  从原位置继续）与**已下载列表**（下载完成后列表与选集格同步）两条写路径确认无问题。
- **未逐项确认**：删集后列表/选集格同步、点赞与收藏进「我的」、杀 App 重开后数据仍在（这三条 Store 层
  已被 datatest 覆盖，App 内调用未单独点验）；真实站点的详情收割（access/urge JSON）未跑。

**2026-12-12 傍晚（站点接口也进核心）**：iOS `DramaSession` 460→275 行（其中约 110 行是选集下载调度器），
协议 / 登录 / AES-128-CBC / token 缓存 / 错误诊断全部走 `SDDramaSession`；适配器只做三件事——
把同步阻塞的核心接口挪到后台队列、模型映射（`SDAPIErrorEpisode`→`ApiDramaEpisode`、`SDDramaAPIError`→`DramaError`）、
保留 iOS 调试钩子（整包落盘、抓包解密）。

核心改动：
- `fetchInfo(dbURL:persist:)` 支持「只拉不写」，并返回 cover/intro/tags/episodeCount（iOS 剧集页自己合并落库，
  要保留已下载标记与 DOM 收割的标签）。
- 日志前缀与 token 键前缀可注入：iOS 传 `PLAYER_DBG` 与历史键 `DramaAPI.token.`（升级不触发重新登录），
  Mac 默认 `MAC_DBG` / `SDDramaAPI.token.`。
- token 从实例可变状态改为**每次登录的局部值**：iOS 适配器在后台并发调用，原实现有数据竞争。
- 任何 `apiError` 都清 token 缓存（以前只认一条固定文案，站点换错误码会一直用坏 token 重试）。

验证：核心 43 个 XCTest 全过（新增 2 条：不落库仍返回元数据、任何 apiError 清 token）；iOS 模拟器与 Mac
构建均 BUILD SUCCEEDED；**真实站点探测**（yeguodj.com#3538，核心直调 `persist:false`）：登录 → 详情返回
10 集，封面 / 简介（260 字）/ 标签「乱伦 禁忌 都市 系统」/ 总集数 10 全部拿到，确认未写库。
**2026-12-12 晚用户实测**：iOS 真机剧集页展示与下载取直链正常；Mac App 内详情刷新正常。

**2026-12-12 晚间（封面收割合并）**：两端原本各有一套隐藏 WKWebView 收割脚本，判据不同——
iOS 排除「链接指向别的剧」的推荐卡、按 alt 命中剧名加权、顺带收割简介/标签/推荐卡；
Mac 排除 class 含 `blur` 的整页模糊背景、竖版优先、宽图延后到第 5 轮才放行。
现合并为 `SDDramaMetaScript.metaJS`（一套规则同时满足：排除别的剧卡片 + 排除模糊背景 +
竖版优先 + alt 加权 + 宽图延后 + 推荐卡导出），两端跑同一份；WKWebView 的创建/挂窗/轮询仍留平台。

- 核心新增 `DramaMetaScript.swift`：收割脚本、调查落盘 `SDDramaMetaDump`、推荐封面绑定
  `SDRecCoverBinder`（按卡片文字对齐接口剧名，匹配不上再退回 href id，一张卡只绑一次）。
- iOS `DramaMetaHarvester` 580→354 行、Mac `MacDramaCover` 342→259 行；两端的私有脚本删除。
- 验证：核心 48 个 XCTest 全过（新增 5 条绑定算法单测：标点归一、文字优先、href 兜底、无推荐列表、未匹配）；
  iOS 模拟器与 Mac 构建通过；**真实站点收割实测**（Mac 预览 4423）：
  `pick 462x616 alt:1 blob:1`（竖版、alt 命中、站点已解密），落盘 JPEG 成功。
- **未验**：iOS 真机封面/推荐卡收割（脚本同一份，但挂窗与懒加载时序只在 iOS 上跑过旧脚本）；
  Mac 上 3538 的旧缓存验证时删过，下次进该剧会自动重收。

**2026-12-12 夜间（下载管线进核心）**：iOS `DownloadEngine` 从自抄管线改为调用 `SDDownloadEngine`，
只保留平台差异：

- 核心新增 `SDDownloadLayout`：父目录与集目录名由平台注入——Mac `.macFlat`（剧名_S02/剧名_s02epNN），
  iOS 保持 `Downloads/<剧名>/<第NN集>/`，历史目录、已下载判定、播放队列扫描全部不变。
- 核心 `run` 增加外部取消检查：iOS 任务被删除时 `task.isCancelled` 立即让管线停下（以前也是直接读标志）。
- iOS 新增 `WebKitFetchAdapter`：URLSession 连接层失败时走 WKDownload 兜底（核心 `SDFetching.fallback`
  本来就留了这个口）。
- iOS 引擎里的取数 / IP 直连 / m3u8 解析 / AES / 切片 / 本地 HLS 拼接全部删除，只留目录、命名、
  请求头工具；`Downloader.swift` 1,325→730 行（剩下的主要是 UI 任务管理）。

验证：核心 51 个 XCTest 全过（新增 3 条布局：Mac 季目录、散装、自定义 iOS 布局）；iOS 模拟器与 Mac
构建通过；冒烟 `deduptest 12/12`、`datatest 33`、`coretest --library` PASS；**iOS 引擎实跑 Apple 测试流**
（`SMARTDOWNLOADER_DIR=… ./coretest`）181 片全部完成，落盘 `…/smoke_test/playlist.m3u8`。
**2026-12-12 晚用户实测**：iOS 真机下载（剧集目录布局、取消）与 Mac App 内下载（平铺目录 + MP4 导出）
均确认正常。

**2026-12-12 深夜（冒烟工具全量收口）**：引擎迁移后，`dumpdrama` / `videocli` / `ageprobe` / `playtest`
仍引用已删除的 `DownloadEngine.aesDecrypt` / `TrustAllSessionDelegate` / `Browser/` 下的脚本文件，
单编会失败（它们不在 `build.sh` 里，所以问题一直藏着）。本轮：
- `dumpdrama` / `videocli` 改用核心 `SDCrypto.aesDecrypt` + `SDURLSessionFetcher.browserHeaders`
  （`dumpdrama` 自带一个 TrustAll：核心的 delegate 是 internal）；
- `ageprobe` 改为链接核心模块（年龄门 / 广告清理脚本已在核心里），不再直编 iOS 源文件；
- `playtest` 带上 `LocalMediaServer.swift` 与 iOS 依赖集；
- `build.sh` 一条命令编出全部 9 个工具；单文件 `@main` 入口要带 `-parse-as-library`。
- 验证：9 个工具全部编译通过；`deduptest 12/12`、`datatest 33`、`coretest --library`、
  `playtest`（本地 HLS duration=1800s、PLAYING）、`ageprobe` 本地 fixture 正反用例
  （`ageGateKept → clicked → age-ok` / `noga=1` 不误点）全过；`videocli` 真实站点取到 m3u8。

**队列为什么不一起搬**：iOS 的 `DownloadManager` / `SeriesDownloadCoordinator` 与任务删除、库扫描、
重试、选集面板、同集去重强耦合，属于「UI 任务状态」而不是可共享的下载逻辑；核心 `SDDownloadQueue`
是 Mac 的简单流程（入队/4 并发/取消）。强行合并会把界面状态搬进核心，收益低、回归面大，本轮不做。

**2026-12-11 真机验证**（iPhone 17，Leslie_iPhone17）：浏览页初始加载 `-999` 刷屏已修。根因是站点真实失败（WAF 按 TLS 指纹掐连接，-1005/-1200/-1001）触发自动重试 `webView.load`，覆盖在飞导航产生 -999；站点 self-redirect 又和 -999 交替自持。修复在 `BrowserView.swift`：两个 didFail 遇 `NSURLErrorCancelled` 直接忽略；重试用代际令牌 + 新主帧导航（policy/didCommit）取消挂起重试；重试计数按地址累计（上限 2）不因 didCommit 清零。Debug 装真机复跑：旧版 `加载失败 code=-999` 122 条，新版 **0 条**，剩余 7 次 -999 全部按「导航取消」忽略，日志稳定不再刷屏；起始页真实失败码 -1000 正常爆出。站点 WAF 拦截本身仍未解（网络问题，App 侧改不了，下载有 WebKit 兜底通道）。

**2026-12-11 Mac 端到端验证**（本地 Swift 驱动 SwiftDownloadCore）：真实站点 yeguodj.com 全链路通过——
`DramaTarget.parse` → 登录/剧集 API（3 集全 playable）→ 新鲜直链 → 引擎下载 39 片 TS → 0/20/100% → ffprobe h264 720×1280 / 262.2s 完整可封装 MP4。
Mac App 侧连续修复并用户验证：MP4 导出后先移出 HLS 目录再清理（此前 MP4 被自删）、下载完成路径回写、顶栏/浮层/选集格三处状态同源、剧集播放页浮层下载带剧集上下文落 `剧名/S02/剧名_s02epNN.mp4`。
Mac 新功能：magpie 式侧边栏（可收起、下载/我的/设置页、我的页设置入口）、剧集页左右布局 + 收藏、浏览页剧集链接路由策略（整页导航 + SPA pushState 双入口）、调试日志镜像 `~/Library/Application Support/SmartDownloader/mac-dbg.log`。

**2026-12-11 剧集页布局返工（根因是 SwiftUI 骨架，不是设计）**：第一版把顶栏放进 ScrollView 外的
VStack + ZStack，实测页内容被排到视口上方 250pt（`content global y=-224`），而 ScrollView 的 ideal 高度
= 内容高度，不钉尺寸时还把窗口撑到 1349（屏幕 949），顶栏与海报整块顶出可视区——用户看到的「只剩简介和选集」
就是这个。改成 `GeometryReader(page) { ScrollView { … }.safeAreaInset(edge:.top){顶栏}.frame(page.size) }`
后实测：页 1012×728 / 内容 y=86 / 海报 y=96，全部回到正确位置。**改这页前先看这段**，别把顶栏移回 VStack。

**2026-12-11 Mac 剧集页重做（按站点网页版观感）**：深色底 + 品红 CTA，封面同时做整页模糊背景与左侧海报；
页面从浮窗改成**导航页**（侧边栏留在左侧，返回即回原页；用 overlay 保住浏览页 WKWebView 不重载）；
顶栏保留 返回/刷新/收藏/下载全部 图标与选集格的下载动作，按钮行是一键下载/播放/分享链接。
两个真实缺陷一并修掉：
① **拿不到封面** 是两层原因——接口字段读错（`cover_img`/`description`/`tags` 数组/`total_serial`，旧代码全读 nil），
且图床 `pic.*` 下发密文、URLSession 直拉必败；改为隐藏 WKWebView 收割（站点 JS 解密成 blob → canvas 导出 JPEG →
`~/Library/Application Support/SmartDownloader/covers/`，15 天），判据排除页面自带的模糊背景图、要求竖版海报位。
② **心形点不动** 是命中区：`.stroke()` 形状的 Button 只有描边算可点；收藏改成顶栏圆形图标按钮（contentShape 在 label 内）。
编译通过；App 内实测日志：`fetchInfo meta cover=y intro=213 tags=… epCount=8`、`[Cover] harvest OK pick 1086x1448 … blob:1`、
二次进页 `[Cover] use cache`。**视觉与点击手感待用户点验**（未截图自验）。

**2026-12-11 Mac 设置页补齐（对齐 iOS，用户「与 iOS 比设置里的内容缺的太多」）**：
设置页六组齐 = 显示·外观（写入即下发 `NSApp.appearance`）/ 启动进入·启动时打开（下次启动生效，App 根读初值）/
浏览·打开 Web 剧集页开关 / 浏览页快捷站点（增删改 + 默认加载单选，浏览页地址栏下方同源显示快捷条）/
下载管理·未播放视频保留期 / 关于（版本、下载目录、日志位置、恢复默认带确认弹窗，全量回默认）。
新增三个 Service：`MacAppearanceStore` / `MacLaunchTab` / `MacQuickLinkStore`（UserDefaults 读写，View 不碰）。
`xcodebuild` **BUILD SUCCEEDED**；**视觉与交互待用户开 App 点验**（未截图自验）。
iOS 的「播放器 · 全屏手势调节音量」Mac 无原生播放器，不设（不编造 iOS 专属项）。

**2026-12-11 PlayerCore 独立包**（分支 feat/player-package）：`PlayerCore/` SPM 包已接入 iOS 工程，
零数据依赖的播放判据下沉完成 6 类（手势阈值 / 倍速记账 PlaybackRatePolicy / 片尾 PlaybackEndPolicy /
seek 锁 SeekPolicy / 姿态 OrientationPolicy / 手势几何 PlayerGesturePolicy），22 个纯单测全过，
iOS 模拟器 BUILD SUCCEEDED；VM 改读包内单一事实源。

**2026-12-02 横屏缺陷修复（模拟器 XCUITest 探针 + 像素/日志双向取证，待用户真机确认手感）**：

- **收起后残留细线**：根因是 `PlayerFullscreenControlsView` 里「未锁定 + 收起就留 2pt 细进度线」这条
  咪咕式设计（`miniProgressTrack`）。探针 `43-hiddenSettled` 实测收起态底部 local y 439.6 仍有一条
  2pt 亮线（min 通道比邻行抬高 ≈167）。改为**只在清屏模式（`isCleanScreen`）保留**，普通收起全清；
  同一套像素扫描复测：`42-hiddenAgain`/`43-hiddenSettled` 已无强线（残留 lift≤15，属视频画面自身边缘）。
- **「更多」浮层压住锁定钮**：卡片 `trailing≈752` 而锁定钮占 727…772.7，右下半张卡片把锁定钮劈成两半，
  锁定钮上半的圆角与图标只剩 18pt。改为浮层打开期间右栏（锁定 + 音量）整列淡出（`setSideColumnSuppressed`，
  浮层自带全屏遮罩、这两个按钮本就点不到），点空白/选中行/代码关掉三条路径都恢复（探针 `test09` 实证
  `suppress=true → lock=0.0 vol=0.0` → 关后 `suppress=false` 且截图里锁定钮与喇叭完整回归）。
- **亮度/音量「一滑就到底」**：原先每个 `.changed` 直接累加 `velocityY/8000`，总幅度 = Σvelocity/8000，
  与每秒事件数成正比 → ProMotion 120Hz 机上一个手势调出 60Hz 的两倍（日志：单次 262pt 拖动 22 事件
  Σ=-5706 → Δ71 个百分点）。改为按真实帧间隔折回 60Hz 基准（`rate=dt*60`，dt 上限 0.1s，`adjust` 日志
  现带 `dt/rate/current/step`），60Hz 手感不变、120Hz 不再加倍。**模拟器 `UIScreen.brightness` 写入无效
  （读回恒 50%），亮度实际生效幅度只能真机看日志确认。**

- **滑动时控件「闪一下」**（2026-12-02 用户实报「每次滑动的时候操控界面的 UI 突然出现又消失」）：
  日志链路实证 `seekPan began → scrubPreview → showScrubHud` 把 `isScrubbing` 置真，而
  `isChromeVisible` 旧式子含 `|| playback.isScrubbing` → 每次横拖/纵拖都把整套 HUD 淡入 0.3s、
  抬手 800ms 后再淡出 0.3s。已改为「拖动不呼出控件」，反馈只留拖动预览气泡 + 清屏细线；
  控件已显示时拖动改为延后 5s 收起（`holdAutoHideIfVisible`）。探针 `test11_PanDoesNotFlashChrome`
  收起态横扫全程无控件出现，`test12_RapidToggleDuringPan` 五轮连续「点显隐 → 立刻拖动」日志里
  `hidden leftover` 只剩窗口容器级噪声，底栏像素带 110→114 帧为纯画面、115/116 才出现进度条与文案。
  **2026-12-02 真机（iPhone 17，Leslie_iPhone17）复核通过**：用户自测「没啥问题」；拉回的
  `Documents/player-dbg.log` 里 `holdAutoHide SKIP reason=chromeHidden` 42 次（收起态滑动一律不唤出）、
  `rearm 5s` 24 次（已显示态只延后收起）、19 次 `scrub state=… → chrome 保持原状`，
  104 张收起态抓帧 `ANOMALY=0`、`videoFrame degenerate=0`，收起时屏幕可见物只有清屏细进度线
  `mini(6.1,101.3,2.0x671.3)`、拖动预览气泡与 2x 提示胶囊（三者都是设计内）。

**已完成代码、待真机验证**（按影响面排序）：

- **共享包迁移后的 iOS 运行时回归**（2026-12-12）：真机已确认续播位置与已下载列表；模拟器夹具已验
  「我的」四分类（历史/收藏/追更/点赞各 1），`datatest` 33 断言覆盖 Store 层写入与详情/页面元数据映射。
  仍缺：删集同步、点赞/收藏进「我的」、杀 App 重开后的持久化未逐项点验；真实站点详情收割未跑（见 §3 下午段）。
- **浏览页年龄门「只剩半透明背板」**（2026-12-04 用户实报 iOS 首次进站被透明层压住、看不到弹框）：
  Mac 探针先排除「视口太矮把弹窗裁出屏幕」——真实站点在 402×569（App 网页区实际尺寸）下浮层
  `scrollH=clientH=569`、确认按钮 399–447 全在可视区，402×874 与 375×560 结果一致。可复现的成因是
  **广告词表命中年龄门正文容器**（站点弹窗正文类名 `.popup-ad`）：CSS 预隐藏 + 0.3s 内同步删除，
  只剩 `rgba(0,0,0,.72)` 背板，年龄门脚本也因按钮不可见永不点击。已加双向保护（判定/还原/重渲染重置，
  规则见 `docs/agents/conventions-browser-downloads.md` #18 末段）。验证：合成页 `iOS/smoke/agegate-fixture.html`
  正反用例 + 真实站点 402×569 / 402×874 复跑全通过（`ageGateKept` → `clicked` → `age-ok`，站点
  确认后广告层仍照常清掉）。**2026-12-12 用户确认 iOS 真机已正常**。

- 竖屏卡片换 UIKit 后的手感：点按暂停、长按 2x、点按钮不连带暂停、点选集/清屏/静音、拖动 seek
- 拖动预览缩略图（竖屏 + 全屏气泡上方）
- 占位页「下载本集」：入队 → 进度 → 下完自动开播
- 架构收敛后的删除链路：删任务 / 删集 / 删剧后「我的」的已下完判定
- 收藏分类筛选行「复制ID」（`3008e8c`）：dramaID 逗号分隔写剪贴板；模拟器定帧已确认按钮位置，真机粘贴待验
- 全 App 集下载并发上限 4（`97bfc65`）+ 切片流水窗口/全局切片预算 12（`785f040`）：**2026-11-28 真机验证通过**——5 集全 done、`global=1/4..4/4` 未越界、进度连续 +1、连接层错误 0、无持续卡顿，不需回退
- 下载页剧详情隐藏底部栏（模拟器已截图，真机再看一次切页签复位）
- 全屏控件收起时长按：只出 2x 提示，不唤出整套控件
- 剧集页「查看全部」13 集以后：点带下载图标的格子直接入队（批量仍用全选/下载所选）
- 离开播放页倍速复位 1.0（换剧不继承上一部倍速）
- macOS 原生 Swift 壳（`9b4c5a9`）+ 下载域 B2–B7：下载已全部走 `SwiftDownloadCore`（MP4 导出 / 4 集并发 / 取消重试 / 已下载面板 / 保留期清理），不再桥接 Python；Debug 构建与核心单测通过；**2026-12-11 真实站点端到端已验证**（见 §3），MP4 自删 bug 已修
- macOS 数据层 C1 + 站点接口 C2：SQLite schema 与 iOS 逐字一致，站点接口按 `video_auto.py` 同一协议（token 缓存 / AES 解密 / 每集重取新鲜直链）；**2026-12-11 真实站点登录/剧集接口/新鲜直链全通，离线单测全绿**
- macOS 原生剧集详情页 C3：缓存优先显示、后台刷新详情、选集下载状态回写；嗅探下载与剧集下载共享同一个队列实例（全局 4 并发不变）。URL KVO、同文档导航与 JS history 钩子三路同步 SPA 地址；2026-12-11 改左右布局 + 收藏按钮 + 剧集链接路由策略，**真实站点详情链路已验**
- macOS UI 主题与 iOS 一致：纸底/墨字/朱砂、浅深双外观、共用 `PaperGlyphs` 线稿；19 个纸本 token 已逐值对齐
- macOS App 图标已补齐（`mac_app/SmartDownloaderMac/Assets.xcassets/AppIcon.appiconset`，与 iOS 同一套设计稿图层合成，macOS 圆角形状 + 824 留白）；Debug 构建产物含 `AppIcon.icns`，**Finder/Dock 实际显示待用户确认**

## 4. 仍待确认的问题（真正开着的）

- 收藏共享待 owner 实际界面验收。iOS 在 Xcode 的 SmartDownloader target → Signing & Capabilities 保持自动签名并选择自己的 Personal Team，再 Run 到 iPhone 17。macOS 仍待 owner 验证自动签名。生产注册已可直接获得会话。用获授权的新邮箱在一端注册、另一端同账号登录，再按 [后端方案 §8 第 5 步](backend/README.md#8-实施顺序与验收) 验证收藏卡与封面、取消、真实断网重连、退出及到期续期。云端负责人可核对 Vercel 和 Supabase。

0. ~~iOS Xcode GUI 报 `Missing package product 'SwiftDownloadCore'`~~（2026-12-15）。原 Xcode 进程同时打开 iOS 和 Mac 工程，重新打开 iOS 工程、刷新包状态及使用新建的项目派生目录均复现。独立打开 iOS 工程后，保留同一份工程引用即可运行。若复现，可从仓库根目录用 `open -Fn -a /Applications/Xcode.app "$PWD/iOS/SmartDownloader.xcodeproj"` 打开独立窗口。
1. ~~全屏收起后残留两条白条~~（2026-11-22 用户实报，**2026-12-02 定位并修复**）：残留物是 2pt 细进度线
   （`miniProgressTrack`），设计本意「解锁态收起也留一条进度线」，但用户读作白条；已改为只在清屏模式保留。
   探针复测见 §3。若用户在**清屏模式**下仍看到该线属预期，请反馈再议。
2. ~~横屏偶发「屏幕中央两条竖线、其他 UI 全不见」~~（2026-12-02 用户实报；模拟器与真机多轮均未复现，
   **2026-12-12 用户确认已解决**）。取证通道仍保留在 Debug 构建里（抓帧默认关闭，`-frameRing` 才开），
   排查链见 §3 与 `docs/agents/conventions-player.md` 末节。历史记录：模拟器全套
   探针（test01–test12，1140 张收起态抓帧）都没有出现。已埋三条取证通道（详见
   `docs/agents/conventions-player.md` 末节）：收起态 `hidden leftover` 一行审计、0.4s
   `hiddenWatch` 变化巡检、`DebugFrameRing` 每 0.5s 抓一帧（视频层不进图，只剩 UI 墨迹）并带
   「中心两条竖线」判据；另有视频层被挤成细条的 `videoFrame degenerate` 日志。
   **2026-12-02 真机一轮（约 50s 横屏 + 多次滑动）未出现**，104 帧抓帧无命中。取证通道保留在 Debug 构建里
   但**抓帧默认关闭**（用户 2026-12-02 明确「不喜欢 App 在后台一直截图」）：需要复现时用
   `-frameRing` 启动才抓帧；`player-dbg.log` 仍默认写（超过 4MB 自动重开），`-noDbgLog` 可关。
   若真出现，最可能的候选仍是 `playPauseButton`（暂停双竖条正好在屏幕正中）。
3. **浏览页「有时原生有时 web」**（A4）：已实测站点走 `history.pushState`，方案见
   `docs/agents/conventions-browser-downloads.md` 与本轮记忆；**2026-12-28 已修复多入口路由去重，实际站点/真机待验**。
4. **手势残余边界**（可接受）：长按识别前位移已由 44pt 降至 12pt 以减少慢拖误触；极慢拖与微小漂移仍不可完全区分，真机待验。
5. **架构评审剩余 2 项**：⑩ 播放器测试接缝、④ 浏览页路由（即第 3 条）；另有 3 个尾巴见 §7。
6. ~~iOS 首次进站年龄门不显示~~（2026-12-04 用户实报；Mac 已修一类成因，**2026-12-12 用户确认 iOS 已解决**）。
   若日后复现，抓 `BROWSER: ageGate scan/unhide/clicked` 与 `adClean ageGateKept` 日志。历史记录：Mac 探针排除了
   视口裁切；已修的成因是广告词表删掉年龄门正文（见 §3）。剩余可能的差异是「弹窗节点在 30s 观察窗之后才出现」
   或「站点按 UA 发了另一套 DOM」（`AgeGateScript` 的 MutationObserver 会补扫，30s 定时器停掉不影响）。

## 5. 已确认决策（无需再议）

- 磁盘是「是否已下载」的唯一账本；SQLite 里的 `downloaded/folder` 只是镜像，删除后由
  `reconcileDownloadedMirror` 回写。
- 集号在任务出生点钉住（`task.sort` / `episodeSort`），不再用「第NN集」字符串反查。
- 播放页锁竖屏 + 容器自转全屏；单播放器常驻；手势阈值只在 `PlayerTouchTuning`。
- 无障碍 / Dynamic Type **不做**（用户 2026-11-21 指令）。
- 字体不内置（保持系统字体，接受 ≤4pt 偏差）。
- **文档单一来源**（2026-11-23）：状态进本文、功能进 AGENTS/源码、规则进 AGENTS/`docs/agents/`、
  过程进 `.agent-memory/`；其余地方只放指针，**记忆里禁止写当前状态**。

## 6. v1 边界（不要主动扩）

- 不做 iPad / 系统级横屏 / Mac Catalyst（触发时另立专项）
- 不做多播放器池、不做本地推荐算法（❄️ 冻结，接入点 `PlaybackQueueService.resolveNext/Previous`）
- 不改 Python 侧（除非用户点名；2026-11-14 同步过一次下载逻辑）
- 不往页面加 `designFrame` 裸坐标（只允许 `DramaDetailView` 骨架页；播放卡片用 Auto Layout）

## 7. 下一步

- 由 owner 在 iPhone 与 Mac 完成签名、邮箱注册登录和收藏共享真机验收（见 §4）。

**主线：两平台共用一份逻辑（2026-12-12 起）**

| # | 事项 | 状态 |
|---|---|---|
| A | iOS 磁盘索引 / 数据库 / 海报缓存 / 浏览页脚本 / 收藏与追更 | ✅ 2026-12-12（见 §3） |
| B | iOS `DramaCache`（809 行）→ `SDDramaCache` | ✅ 2026-12-12（336 行适配器） |
| C | iOS `EpisodeActionsStore`（317 行）→ `SDEpisodeActions` | ✅ 2026-12-12（150 行适配器） |
| D | iOS 站点接口 `DramaAPI`（460 行）→ 核心 `SDDramaSession` | ✅ 2026-12-12（275 行适配器；真实站点探测通过） |
| E | 封面收割器合并（iOS 与 Mac 各一套） | ✅ 2026-12-12（共享脚本 + 绑定算法；真实站点收割通过） |
| F | 运行时回归：已下载列表 / 播放定位 / 收藏追更 / 封面缓存 | ✅ 真机确认续播位置、已下载列表、下载、剧集页封面；模拟器夹具过「我的」四分类；datatest 覆盖 Store 写入；仅删集同步/点赞收藏/重启持久化未逐项点验 |
| H | iOS 下载管线 → 核心引擎 | ✅ 2026-12-12（布局可注入；Apple 测试流 181 片 + iOS 真机/Mac App 下载均通过）；UI 任务队列按设计不迁 |
| G | 修 iOS 冒烟工具：iOS 源码已依赖两个共享包，不能再按文件列表直编 | ✅ 2026-12-12（`build.sh` 一条命令编出全部 9 个工具；见 §3 深夜段） |

**架构评审 10 项**（用户 2026-11-23「都做了」，逐项提交）：

| # | 事项 | 状态 |
|---|---|---|
| ① | 手势仲裁一个主人 | 阈值/判据 ✅；begin/changed/ended 串成状态机待做 |
| ② | 下载账本一个索引 | `SDEpisodeIndex` + 镜像回写 ✅（2026-12-12 索引进共享包）；启动清理并入、时间/行为聚合待做 |
| ③ | 集身份（`task.sort`） | ✅ |
| ④ | 浏览页路由一个策略 | ✅ Mac 2026-12-11（剧集链接双入口 + 去重 + Web 开关）；iOS 真机待验 |
| ⑤ | 底部栏可见性一个状态 | ✅（下载页已上报） |
| ⑥ | 下载态 / 选集格一份 | ✅（派生 + 样式判据） |
| ⑦ | 卡片快照一个值 | ✅（`refreshKey`） |
| ⑧ | 图标坐标一份 + 删死图元 | ✅（458 → 128 行；三处重复坐标仍待合并） |
| ⑨ | 半屏/二级页零件统一 | 选 m3u8 ✅；设置页站点编辑框例外待定 |
| ⑩ | 播放域可测接缝 | ✅ 2026-12-11 PlayerCore 独立包：手势/倍速/片尾/seek 锁/姿态 6 类判据下沉 + 22 单测；iOS BUILD 通过 |

顺序：A–E、H 已完成，共享主线收口，F 主要路径已验；剩下的是可选项（架构评审 ①②⑧ 尾巴、Mac 功能对齐 C4/C5/D/F）。
架构评审剩 ① 手势状态机、② 启动清理聚合、⑧ 三处重复坐标合并（均低优先，用户逐项拍板后排期）。

**等用户配合的几件事**：~~横屏「偶发两条竖线」~~ 与 ~~iOS 首次进站年龄门~~ 均已 2026-12-12 确认解决（见 §4）。
仍悬着的是用户本机 Xcode 打包曾报 `actool … AppIcon … "thinned"` + `Command Ld failed`，待确认是否仍复现；
Mac 侧还有三项要开 App 点验：设置页六组、剧集页封面/收藏手感、Dock 图标显示（见 §3）。

## 8. 不要回退的坑（一句一条，细节在 AGENTS）

- 进度条贴播放器视图底边（770−4）；防误触靠**下移选集胶囊**，别再上移进度条。
- 清屏按钮图标 = 外框 + 两枚相对/相向箭头；不要退回「变金表达状态」。
- `CAGradientLayer` 径向渐变 `start/end` 必须两轴各差 0.5，否则整块实色。
- 全屏控制层收起时**不要**再留 2pt 细线（只在清屏模式留，2026-12-02 用户实报白条后改）；`playPauseButton`
  必须淡到 0（`visApply` 对账）。
- 「更多」浮层打开必须让右栏（锁定/音量）淡出：卡片右缘必然压过锁定钮一半（`setSideColumnSuppressed`）。
- 抽屉类按钮先 `keepVisible()` 再开抽屉，否则控制层会盖回抽屉上。
- 删除路径必须回写下载镜像；磁盘是唯一真相。
- 冒烟固定 `SMARTDOWNLOADER_DIR=iOS/smoke/out/...`（`/tmp` 是软链会假失败）。
- 卡片刷新只认 `PortraitCardModel.refreshKey`，别再手工加缓存键。
