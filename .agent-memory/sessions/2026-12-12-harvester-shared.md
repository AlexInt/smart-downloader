---
date: 2026-12-12
session: session-c37083e0-969c-46ec-b2b7-0f580e8b10bd
task: 封面收割器合并（iOS / Mac 共用一份判据）
status: done
tags: [refactor, core, webkit, harvester]
files:
  - SwiftDownloadCore/Sources/SwiftDownloadCore/DramaMetaScript.swift
  - SwiftDownloadCore/Tests/SwiftDownloadCoreTests/DramaMetaScriptTests.swift
  - iOS/SmartDownloader/Drama/DramaMetaHarvester.swift
  - mac_app/SmartDownloaderMac/MacDramaCover.swift
---

# 封面收割脚本与推荐绑定进共享包

## 目标

两端各有一套隐藏 WKWebView 收割封面，判据不同（iOS 防串推荐卡，Mac 防模糊背景），
同一类错图要修两遍。合并成一份共享脚本与绑定算法。

## 结论先行

- 核心新增 `DramaMetaScript.swift`：`SDDramaMetaScript.metaJS`（合并判据）、`SDDramaMetaDump`、
  `SDRecCoverBinder`（按卡片文字对齐剧名，失败退回 href id）。
- iOS 收割器 580→354 行、Mac 342→259 行，两端私有脚本删除；WKWebView 生命周期仍留平台。
- 核心 48 个 XCTest 全过（新增 5 条绑定算法）；iOS/Mac 构建通过。
- **真实站点收割实测**（Mac 预览 4423）：`pick 462x616 alt:1 blob:1`，竖版、alt 命中、已解密，JPEG 落盘成功。
- **未验**：iOS 真机收割（同一脚本，但 iOS 挂窗/懒加载时序只在旧脚本上跑过）。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 合并成一份 JS，而不是各留一份 | 「哪张是封面」是最容易漂的启发式，两份必然分叉 | 只搬公共函数、脚本各留一份 |
| 宽图延后放行做成 `window.__sdAllowWide` 开关，默认 true | iOS 原本没有这层（默认立即放行），Mac 前 4 轮需要等海报位；默认值保住 iOS 行为 | 统一成 Mac 的 5 轮规则（iOS 可能晚 7 秒才拿到封面） |
| 模糊背景排除 + 竖版优先进合并脚本 | Mac 实测页面有同封面模糊背景（面积最大），不排除就存一片糊 | 只按面积挑（iOS 老规则会中招） |
| 绑定算法返回 `unmatched` 列表而不是自己打日志 | 核心不知道平台日志前缀；由调用方按 PLAYER_DBG/MAC_DBG 打 | 核心写死前缀 |
| WKWebView 挂窗留平台 | iOS 要挂 keyWindow 才触发懒加载，Mac 用离屏 NSWindow，平台差异大 | 核心统一管理窗口（要跨 UIKit/AppKit 分支，收益低） |

## 踩坑

- Mac 预览先命中旧封面缓存（`[Cover] use cache`），根本没跑新脚本；验证前必须删对应缓存文件。
- Mac 封面缓存文件名是 `site#dramaID` 的哈希，只能从日志 `STORED id=… → <hash>.jpg` 反查。
- 合并脚本的返回键名要统一：iOS 用 `coverDiag`、Mac 原用 `diag`，改脚本后 Mac 读不到诊断信息，
  已统一为 `coverDiag`。
- 预览验证时误删了 3538 的旧封面缓存，下次进该剧会自动重收（不影响功能）。

## 未完成 / 下一步

- [ ] iOS 真机：进剧集页看封面/推荐卡是否正常（脚本同一份，重点看挂窗与懒加载时序）。
- [ ] 下载引擎与队列合并（iOS 1,325 行，最大一块，单独一轮）。

## 可复用经验

- 合并两份「启发式」代码前，先把两边的判据逐条列出来（排除谁、优先谁、兜底谁），
  合成一套规则时用「开关 + 默认值」保住各自原有的时序差异。
- 验证收割器前先确认没有命中缓存，否则日志会骗人。
