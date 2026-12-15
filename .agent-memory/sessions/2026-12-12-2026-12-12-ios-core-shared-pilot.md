---
date: 2026-12-12
session: session-5ae76cef-43a8-4214-9d8e-97b587b29126
task: iOS 接入 SwiftDownloadCore（第一刀：磁盘索引与命名规则）
status: done
tags: [refactor, ios, core, shared-package]
files:
  - SwiftDownloadCore/Sources/SwiftDownloadCore/Engine.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/Library.swift
  - iOS/SmartDownloader.xcodeproj/project.pbxproj
  - iOS/SmartDownloader/Downloads/Downloader.swift
  - iOS/SmartDownloader/player/PlaybackQueueService.swift
---

# iOS 接入 SwiftDownloadCore 共享包（第一刀：磁盘索引）

## 目标

iOS 与 Mac 的公共逻辑长期各抄一份（数据层/接口/引擎/索引/偏好），同一 bug 两边各修一次。本轮先做最小切口：
让 iOS 依赖核心包，并把「哪一集下过了」的判定换成核心里已修好季号问题的 `SDEpisodeIndex`。

## 结论先行

- iOS 工程已接入本地包 `SwiftDownloadCore`（`../SwiftDownloadCore`，与已有的 `../PlayerCore` 同一套写法），模拟器构建通过。
- 删除 iOS 自抄的 `DownloadedEpisodeIndex.swift`（76 行），两处调用（Downloader / PlaybackQueueService）改走 `SDEpisodeIndex`。
  附带收益：iOS 从此也带季号判定，与 macOS 今天修的「S01 显示 S02 已下载」对齐。
- 核心包首次被 iOS 编译，暴露并修掉一处 macOS-only API（`homeDirectoryForCurrentUser` 在 iOS 不可用）。
- **未做真机/模拟器运行验证**，只到「双端构建通过 + 核心 34 测试全过」。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 先接索引，不动数据层 | 改动面最小，同时验证「iOS 能不能依赖核心包」这个前提；还顺手修一个很可能在 iOS 上活着的 bug | 直接搬 DramaCache/DramaAPI（风险大，且要先解决 schema 兼容） |
| iOS 侧保留 `seriesDirectory`/`sanitizeTitle` 等命名函数 | 与核心实现逐字一致，切索引即可，不必同时改下载落盘 | 一次把命名规则也换掉（同一轮改动太多，难定位回归） |
| 核心 `SDEpisodeIndex` 补便捷接口（`scan(seriesName:)`、`folderNamesBySort`、`playlistsBySort`、`isEmpty`） | 让 iOS 调用点零改写；接口小、实现仍是核心内的扫描/去重规则 | 在 iOS 里写 extension 包一层（等于把知识留在 App 层） |
| 无标签剧的 `isAllowedDownloadsLocation` 分支 | 核心要在 iOS 编译，`userHomePath` 需按平台取值 | 把该函数整体 `#if os(macOS)` 掉（Mac 设置页要用，iOS 也需要编译通过） |

## 踩坑

- **iOS 首次编译核心包**：`FileManager.homeDirectoryForCurrentUser` 在 iOS 不存在 → 核心 `Engine.swift` 编译失败。
  对策：抽 `userHomePath` 用 `#if os(macOS)` / `NSHomeDirectory()` 分支。
- **冒烟工具（iOS/smoke）现在是坏的**，与本次改动无关但被放大：`SMOKE_DEPS` 里的
  `player/PlayerGesturePolicy.swift`、`PlayerTouchTuning.swift` 早已不在该路径（player 域改过结构）；
  且 `Downloader.swift` 现在 `import SwiftDownloadCore`，`swiftc` 直编需要额外链接共享包。
  本轮只从 AGENTS.md 的 deps 里删掉已删除的索引文件，冒烟链路需要单独一轮修。
- 删文件必须同时清 pbxproj 四处引用（iOS 工程是显式文件列表，不是 folder-sync 自动收）；
  包引用要加 6 处（PBXBuildFile / Frameworks phase / packageProductDependencies / packageReferences /
  XCLocalSwiftPackageReference 段 / XCSwiftPackageProductDependency 段）。

## 第二刀（同日）数据层：iOS DramaDatabase 变薄适配器

- 先用脚本**逐表逐列比对**两侧 schema：7 张表建表列全一致，`dramaColumns`/`episodeColumns` 提升列也全一致
  （核心 `DramaDatabase.swift` 顶部注释本来就写着「与 iOS schema v4 逐字一致」，现在有机器比对为证）。
- 于是 iOS `DramaDatabase`（444 行）改成 229 行适配器：`open()` 走 `SDDramaDatabase.open()`，
  保留原有 `bind/text/execWrite/fail/transaction` 形状（161 处调用点零改动），
  只留 iOS 独有的「旧 UserDefaults → SQLite」搬迁。
- 坑：第一次切多了，把 `LegacyRecord` / `legacyLikedPrefix` / `legacyMigratedKey` 一起删掉 → 编译报一串
  `cannot find type 'LegacyRecord'`。搬迁块与这些声明是连在一起的，切文件要按「函数块」而不是按行号猜。
- 运行时验证：把真实 Mac 库复制到 /tmp，用核心源码跑探针 → `user_version=4`、36 部剧/84 条推荐/215 集可读、
  `SDDramaCache.load` 正常。iOS 构建通过（未真机运行）。

## 第三刀（同日）海报缓存与剧名归一化进核心

- 新增 `SwiftDownloadCore/PosterCache.swift`：
  - `SDPosterCache`：`site#dramaID` SHA256 键控、15 天有效期、落盘（可 `overwrite:false`）、占用统计、清空；
    各平台只注入 `Config(root:fileExtension:)`（Mac = Application Support/…/covers + jpg，iOS = Caches/DramaCovers/v2 + img）。
  - `SDTitleMatch`：剧名归一化（去空白/标点、小写）+ `firstMatch(candidates:wanted:used:)`。
- Mac：`MacCoverCache` 从自带哈希/TTL 的 100 行缩成 40 行委派；`MacDramaRelated.titleKey` 与卡片匹配改用 `SDTitleMatch`。
- iOS：`DramaCoverCache` 的目录/文件名/有效期/写入全部委派（保留自己的 URLSession 兜底 `fetch` 与 v1 遗留清理）。
- 验证：Mac / iOS 双端构建通过，核心 34 测试全过。**仍未真机运行验证封面与推荐绑定**。

## 第四刀（同日）浏览页脚本进核心

- `AdCleanerScript`（698 行）、`AgeGateScript`（367 行）从 `iOS/SmartDownloader/Browser/` 迁到
  `SwiftDownloadCore/Sources/SwiftDownloadCore/`，类型改 `public enum` + `public static let source`。
- Mac 工程里那两条跨目录引用（`path = ../iOS/SmartDownloader/Browser`）连同空 group 一起删掉；
  iOS pbxproj 里的两条文件引用也删掉。两端消费者补 `import SwiftDownloadCore`。
- 现在 Mac 只剩**一条**跨树引用：`PaperGlyphs.swift`（SwiftUI 设计文件），它不属于逻辑层，
  下一步要么并进纸本设计模块，要么保留——不该塞进不依赖 SwiftUI 的核心包。
- 验证：Mac / iOS 双端构建通过，核心 34 测试全过。

## 第五刀（同日）收藏存储进核心

- iOS `DramaFavorites`（74 行）改成 27 行适配器：`isFavorite/setFavorite/favoriteDramas` 全部委派给
  核心 `SDDramaFavorites`，调用点零改动（实例方法形状保留）。
- 顺带确认下一步的可行性：`DramaUpdateStore`（213 行）里 `states/recordSuccess/recordFailure/acknowledge/remove`
  与核心 `SDDramaUpdate` 一一对应，可直接委派；只有 `candidates()`（收藏 JOIN 缓存）是 iOS 独有，需要留一层。
- 验证：iOS 构建通过；核心 34 测试此前已过（本轮未改核心）。

## 未完成 / 下一步

- [ ] 在模拟器/真机实测一次「已下载列表 + 播放定位」是否与改动前一致（只验证了构建）。
- [ ] 修 iOS 冒烟工具：把核心包以模块方式链进去（`-I`/`-L` 或改 SMOKE_DEPS 全量），顺带修掉过期的 player 路径。
- [ ] 下一刀：剧数据层（`DramaCache`/`DramaDatabase`/`EpisodeActionsStore` → 核心 `DramaStore`），要先设计 iOS 旧库兼容。
- [ ] 之后：强类型接口解析下沉（能让 Mac 去掉爬网页拿推荐的兜底）、收割器合并、浏览页脚本显式模块化。

## 可复用经验

- 「让第二个平台接入共享包」要当成一次性验证：先接一个**无状态、路径规则类**的模块（本轮的磁盘索引最合适），
  构建过了再谈数据层迁移，否则会同时面对「包接不通」和「数据迁移不兼容」两类问题。

## 收尾：文档状态同步（同日）

- `HANDOFF.md` 新增「2026-12-12 共享包迁移」段（五块下沉 + 只验到构建），§1 与 §7 改成
  「两平台共用一份逻辑」主线：剩余 DramaCache / EpisodeActionsStore / DramaAPI / 收割器 /
  运行时回归 / 冒烟修复列成表；§3 的「已完成、待真机验证」补了迁移后的回归项。
- 顺手修了两处过期状态：§1 原写「Mac 真实站点联网未验」（实际 12-11 已端到端验），
  §7 ② 的索引名从已删除的 `DownloadedEpisodeIndex` 改为 `SDEpisodeIndex`。
- `TODO.md` 核对后打勾：C3（真实站点已验）、C6（Mac 浏览页路由）、E1（Mac「我的」四分类 + 筛选）、
  E3/E4（Mac 设置页）；C5 拆成「收藏已完成（待点验）/ 红边+角标未做」；标注 Mac 的 C4/D/F 在主线收口前暂缓。
- 命令：`git commit` 一次 `docs(handoff)`，未改代码。
