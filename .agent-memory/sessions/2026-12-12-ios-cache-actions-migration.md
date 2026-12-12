---
date: 2026-12-12
session: session-c37083e0-969c-46ec-b2b7-0f580e8b10bd
task: iOS 剧集缓存与集级行为数据接入 SwiftDownloadCore
status: done
tags: [refactor, ios, core, sqlite]
files:
  - SwiftDownloadCore/Sources/SwiftDownloadCore/DramaCacheService.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/DramaDatabase.swift
  - SwiftDownloadCore/Tests/SwiftDownloadCoreTests/DramaCacheServiceTests.swift
  - iOS/SmartDownloader/Drama/DramaCache.swift
  - iOS/SmartDownloader/Drama/EpisodeActionsStore.swift
  - iOS/SmartDownloader/Drama/DramaDatabase.swift
  - iOS/smoke/build.sh
  - iOS/smoke/datatest.swift
  - iOS/smoke/deduptest.swift
---

# iOS 剧集缓存与行为数据接入共享包

## 目标

iOS 与 Mac 的剧集缓存 / 行为数据各抄一份 SQL，同一 bug 要修两遍。本轮把最后两份自抄 Service
换成核心实现，iOS 只留模型映射与平台特有规则。

## 结论先行

- 核心补了 `saveEpisodeList`、`savePageMeta`、`chasingRows`、`detailFetchedAt`、`seriesIdentity(site:)`、
  `reconcileDownloaded(foldersBySort:)`；`markDownloaded` 改为 upsert；补 `SDDramaDatabase.transaction`。
- iOS `DramaCache` 809→336 行、`EpisodeActionsStore` 317→150 行，SQL 归零；核心 40 个 XCTest 全过，
  iOS 模拟器 BUILD SUCCEEDED。
- 模拟器灌夹具剧后「我的」四分类实测 `历史=1 收藏=1 追更=1 点赞=1`，无崩溃。
- iOS 冒烟恢复：新增 `iOS/smoke/build.sh`（共享包先编成模块），`deduptest 12/12`、`coretest --library` PASS。
- 新增 `datatest`（33 断言）覆盖写路径，并抓到一个真 bug：`saveDetail` upsert 排除了
  `api_detail` / `detail_fetched_at`，先被 `saveInfo` 建行的剧详情整包永远写不进去（已修 + 补单测，41 测试全过）。
- **真机验证**（2026-12-12，用户实测）：Xcode GUI 构建运行正常；续播位置、已下载列表两条写路径无问题。
- **未逐项确认**：删集同步、点赞/收藏进「我的」、杀 App 重开持久化；真实站点详情收割未跑。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 下载接口的集列表单独开 `saveEpisodeList` | iOS 的语义是「只更新名称/状态/时间 + 合并集列表」，`saveInfo` 会把 cover/intro/tags/episode_count 一起覆盖成空 | 直接复用 `saveInfo`（会丢 DOM 收割的封面/标签） |
| iOS 保留本地表键格式（带前导 `/`） | 旧 `local_actions` 数据就是这个形态；核心 `relativePath` 不带斜杠，直接换会让旧进度静默失联 | 跟核心统一（用户历史进度归零） |
| `markDownloaded` 改 upsert 进核心 | 下载回调可能早于集列表落库，原 UPDATE 在行不存在时静默丢镜像 | 保持 UPDATE、让调用方保证顺序 |
| 迁移钩子挂在第一次取库路径，且搬迁内部直接调核心 | 核心直连数据库不经过 `DramaDatabase.open()`，不补钩子会绕过旧 UserDefaults 搬迁 | 在每个 API 里手动调一次（重复且易漏） |
| 平台特异能力（追更行、详情抓取时间）补进核心 | 都是纯查询，Mac 之后也能用；比在 iOS 写 SQL 更符合单一来源 | iOS 保留 SQL（这次迁移就没意义了） |

## 踩坑

- **静态 let 递归自锁**：适配器取库路径时触发迁移，而迁移原本调用 `DramaCache.seriesIdentity` →
  又回到适配器 → 静态 let 正在初始化。对策：迁移里的身份查询直接走 `SDDramaCache`，不经过适配器。
- 核心没有 `transaction`，照搬 iOS `saveInfo` 时编译报错；补 `SDDramaDatabase.transaction`（与 iOS 同形）。
- `markDownloaded` 补建行后 `load` 仍返回 nil——不是行被过滤，是 `drama_cache` 主行还不存在；测试断言要按这个语义写。
- 模拟器 Device 数据丢失时 `simctl boot` 报 “cannot be located on disk”，直接 `simctl create` 一台新的；
  模拟器数据库在 `~/Library` 下，工作区沙箱里写会 `attempt to write a readonly database`。
- XCTest 结果要看 `swift test --filter <Suite>`，`swift test` 汇总只报 swift-testing 的 0 tests。
- 冒烟夹具目录不会自动创建：`SMARTDOWNLOADER_DIR` 指到不存在的目录时 SQLite 只报
  「unable to open database file」，测试入口先 `createDirectory`。
- 写路径冒烟的调用顺序要贴近真实：先 `saveInfo` 建行、再 `saveDetail`，才会走到 upsert 更新分支
  （只测「新插入」会漏掉更新列遗漏）。

## 未完成 / 下一步

- [x] 播放中 `savePosition` 写入：真机续播位置确认正常。
- [x] 详情 `saveDetail` / 页面元数据 `savePageMeta` 的字段映射：datatest 用夹具 JSON 覆盖；真实站点仍建议跑一次。
- [ ] 删集同步 / 点赞收藏进「我的」/ 杀 App 重开持久化：Store 层已覆盖，App 内未逐项点验。
- [ ] 真实站点跑一次详情收割（确认 access/urge JSON 与站点实况一致）。
- [ ] 下一步：`DramaAPI` 解析下沉、封面收割器合并。

## 附带：Xcode GUI 报 Missing package product（同日）

- 现象：CLI 解析/构建都过，Xcode GUI 一直报两个本地包 `Missing package product`。
- 第一次误判：给产物依赖加 `package = <本地包引用>`（已撤回——Mac 工程与 XcodeGen 产物都不写这个字段）。
- 真正差异：`SwiftDownloadCore` 缺导航器文件夹引用（`PBXFileReference` + Packages 组）；补齐后与 Mac 工程写法一致。
- 另一发现：GUI 的 `DerivedData/.../SourcePackages/workspace-state.json` 本地包列表残缺/为空；
  排查中用默认 DerivedData 跑 `-resolvePackageDependencies` 会重写它并丢本地包，等于自己把 GUI 状态搞坏。
- 结果：工程已修（`32622d1`），CLI 模拟器构建通过；用户清 DerivedData 重开后 **Xcode GUI 可构建并运行**（同日确认），HANDOFF §4 第 0 条已关闭。

## 可复用经验

- 迁移「按字符串键存数据」的模块前，先确认两边的键格式（前导斜杠、大小写、sanitize 规则）；
  键格式一换，旧数据不会报错，只会静默读不到。
- 惰性迁移钩子要检查反向依赖：迁移里如果调用了触发它的那个适配器，静态初始化会自锁。
- 依赖共享包的源码没法再用 `swiftc 文件列表` 直编：先用 `swiftc -emit-library -emit-module` 把包编成
dylib + swiftmodule，再带 `-I/-L/-l` 链；这套清单收进脚本，别散在文档里手抄。
