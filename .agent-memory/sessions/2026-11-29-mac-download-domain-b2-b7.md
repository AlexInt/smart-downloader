---
date: 2026-11-29
session: unknown
task: 把 Mac 下载能力补到与 iOS 对齐：MP4 导出、并发队列、取消重试、已下载面板、保留期清理
status: done
tags: [macos, swift, download, mp4, queue]
files:
  - SwiftDownloadCore/Sources/SwiftDownloadCore/MP4Exporter.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/Queue.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/Library.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/StaleCleaner.swift
  - mac_app/SmartDownloaderMac/DownloadService.swift
  - mac_app/SmartDownloaderMac/DownloadsPanel.swift
---

# macOS 下载域 B2–B7 收尾

## 目标

把 Mac 的下载能力补到与 iOS 对齐：单文件 MP4 输出、并发队列、取消/重试、已下载列表、保留期清理。

## 结论先行

下载链路彻底脱离 Python，全部走 `SwiftDownloadCore`：下载完成自动导出单文件 MP4（ffmpeg 无损重封装，
失败保留 HLS），队列全局 4 集并行 + 同 URL 去重，取消/重试与失败原因对齐 iOS，
新增原生「已下载」面板，启动按保留期（默认 15 天）清理超期集。
状态一律在界面内显示（原生顶栏 + 浮层按钮态），不再弹任何 JS alert。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| MP4 导出用 ffmpeg `-c copy` 无损重封装 | 与 Python 侧成熟路径一致，不重编码、不掉画质 | 用 AVFoundation 重封装：TS→MP4 兼容坑多 |
| MP4 导出失败只记日志、保留 HLS 产物 | 导出是锦上添花，失败不该把已下好的集判成失败 | 导出失败即整集失败 |
| 队列上限 4 集与切片预算 12 分开 | 集数是用户口径、切片是网络口径，混算会互相误伤 | 只留一个并发数 |

## 踩坑

- 浮层「取消/重试」按钮改动一度只改了 `sniffer.js`、原生侧桥接没跟上，提交名写成「补交」；
  JS 浮层与 Swift 桥是成对两侧，改一侧必须同时核对另一侧。
- 下载浮层最初 `bottom:12` 会盖住播放器控制条，上移到 88pt 后整条控制条才露出来。

## 未完成 / 下一步

- [ ] 真实播放页点下载 → 进度/完成/失败 → MP4 导出 → 已下载面板删除，整条链路真机未验。
- [ ] `project.yml` 仍把 `download_worker.py` 与 `core/` 打进 App（F1 待清）。

## 可复用经验

- 跨平台核心落地后，宿主侧只保留「状态字典 + 平台适配」两件事，对外协议不动能把回归面压到最小。
