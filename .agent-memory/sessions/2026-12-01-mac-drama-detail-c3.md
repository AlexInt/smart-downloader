---
date: 2026-12-01
session: unknown
task: 落地 Mac 原生剧集详情页，并把它接入共享下载队列与缓存刷新链路
status: done
tags: [macos, swiftui, drama-detail, download-queue]
files:
  - mac_app/SmartDownloaderMac/DramaDetailView.swift
  - mac_app/SmartDownloaderMac/DramaDetailViewModel.swift
  - mac_app/SmartDownloaderMac/BrowserView.swift
  - mac_app/SmartDownloaderMac/BrowserWebView.swift
  - mac_app/SmartDownloaderMac/DownloadService.swift
  - mac_app/SmartDownloaderMac/SmartDownloaderMacApp.swift
---

# Mac 原生剧集页 C3

## 目标

把 C1/C2 落好的数据层和站点接口接到 Mac 原生 UI：可看剧集详情，可按集下载，且不破坏既有嗅探下载。

## 结论先行

C3 已落地：原生剧集详情页支持缓存优先显示、后台刷新、选集状态回写与按集下载。
Mac Debug 构建通过；`DramaAPITests` 5 项、`DramaCacheServiceTests` 3 项、`QueueTests` 2 项全绿。
真实站点详情刷新与下载链路未联网验证。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| App 根创建唯一 `DownloadService`，注入浏览器与剧集详情页 | 嗅探下载和剧集下载必须共享同一个 `SDDownloadQueue`，否则全局 4 并发预算会翻倍 | 各页面自建队列：并发上限失效 |
| `onStatus` 与 `onEpisodeStatus` 分开 | 嗅探任务和剧集任务 UI 状态不同，避免互相覆盖 | 共用一个回调：浏览器状态被剧集页覆盖 |
| 每集入队前重取 `freshVideoURL(...)` | 直链时效性强，不能把详情响应里的 URL 直接囤进队列 | 直接复用详情直链：晚下载时可能过期 |
| 缓存先展示，网络后台刷新 | 打开页面先可用，等待网络不阻塞 UI | 等接口回来才渲染：弱网体验差 |

## 踩坑

- `NSViewRepresentable.dismantleNSView` 是 static 方法，不能访问实例属性：
  这里清理回调时必须用 `coordinator.downloads.onStatus = nil`，写成 `downloads.onStatus = nil`
  会编译报实例属性不可访问。
- 剧集完成状态不能只更新 UI，还要 `SDDramaCache.markDownloaded(...)`，
  否则重开详情页后选集状态会从缓存里退回未下载。
- Mac 浏览页只靠导航代理同步地址会漏掉 SPA `history.pushState`：用户进入站点后再点剧集，
  URL 已变但 `address` 还是首页，`SDDramaTarget.parse(address)` 判不出剧集页，顶部按钮不出现。
  已在 `BrowserWebView` 同时接入 `WKWebView.url` KVO、`didSameDocumentNavigation` 和页面
  `history.pushState/replaceState` 钩子，统一走 `syncAddress`；日志同时 `print` + `NSLog`。
  Debug 构建通过；真实站点待用户复验。

## 未完成 / 下一步

- [ ] C4：「查看全部」13 集以后直点下载；批量全选 / 下载所选。
- [ ] C6：浏览页剧集 URL 自动路由到原生剧集页（含 SPA pushState）。
- [ ] 真实站点验证：详情刷新、每集取新鲜直链、下载完成与缓存回写。

## 可复用经验

- SwiftUI representable 的 static dismantle 方法里持有 coordinator，不做实例属性访问。
