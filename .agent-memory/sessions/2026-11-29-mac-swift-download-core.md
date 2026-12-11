---
date: 2026-11-29
session: unknown
task: Mac 下载域 B1——抽出跨平台 Swift 下载核心
status: done
tags: [macos, swift, swiftpm, download-core]
files:
  - SwiftDownloadCore/
  - mac_app/SmartDownloaderMac/DownloadService.swift
  - mac_app/project.yml
---

# Mac 跨平台 Swift 下载核心落地

## 结论先行

- 新增 `SwiftDownloadCore/` SwiftPM 包（纯 Foundation + CommonCrypto，无 Combine/WebKit/SQLite），
  从 iOS `Downloads/Downloader.swift` 抽出平台无关部分：m3u8 解析/AES/CBC/流水窗口 6 并发 +
  全局切片预算 12/URLSession TrustAll + IP 直连/本地 HLS 落盘。
- 平台差异靠注入：`SDFetching` 协议 + `SDURLSessionFetcher.fallback`（iOS 接 WKDownload，Mac 可 nil）；
  状态回写用闭包，UI 层切主线程。
- Mac `DownloadService` 改用核心，Python worker 桥（`download_worker.py` + `core/`）不再参与下载，
  对外状态字典口径不变，`BrowserWebView`/`sniffer.js` 一行未改。
- 4 项解析单测全过；Apple 测试流 181 片端到端 PASS（playlist + 182 文件）；Mac App Debug 构建通过并启动。
- 提交 `7d9a2cc`（分支 feat/mac-download-core）。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 核心纯 SwiftPM + 注入，不直接复用 iOS 文件 | iOS Downloader.swift 依赖 Combine/WebKitFetcher/DramaCache/SQLite，编译不进 Mac | 条件编译塞一堆 `#if`，扩散面太大 |
| iOS App 暂不切换 | 已真机验证，动它会牵连播放/手势链路；等 Mac 跑稳再评估 | 两端同时切，一次回归两片 |
| 状态字典口径保持不变 | BrowserWebView 与 sniffer.js 现成消费 `["state":...]`，零改动 | 改成 typed model，连锁改 UI |
| 冒烟脚本直接 swiftc 编源码 | SwiftPM library target 不产出 .a，`-lSwiftDownloadCore` 链接失败 | 找不存在的静态库 |

## 踩坑

- XcodeGen 的 `packages:` 必须在 spec 根层，写进 target 会报 `invalid package dependency`。
- Swift 多文件编译时含顶层代码的文件必须叫 `main.swift`，否则 `expressions are not allowed at the top level`。
- `swift build --show-build-path` 不存在，正确是 `--show-bin-path`（且 bin 目录里没有 .a）。
- `parseHexIV` 漏了左补零到 16 字节（iOS 版有），单测当场抓出。

## 未完成 / 下一步

- [ ] B2 macOS 输出 MP4 适配器（当前落盘是本地 HLS 文件夹，跟 iOS 一致）
- [ ] Mac 真机在播放页点下载 → 进度/完成/失败状态走一遍（新核心首次真机）
- [ ] WebKit fallback 未接（Mac 端）；若遇 TLS 指纹拦截再按 iOS WebKitFetcher 口径注入
- [ ] 评估 iOS 是否切换到共享核心

## 可复用经验

- 跨平台抽核心先划「纯数据 + 纯函数」边界，平台能力全部走协议注入，比条件编译干净得多。
- 对外协议（状态字典）先不动，内部换实现，回归面最小。
