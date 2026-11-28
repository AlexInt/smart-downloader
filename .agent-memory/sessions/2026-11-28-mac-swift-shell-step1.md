---
date: 2026-11-28
session: unknown
task: SwiftUI/WKWebView 替换 pywebview，下载继续桥接 Python 核心
status: partial
tags: [macos, swift, wkwebview, python-bridge]
files: []
---

# macOS 原生 Swift 壳第一步落地

## 目标

用户此前拍板 Mac App 用 Swift 重写，并要求「开始第一步」：先替换 pywebview 窗口/浏览器，下载逻辑继续复用现有 Python 核心。

## 结论先行

- 新增 `mac_app/SmartDownloaderMac/`：SwiftUI 原生顶栏（后退/前进/刷新/地址栏/下载状态）+ WKWebView + WKScriptMessageHandler。
- 复用 `sniffer.js`：原生壳只显示右下角候选流/下载浮层；旧 pywebview 壳仍显示原顶部工具栏。
- 下载通过 `Process` 调 `download_worker.py` → `M3U8Downloader`，JSON 回报进度/完成/失败；自动探测带 requests/m3u8/Crypto 的 Python。
- 提交 `9b4c5a9`；Debug/Release 构建通过，worker 用 Apple 测试流端到端 181/181 产出 MP4，App 已启动。
- 未做：Python 解释器/依赖打包、签名公证、完整 Swift 下载核心、多任务队列。真机界面与点击下载待验。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 保留旧 pywebview 版并存 | 新壳第一步只验浏览器/桥接，旧入口随时可回退 | 直接删旧入口（尚未完成共享核心） |
| `sniffer.js` 调用名不变，注入 pywebview 兼容层 | 避免同时改 JS 与 Swift 两套桥，旧脚本可直接复用 | 把 JS 全部改成 messageHandler（第一步扩散面太大） |
| 下载继续走 Python worker | 第一步不重踩 480 行下载核心；后续可整体替换 DownloadService | 直接移植 Downloader.swift（macOS MP4 输出与 iOS HLS 不同） |
| core 作为 folder resource 复制进 bundle | worker 与 core 同目录，`sys.path` 直接 import | 运行时依赖仓库源码路径（App 移动后失效） |
| Python 解释器外置 + 自动探测 | 第一步可运行；签名/打包留后续 | 现在打包 Python（体积与签名复杂度高） |

## 踩坑

- XcodeGen 的 `resources:` 段没有生成资源构建阶段；改成 `sources:` 条目 + `buildPhase: resources`。
- `DownloadService.start` 持锁时调用同样加锁的 `set()` 会死锁；改为锁内直接赋值、解锁后回调。
- `NSViewRepresentable` 的 Context 是值类型，不能 `[weak context]`；改为 `[weak coordinator = context.coordinator]`。
- `WKWebView` 没有 `currentNavigationProvisionalNavigation`（macOS SDK）；删除该守卫。

## 未完成 / 下一步

- [ ] 真机打开 App，验证首页/地址栏/前进后退/嗅探/点击下载/进度状态
- [ ] 第二步：抽平台无关 SwiftPM 下载核心 + macOS MP4 适配器
- [ ] 第三步：Python 依赖打包或退役、多任务队列、签名公证

## 可复用经验

- 桥接旧 JS 时，先注入兼容层比同时改脚本和宿主更稳；旧入口保留到新核心可独立交付。
