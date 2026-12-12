---
date: 2026-12-12
session: session-c37083e0-969c-46ec-b2b7-0f580e8b10bd
task: iOS 下载管线改用共享引擎，落盘布局可注入
status: done
tags: [refactor, core, download, ios]
files:
  - SwiftDownloadCore/Sources/SwiftDownloadCore/Engine.swift
  - SwiftDownloadCore/Tests/SwiftDownloadCoreTests/DownloadLayoutTests.swift
  - iOS/SmartDownloader/Downloads/Downloader.swift
  - iOS/smoke/main.swift
---

# iOS 下载管线接入共享引擎

## 目标

iOS 与 Mac 各写一套 m3u8 下载管线（取数/解析/解密/切片/拼接），同一 bug 修两遍。
本轮把 iOS 的管线换成核心 `SDDownloadEngine`，平台只留差异。

## 结论先行

- 核心新增 `SDDownloadLayout`：父目录/集目录名由平台注入；Mac `.macFlat`，iOS 保持 `剧名/第NN集`。
- 核心 `run(isCancelled:)` 支持外部取消检查（iOS 删任务立即停）。
- iOS 新增 `WebKitFetchAdapter` 接核心 `SDFetching.fallback`（WKDownload 兜底）。
- iOS `Downloader.swift` 1,325→730 行；取数/IP 直连/解析/解密/切片/拼接全部删除。
- 核心 51 个 XCTest 全过；iOS/Mac 构建通过；冒烟 12/12 + 33 + coretest PASS；
  **iOS 引擎实跑 Apple 测试流 181 片完成**。
- **未验**：iOS 真机下载（IP 直连/WebKit 兜底、剧集目录）、Mac App 内下载。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 落盘布局做成注入闭包 | iOS 的 `剧名/第NN集` 是历史目录、已下载判定、播放扫描的共同契约，不能跟着 Mac 改平铺 | 统一成 Mac 平铺（会让所有已下载集失联） |
| iOS 只传布局 + 取消闭包 | 核心其余流程两端一致；平台差异收在两个点 | 核心里按 `#if os(iOS)` 分支 |
| WebKit 兜底接 `SDFetching.fallback` | 核心早就留了这个口，正好对应 iOS 的降级链 | 在 iOS 复制一份引擎 |
| UI 任务队列不搬 | `DownloadManager`/`SeriesDownloadCoordinator` 管的是任务增删/重试/库扫描/同集去重，属于界面状态；核心队列是 Mac 简单流程 | 把 UI 状态搬进核心（回归面大、收益低） |
| 保留 `ByteRange`/`browserHeaders`/命名工具 | WebKitFetcher 与 UI 还在用，不属于管线 | 一并删除（会连带改 WebKitFetcher） |

## 踩坑

- 删除旧管线时把 `timestampName`/`uniqueFolderName` 一起删了，但 `DownloadManager` 仍在用；
  `xcodebuild` 直接报 `has no member`。删「看似只给引擎用」的工具前先全库 grep。
- 冒烟 `main.swift` 原来用 `DownloadEngine.parseMediaPlaylist`（已删），要改成核心
  `SDPlaylistParser.parse`（不抛错，`do/catch` 也要去掉，否则编译器报 catch 不可达）。
- 核心 `run` 是异步派发的（返回不代表完成），iOS 的 completion 必须挂到核心 completion 上，
  不能沿用「run 返回即结束」的旧语义。
- 核心布局闭包在 Mac 上必须复刻原命名（`剧名_S02/剧名_s02epNN`），否则 Mac 导出 MP4 与播放库找不到集。

## 未完成 / 下一步

- [ ] iOS 真机下载一集：确认剧集目录布局、暂停/取消、IP 直连与 WebKit 兜底。
- [ ] Mac App 内下载一集：确认平铺布局与 MP4 导出没变（构建已过）。
- [ ] 封面收割的 iOS 真机验证（上一轮遗留）。

## 可复用经验

- 合并「落盘布局」这类强契约时，先确认它被哪些下游读取（播放库、已下载判定、导出命名），
  再决定是统一还是注入；能注入就不要统一。
- 删内部工具函数前全库 grep（含冒烟工具），「看起来只被引擎用」的函数往往 UI 也在用。
