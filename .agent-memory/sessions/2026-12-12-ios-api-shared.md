---
date: 2026-12-12
session: session-c37083e0-969c-46ec-b2b7-0f580e8b10bd
task: iOS 站点接口改用共享包 SDDramaSession
status: done
tags: [refactor, ios, core, api]
files:
  - SwiftDownloadCore/Sources/SwiftDownloadCore/DramaAPI.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/DramaModels.swift
  - SwiftDownloadCore/Tests/SwiftDownloadCoreTests/DramaAPITests.swift
  - iOS/SmartDownloader/Drama/DramaAPI.swift
---

# iOS 站点接口接入共享包

## 目标

iOS 与 Mac 各写一份站点协议（登录 / AES / token / 错误诊断），同一 bug 修两遍。
本轮把 iOS 的 `DramaSession` 换成核心 `SDDramaSession` 的适配器。

## 结论先行

- iOS `DramaAPI.swift` 460→275 行（其中约 110 行是选集下载调度器，未动）；协议实现全部在核心。
- 核心新增：`fetchInfo(persist:)` 可只拉不写并返回 cover/intro/tags/episodeCount；日志前缀与 token 键前缀
  可注入；token 从实例变量改为局部值（后台并发安全）；任何 `apiError` 都清 token。
- 核心 43 个 XCTest 全过；iOS 模拟器与 Mac 构建通过。
- **真实站点探测通过**（yeguodj.com#3538，`persist:false`）：登录 → 10 集、封面/简介/标签/总集数齐全，未写库。
- **未验**：iOS 真机剧集页与下载取直链（线程切换与模型映射）、Mac App 内详情刷新。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 核心 `fetchInfo` 增加 `persist` 开关 | iOS 剧集页自己合并落库（保留已下载标记与 DOM 收割标签），不能走核心整包覆盖 | iOS 直接调核心写库（会冲掉本地标签/下载态） |
| token 键前缀可注入，iOS 沿用 `DramaAPI.token.` | 已缓存 token 继续有效，避免升级后重新登录（站点对高频登录敏感） | 统一成 `SDDramaAPI.token.`（用户升级后掉登录） |
| token 改为每次登录的局部值 | iOS 适配器在后台并发调核心，原实例变量有数据竞争 | 给 token 加锁（锁住整个网络请求，等于串行化） |
| 任何 `apiError` 都清 token | 以前只认一条固定文案，站点换错误码会一直用坏 token 重试 | 保持按文案匹配 |
| 适配器用并发队列 + 主线程回调 | 核心同步阻塞（内部信号量），主线程调用会卡界面；4 集并行取直链要保留 | 串行队列（批量取直链变慢） |
| 错误映射保留 iOS `DramaError` | 上层 ViewModel/错误详情块都用它，不扩散核心错误类型 | 让 iOS 直接用 `SDDramaAPIError` |

## 踩坑

- 核心默认常量来源用 `#filePath` 回退仓库 `video_auto.py`；在冒烟/CLI 编译出的模块里这条回退失效，
  探针报 `configMissing`。真实 App 走包内 `video_auto.py` 不受影响；CLI 探测要显式传 `source:`。
- 核心 `fetchInfo` 的日志前缀改成实例属性后，`fetchNames` 的闭包里要写 `self.log`（Swift 捕获规则）。
- 适配器不能简单把 `completion` 传给核心：核心是同步 `throws`，必须自己包一层队列 + 主线程回调。

## 未完成 / 下一步

- [ ] iOS 真机：进剧集页看封面/简介/标签/选集，点下载确认取直链成功。
- [ ] Mac App 内详情刷新（核心 token 失效策略变激进，需确认不会反复重登）。
- [ ] 下一步：封面收割器合并；最后是下载引擎与队列（最大一块）。

## 可复用经验

- 把「同步阻塞的共享 Service」接进异步 UI 层时，适配器第一件事是选队列并约定回调线程；
  同时检查核心里的可变状态是否会被并发调用踩到（本例是 token）。
- 共享包里的「默认路径 / 默认常量来源」类回退，在 CLI 冒烟环境可能不成立；探测时显式注入输入。
