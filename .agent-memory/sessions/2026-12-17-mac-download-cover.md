---
date: 2026-12-17
session: unknown
task: Mac 下载文件所在文件夹必须放 cover.jpg，已下过视频的文件夹缺图补上
status: done
tags: [mac, download, cover]
files: [mac_app/SmartDownloaderMac/MacDownloadCover.swift]
---

# Mac 下载目录封面 cover.jpg

## 目标

Mob / owner 新需求：Mac 端下载文件的文件夹里必须有一张封面图（coverimage），已下过视频但文件夹里没图的补上。不用我测，owner 自测。

## 结论先行

- 新增 `MacDownloadCovers`：新下载完成时把封面复制到季目录 `S01/cover.jpg` + 剧目录 `<剧名>/cover.jpg`；启动/进下载页/改下载目录时扫描存量目录，按 DB 记录或缓存剧名认回 (site, dramaID) 串行补图。
- 封面来源：`MacCoverCache` 15 天本地封面缓存，缺失/过期走 `MacCoverHarvester` 隐藏 WebView 收割（不直拉 URL 图床）。
- 提交 `e771355`（只暂存了我的 7 个文件）；Mac Debug 构建通过；功能按指示未测，留给 owner。
- 工作区另有他人未提交改动：`iOS/SmartDownloader.xcodeproj/project.pbxproj`、`iOS/SmartDownloader/player/DramaPlayerViewModel.swift`（没动）。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 封面同时写到季目录和剧目录 | "下载文件的文件夹"两种理解都满足，Finder 下都看得到 | 只写剧目录（看季目录时没图） |
| 文件名 `cover.jpg` | 收割结果是 JPEG；下载目录与现有约定一致 | 复制后改名 png 等 |
| 已有 cover.jpg 不覆盖 | 需求只是"必须有一张"，保留旧图不反复写盘 | 每次下载都覆盖 |
| 新增 `SDDramaCache.recordedFolders()` | 从 `drama_episodes.folder` 认回身份最准（不靠猜剧名） | 只按目录名对缓存猜 |
| 收割器 `inFlight` 等待者合并 | 下载补图与剧集页收割同一部剧并发时，后到者不能拿 nil | 后到直接 SKIP 返回 nil（导致首次补不到图） |
| 扫描磁盘/查库放后台，收割排队进主线程 | WebKit 必须主线程；原图收割逻辑也是主线程 | 全后台或全主线程 |

## 踩坑

- 本机沙箱内跑 xcodebuild 会因 SwiftPM manifest 的 sandbox-exec 被拒而报 `Missing package product 'SwiftDownloadCore'`（`swift package describe` 也报 sandbox_apply）；用 `danger-full-access` 后正常解析并能构建。另外 `xcodegen generate --spec project.yml` 必须在 mac_app 下跑，否则 mac_app xcodeproj 不包含新文件。
- 构建日志通过 `tee | grep | head` 会被 SIGPIPE 截断（exit 141），要看 `tee` 写入的完整日志尾部确认 BUILD SUCCEEDED。

## 未完成 / 下一步

- [ ] owner/Mob 实测：下载一部剧 → `剧名/S01/cover.jpg` 与 `剧名/cover.jpg`；已有下载目录启动后补图
- [ ] 若实际期望只放一份或放在 `第NN集` 内，再按反馈调整

## 可复用经验

- "下载目录补图"先确定放图层级与身份来源：有 DB folder 记录的优先用记录，目录名匹配只做兜底；收割器对并发同 key 请求要共享 in-flight 结果，不要第二次直接回 nil。
