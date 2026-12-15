---
date: 2026-12-11
session: session-5ae76cef-43a8-4214-9d8e-97b587b29126
task: Mac 剧集页按网页版重做（深色 + 封面模糊背景 + 导航页）
status: done
tags: [mac, drama, cover, webkit, ui]
files: [mac_app/SmartDownloaderMac/DramaDetailView.swift, mac_app/SmartDownloaderMac/DramaDetailViewModel.swift, mac_app/SmartDownloaderMac/MacDramaCover.swift, mac_app/SmartDownloaderMac/SmartDownloaderMacApp.swift, SwiftDownloadCore/Sources/SwiftDownloadCore/DramaAPI.swift]
---

# Mac 剧集页按网页版重做（深色 + 封面模糊背景 + 导航页）

## 目标

用户报「剧集页拿不到 coverimage、点心形没反应」，并给了站点网页版剧集页截图：
「按这张图来做，注意 coverimage 不仅是剧集封面，还是整个剧集页的背景+模糊」；
随后追加两条约束：「上面的 icon 和下载等动作要保留」「剧集不能是浮窗，要能导航过去」。

## 结论先行

做成了：剧集页改深色 + 品红 CTA，封面同时做整页模糊背景与左侧海报；从 `paperModal` 浮窗改成
内容区 overlay 的导航页（侧边栏留左侧、返回回原页、浏览页 WKWebView 保持挂载不重载）；
顶栏保留 返回/刷新/收藏/下载全部，按钮行 一键下载/播放/分享。
两个缺陷都定位到根因：封面是「接口字段读错 + 图床密文」双因，收藏是「描边形状 Button 的命中区」。
编译通过、App 内日志实证封面收割与二次命中缓存；视觉与点击手感待用户点验（不截图自验，浏览页截图是硬禁）。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 封面走隐藏 WKWebView 收割 + canvas 导出 | 图床 pic.* 下发密文（curl 200 + image/png 头，字节非图片），URLSession 必败；站点 JS 解密成 blob 后 canvas 才拿得到 | 逆解密算法（iOS 侧试过 AES 常量与重复 XOR 都不对）、AsyncImage 直连 |
| 收割判据：排除 class 含 blur 的图 + 要求竖版 + alt 命中 | 同页有两张同源 img：铺满整页的模糊背景（面积最大）和海报位；按面积挑会存下一片糊 | 沿用 iOS「可见面积最大」单判据 |
| JS 先只认竖版，第 5 轮才允许宽图 | 页面加载早期只有品牌 banner（440×126，alt 也是站点名会命中剧名），会把它当封面存下来 | 直接取第一个 coverData |
| 剧集页用 overlay 而不是 switch 换内容 | 浏览页 WKWebView 保持挂载，返回不用重新加载；且侧边栏天然保留 | NavigationStack push（Mac 侧没有现成栈）、继续用浮窗 |
| 收藏从描边形状改成圆形图标按钮 | `.stroke()` 的 Shape 只有描边路径算命中区，16pt 的心几乎点不到 | 保留心形、加大 frame（命中区仍受形状限制） |

## 踩坑

- **接口字段名全读错**：旧代码读 `cover` / `intro` / `tags`(String) / `episode_count`，真实键是 `cover_img` /
  `description` / `tags`(数组) / `total_serial`。表现就是「没封面、没简介、没标签」，不是接口挂了。
  排查入口：`MAC_DBG [CHECK] fetchInfo meta` 那一行。
- **stdout 重定向到文件是全缓冲**：`open ...app` 启动后 print 要攒满 4KB 才落盘，看起来像「刚操作了但日志什么都没有」，
  连 `===== launch` 分隔行都迟迟不出现。修：`MacDebugLogMirror` 里 `setvbuf(stdout, nil, _IONBF, 0)`。
- **隐藏 WebView 必须挂进真实窗口**：离屏/无窗口的 WKWebView 不渲染，站点懒加载与 blob 解密都不跑；用 alpha 0.01 的离屏窗口绕开。
- **验证脚本别自己造 JS**：从 Swift 源码里抽同一段 JS 跑探针时忘了 Swift 多行字符串的 `\\` 转义，直接 JS 语法错误；
  抽源码验证时要模拟同样的转义处理。

## 未完成 / 下一步

- [ ] 用户点验：深色页实际观感、封面模糊背景强度、顶栏 4 个图标、选集格下载/重试/删除右键菜单
- [ ] 收藏点击后的「我的」页收藏分类联动（本次只保证写入 drama_favorites）
- [ ] 剧集页现在是 overlay，侧边栏点击会关掉剧集页；如果用户想要「返回栈」（连续点几部剧再逐级退）需要另加路径栈

## 可复用经验

- 「页面里没有图」先分两层查：数据层字段名对不对（日志打 meta）、渲染层能不能拿到字节（密文/防盗链）。
- SwiftUI 里用 `Shape.stroke()` 当按钮图标时，命中区等于描边本身，必须把 `contentShape(Rectangle())` 放进 label 里。

## 续做（同日第二轮）

- 选集格加「新」角标：核心模型 `SDCachedEpisode` 补 `isNew`（接口 `is_new`），`drama_episodes.is_new` 列本来就有，
  补上写入与读取；实测剧 4768 八集全 true 正常落库。
- 修「收藏后我的页不显示」：剧集页改成 overlay 后，「我的」页不再重新 onAppear；App 根加 `dataRevision`，
  剧集页关闭时 +1，`MacProfileView` 监听后重读。
- 排查发现：用户把设置页「打开 Web 剧集页」开成 **ON**，所以浏览页点剧集会留在网页、根本不进原生页。
  这是设置语义不是 bug——要进原生剧集页得关掉该开关（或从「我的/下载」点条目进）。

## 续做（同日第三轮：布局返工）

- **症状**：用户看到剧集页只剩「简介 + 剧集选择」，顶栏/海报/剧名/按钮全不见。
- **取证**（不截图，只打 GeometryReader 日志）：root 高 1349 而容器 728；content global y=-224.5；
  hero global y=-218.5。结论是两层：① ScrollView ideal 高度 = 内容高度，不钉死会把窗口撑高；
  ② 顶栏放在 ScrollView 外的 VStack + ZStack 里，滚动内容被排到视口上方 ~250pt。
- **修法**（标准组合）：`GeometryReader { page in ScrollView { … }
  .safeAreaInset(edge: .top) { header }.frame(width: page.size.width, height: page.size.height) }`。
  复测：页 1012×728 @ (168,32)、内容 y=86、海报 y=96。
- 教训：SwiftUI 里「固定页头 + 滚动内容」不要手拼 VStack+ZStack，用 `safeAreaInset`；
  任何内含 ScrollView 的页面，页根都要 GeometryReader 钉尺寸，否则窗口会跟着内容长。

## 续做（同日第四轮：背景模糊）

- 用户反馈「背景图的模糊和我想要的不一致，背景图都看不见了」。
- 原因：模糊 46pt + 整体黑蒙层 0.55 + 纵向渐变顶到 0.92，三层叠成一坨黑。
- 改为：模糊 24pt、scaleEffect 1.18（模糊后不留软边）、去掉整体蒙层，
  渐变只在底部加重（0→0.06 / 0.38→0.18 / 0.72→0.62 / 1→0.86），上半页留给封面本身。

## 续做（同日第五轮：背景按站点 CSS 复刻）

- 自己拍脑袋调模糊/压黑了三轮（24/34pt 模糊、30/45/58% 压黑），用户始终说「太亮/不对」。
- 用户提示「你看下他的 css 不就清楚了吗」——用隐藏 WKWebView 读 computed style，拿到真实栈：
  1. 底图 `<img class="h-full w-full scale-110 object-cover blur-[8px]">`
  2. `bg-gradient-to-r from-[#111111] via-[#111111cc] to-[#11111199]`（**左→右** 1.0/0.8/0.6，不是竖向！）
  3. `absolute inset-x-0 bottom-0 h-[20rem] bg-gradient-to-t from-[#111111] to-transparent`
  4. 页面底色 `#111111`（不是纯黑）
- 按这套复刻后用 PIL 模拟合成，与用户给的参考截图同区域亮度：模拟 32.5/31.0/29.6 vs 参考 35.3/30.3/28.2，基本吻合。
- 教训：**对齐网页观感别靠猜参数，直接读站点 computed style**；CSS 的渐变方向、色值、单位都能一次拿全。

## 追加（2026-12-12）已下载集删除按钮 + 猜你喜欢

### 结论
- 已下载集右上角有红色圆形 `xmark` 角标（圆心压在格子角点上，20pt → offset 10/-10），点击弹确认框，确认后才真删（文件 + `SDDramaCache.markNotDownloaded` + 清下载快照）。之前 `requestDelete` 只改内存，刷新即复活。
- 剧集页新增「猜你喜欢」横向卡片（10 部，海报 116×155 + 剧名 + 播放量 + 完结角标），点卡同页切剧，返回键逐层退栈。

### 关键决策
- 推荐数据**只能从网页 DOM 收割**：加密 App 接口 `drama/detail` 的 `api_detail` 里没有 `related_list`（键已 dump 确认）。做法与封面同路——隐藏 WKWebView 开剧集页 → `scrollTo(bottom)` 触发懒加载 → 按 `a[href*="/drama/detail/"]` 取卡片 → canvas 导 200×267 JPEG（`object-fit: cover`）→ `SDDramaCache.saveRelated` 写 `drama_related`。
- 卡片文案从 `innerText` 拆：实测 `11W播放 时间停止` / `完结5.8W播放 杭州…`，正则剥 `完结|连载|更新至…` 与 `([\d.]+[Ww万]?)\s*播放`。
- 删除角标挂**格子 Button 外层 overlay**：SwiftUI 按钮套按钮时内层收不到点击。
- 切剧必须 `.id(box.id)` 重建页面，否则 `@StateObject` 复用旧 ViewModel 页面停在上一部。
- Mac 工程是**显式 pbxproj 文件清单**（非 folder-sync），新 Swift 文件必须手动加 PBXBuildFile/PBXFileReference/group/Sources 四处。

### 踩坑
- `DramaCacheService.markNotDownloaded` 不存在 → 核心类型名是 `SDDramaCache`。
- 首交 `requestDelete` 注释写着「核心暂无 unmark API」，实际留下了「删了刷新又回来」的 bug，用户点删除才暴露。

### 未完成
- 用户尚未目视确认：删除角标位置/红色识别度、猜你喜欢卡片视觉与返回栈手感。

## 追加 2（2026-12-12）封面/元数据「一次缓存，处处可用」

### 结论
- 新增 `MacDramaPoster`（MacDramaCover.swift）：全 App 封面唯一入口。`cached(site:dramaID:)` 按 `sha256(site#dramaID)` 直接算本地文件（不查库、不存路径），`fillMissing(keys:onChange:)` 串行补收缺图，一张一回调。
- 「我的」页四类卡片封面改读本地文件 + `NSImage(contentsOf:)`。原来 `AsyncImage(remote)` 双重错：远链是密文（200 + image/png 头但非图片字节）、AsyncImage 走 URLSession 读不了 `file://`。
- 标题/简介/标签/集数本来就在 `drama_cache`（`SDDramaCache.rows(for:)` 批量读），未新增缓存。

### 关键决策
- 封面路径不进库：文件名由 `site#dramaID` 哈希决定，剧集页收割一次即可被任何列表页复用；15 天 TTL 过期由 `validURL` 顺手删。
- 补收只针对**当前分类、最多 6 部**（每次「追更」列出全部缓存剧，全补等于后台开一排隐藏窗口）。

### 踩坑
- `defaults write com.firefish.smartdownloader.mac Settings.launchTab -int 2` 可让 App 启动落在「我的」，验证完要 `defaults delete` 还原（默认 browse）。

### 未完成
- 用户尚未目视确认收藏/追更卡片封面。

## 追加 3（2026-12-12）猜你喜欢点卡进错剧：站点卡面与 href 不同源

### 根因（实证，不是猜）
- 站点详情页「猜你喜欢」= 服务端渲染一份 + 客户端再绑一份，两份**可以是完全不同的剧**：
  同一张卡上文字/海报是 A 剧，`href` 指向 B 剧。实测卡面「姨见钟情」的 href 是 `/drama/detail/4665/`，
  而 4665 经接口与详情页双重确认是「神豪外挂」；同一页面另一次读取则是「姨见钟情→4710」。
  连读 3s 不变、14s 采样恒定 → 不是瞬时竞态，是持久错配。
- 我们原来按 href 取剧号、按卡面取标题/封面 → 点开就是另一部剧（用户实报，日志里 tap/ fetchInfo 成对可见）。
- iOS 没这问题是因为它走 `api/playlet/play` 的 `related_list`；本站该响应里已**没有** `related_list`
  （api_detail 键名实证），所以 iOS 推荐区实际是空的，自然点不出错。

### 修法
- 主路径改抓**标签列表页** `{site}/tag/{剧自己第一个标签}/`：id ↔ 卡面标题 ↔ 海报三处自洽
  （抽 4 张进详情页核对 h1 全部命中），一次窗口即可拿 10 张，还顺带解决封面来源。
- 兜底路径（老缓存行没 tags）：仍抓详情页「猜你喜欢」，但剧号必须由 `playlet/play` 按剧号查回剧名
  （新增 `SDDramaSession.fetchNames`，只查名不写库）与卡面文字对齐才用，对不上就丢卡，**不再退回 href**。
- 清空 `drama_related` 旧快照（已备份 `/tmp`），避免用户点到历史错配；每部剧重新打开时自会重收。

### 踩坑 / 教训
- 「卡面可见内容」和「链接指向」不同源时，**用户认的是卡面**：以卡面为锚去查权威剧号，而不是反过来。
- 探针文件坑：Swift 里 `let start` 与 `func start()` 同名会在方法内命中方法本身（报 `() -> ()` 不能当 String）。
- 改推荐数据源后必须核对**落库行**（id/title/cover/播放量与详情页一致），只跑通日志不算验证。

## 追加 4（2026-12-12）设置图标换齿轮 + 设置页「清空缓存图片」

### 做法
- 设置图标：原来是「中心圆 + 8 条放射短线」（像太阳/加载），改成真齿轮剖面——
  8 枚梯形齿（齿顶 7.4k / 齿根 5.7k，齿顶与齿间都走圆弧）+ 轴孔圆；仍是纯描边路径，
  侧边栏与「我的」页右上角共用 `PaperSidebarSettingsShape`，两处一起变。
- 新增 `MacCacheCleaner`（mac_app 新文件，需手工进 pbxproj 四处）：清 `covers/*.jpg` +
  WKWebView 磁盘/内存/离线缓存；**不清 cookie/存储**（清了要重新登录，那属于账号状态）。
  清完调两个收割器的 `forgetHarvested()`，否则本次运行再进剧集页不会重新收割、图永远回不来。
- 设置页加「缓存」分组：`剧集封面 131 张 · 4.7 MB` + 红字「清空缓存图片」→ confirmationDialog →
  清完在分组里回一行「已清理 N 张封面（X MB）与网页缓存」。

### 验证方式
- 自绘图形不靠猜：把 `PaperSidebarSettingsShape` 单独渲染成 PNG 看了眼（这不是网页截图，允许）。
- 清缓存用 `-clearCacheNow`（DEBUG 启动参数）无人值守跑：131 个文件 / 4.8 MB → 清后 0 个，
  日志 `[Cache] 清空封面` / `[Cache] 清空网页缓存 types=3` / `[Debug] -clearCacheNow 完成` 齐全；
  测完从 `/tmp/covers_backup` 恢复，用户缓存没损失。

### 踩坑
- 新 Swift 文件必须手工进 pbxproj 四处（PBXBuildFile / PBXFileReference / group children / Sources），否则 `cannot find X in scope`。

## 追加 5（2026-12-12）设置页「下载目录」可点击选择

### 做法
- 核心 `SDDownloadEngine`：新增 `customDownloadsDir` / `setCustomDownloadsDir(_:)`（UserDefaults 键 `sd.downloadRoot`），
  `downloadsDir()` 取值顺序 = 环境变量 `SMARTDOWNLOADER_DIR` → 用户自选 → 默认 `~/Downloads/tx`。
  自选路径**限用户主目录内**（与 Python 版安全检查同口径），非目录/越界返回原因字符串；设置时顺手建目录。
- 设置页：把原来「关于」里只读的下载目录挪到「下载管理」并改成可点行 → `NSOpenPanel`（只能选文件夹、可新建），
  生效后行内显示 `~/…` 短路径 + 提示行；已自选时额外给「恢复默认位置」；路径太长中间截断。
- 改动只影响**之后的新下载**：已下载的剧还在原目录（`seriesDirectory` 在下载时按当时根目录算），说明写进 footnote。

### 验证
- `-downloadDir <路径|default>`（DEBUG）验证：`~/Downloads/tx-自定义` → 日志「已设置」、设置页 onAppear 回显新路径、目录被创建；
  `/tmp/不该允许` → 日志「拒绝主目录之外的路径」。测完 `-downloadDir default` + 删测试目录恢复。

## 追加 6（2026-12-12）下载目录不可用检测与临时回落（/grilling 三轮定案）

### 定案（用户逐轮拍板）
1. 目标目录不可用 → **自动回落到默认目录并继续下**，但**不静默**（任务/页面要标明）。
2. 已下载内容在缺盘时：标记「位置不可用」，记录保留，不自动删除、不自动重下。
3. 可用性判据：存在 && 是目录 && 可写（isWritableFile，必要时真写 `.sd-write-test` 再删）&& **卷 UUID 与设置时记录一致**。
4. 所有依赖下载根目录的地方统一走 `downloadsDir()`（= 现状的 effective），带 2 秒缓存；设置变更/回到前台失效。
5. 提示通道：下载页顶部细横幅（可关，本次运行不再提示）+ 设置页红字；不做系统通知、不弹模态。
6. 回落是**临时**的：设置里的路径不动，磁盘接回来自动恢复。
7. 允许选 `/Volumes/<卷>`（移动硬盘/SMB），其余系统位置仍拒绝。
8. 回落目录撞同名剧集**续用同一目录**（命名已幂等）。
9. UI 先只标「不可用 + 说明原因」，一键重下/迁回不做（进 HANDOFF 待办）。
10. 取不到卷 UUID（网络卷）→ 退化成「存在+可写」，设置页小字注明。
11. 启动异步探一次盘；横幅关闭只影响本次运行。

### 落地
- 核心 `SDDownloadEngine`：`SDDownloadsDirStatus`（configured/effective/isFallback/reason/uuidAvailable）+ `downloadsDirStatus()`（2s 缓存）
  + `invalidateDownloadsDirCache()` + `isAllowedDownloadsLocation()` + `setCustomDownloadsDir` 记 `sd.downloadRoot.uuid`；
  `downloadsDir()` 语义改为「实际生效目录」，设置页展示配置值另取 `customDownloadsDir`。
- 剧集页：`EpisodeDownloadPhase` 新增 `.unavailable(String)`，VM 用 `unavailableReasons[sort]`，对账时「记录有 folder、文件不在、当前在回落态」→ 第三态；点它弹提示不重下。
- 下载页：顶部横幅（原因 + 现在存哪 + 「另有 N 集在没接上的位置」，`SDDramaCache.recordedFoldersMissingCount()` 后台统计）。
- App 启动探一次、`didBecomeActive` 再探一次（插拔盘立即生效）。

### 验证（都是真跑，不是推断）
- 模拟缺盘（UserDefaults 直写 `/Volumes/FakeDisk/tx`）：日志 `[DownloadDir] 回落 … reason=位置不存在（外接盘可能没连接）→ ~/Downloads/tx`，
  设置页 `fallback=true`，下载页 `statusFallback=true` + `记录里缺文件的集数 missing=4`。
- 第三态：临时把 4768 第 3 集记录指到假卷 → `磁盘对账 ep=3 downloaded=false` + `位置不可用集数=1 reason=…`。
- 清理：数据库行/偏好全部还原，重启后日志 `fallback=false`、`effective=~/Downloads/tx`。

### 踩坑
- 第一次验证第三态失败：选的那集在回落目录里**真的有文件**，磁盘扫描认为它「在」，自然不会判不可用——验状态要挑磁盘上确实没有的集。
- 并行启动两个 App 实例时日志会交叉缺失（同一个日志文件），验证前先 `pkill` 干净。

## 追加 7（2026-12-12）同剧名不同季互相串已下载集

### 现象
用户实报「有五个姐姐的我 S01 没下载却显示下载了几集」。磁盘上只有 `tx/有五个姐姐的我/S02/ep08-10.mp4`。

### 根因
`SDEpisodeIndex.downloadedSorts(seriesName:)` 把 `<stem>/` 下**所有** `S\d+` 目录都扫了，
而「X」与「X第二季」剥季号后 stem 相同（共用剧目录，季信息只在 S01/S02 子目录里），
于是第二季下过的集被算到第一季头上。返回的集号直接决定选集格 done 态与「已下载✓」。

### 修法
`downloadedSorts` 用 `seasonNumber(fromSeriesName:)` 算出本剧季号，只扫同名季目录
（`seasonNumber(ofDirectory:)` 解析 S01/S1/s2；兼容零填充与否）。
加日志 `[Index] downloadedSorts name=… season=S… sorts=[…]`，一眼可核对。

### 验证
- 3445「有五个姐姐的我」→ `season=S1 sorts=[]`（修复前会是 [8,9,10]）
- 3935「有五个姐姐的我第二季」→ `season=S2 sorts=[8, 9, 10]`（没被修坏）

### 教训
凡「按剧名找目录」的地方都要显式带上季号——剧目录是 stem 共享的，季只在下一层。

## 追加 8（2026-12-12）已下载列表里的 mock1…mock8 从哪来的

### 现象
用户实报「已下载有 mock 数据」。磁盘上 `~/Downloads/tx/mock1…mock8`，各含 `playlist.m3u8` + `seg_000000.m4s`，
被 `SDLibrary.scan()` 当 HLS 条目列进「已下载」。

### 根因
`QueueTests`（队列并发用例）内部真跑 Engine 落盘，但**没有把下载根指到临时目录**——
不带 `SMARTDOWNLOADER_DIR` 就写进用户真实 `~/Downloads/tx`（每跑一次单测就多 8 个）。
`EngineSaveTests` 早就做了 env 隔离，QueueTests 漏了。

### 修法
QueueTests 加 setUp/tearDown：临时目录 + `setenv("SMARTDOWNLOADER_DIR", …)` / `unsetenv` + 清理；
顺手删掉用户目录里已生成的 mock1…mock8。

### 验证
- 跑完 34 个用例后清点 `~/Downloads/tx`：测试前 12 个目录，测试后仍是 12 个，无 mock 目录再生。
- 34 tests / 0 failures。

### 教训
「测试产物跑进用户真实数据」这类问题只有**比对跑前跑后的真实目录**才能发现；
跑单测前先确认用例有没有用 env 隔离落盘。
