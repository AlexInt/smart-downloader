---
date: 2026-11-30
session: unknown
task: 把 Mac 的剧集数据层（SQLite）与站点接口（登录/AES/直链）补齐到与 iOS 同口径
status: done
tags: [macos, swift, sqlite, drama-api, aes]
files:
  - SwiftDownloadCore/Sources/SwiftDownloadCore/DramaDatabase.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/DramaModels.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/DramaCacheService.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/EpisodeActionsService.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/DramaSocialService.swift
  - SwiftDownloadCore/Sources/SwiftDownloadCore/DramaAPI.swift
  - mac_app/SmartDownloaderMac/SmartDownloaderMacApp.swift
---

# macOS 数据层 C1 与站点接口 C2

## 目标

把 Mac 的剧集数据层（SQLite）与站点接口（登录 / AES 解密 / 全剧集直链）补齐到与 iOS 同口径。

## 结论先行

C1 与 C2 都已落地在 `SwiftDownloadCore`：schema v4 与 iOS 逐字一致（剧/集缓存、详情整包、
集级行为数据、收藏与更新红点），站点接口按 `video_auto.py` 同一协议实现（token 缓存、
AES-128-CBC 解密、每集下载前重取新鲜直链）。两段共 9 项新单测 + 既有 17 项全绿，
Mac App Debug 构建通过。真实站点链路未联网验过。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 数据层与站点接口都放 `SwiftDownloadCore`，不放 `mac_app/` | iOS 侧迟早要复用同一份 schema 与协议；放核心里两端共用一份 | 放 Mac 专属目录：iOS 切换时又得抄一遍 |
| schema 与 iOS 逐字一致（含 v4 补列清单） | 两端共用同一份 `drama_cache.sqlite3`，将来可直接互换 | Mac 自定义简化 schema：两套结构必然漂移 |
| 账号/AES 常量运行时从 `video_auto.py` 解析 | 唯一事实源在仓库根，改常量只改一处 | 把常量抄进 Swift：出现第二份真相 |
| 站点接口做成可注入 `apiPost` 闭包 | 单测能离线构造信封，不依赖真实站点 | 只写死 URLSession 实现：无法离线验 |
| 详情接口整包落库（原文 + 提升列） | 站点加字段时整包自动留存，只有要查询的才提升为列 | 只挑几个字段：没挑的永久丢掉 |

## 踩坑

- 站点响应是**两层** `data`：解密后的 JSON 里 `data` 才是剧集数据本身。
  写成单层 `data` 时单测会报 `badResponse`，真机表现是「接口响应缺少字段」——
  对照 `video_auto.py` 的 `result["data"]` 与 iOS `decrypted["data"]` 两层即可定位。
- 保留期清理原本注释写「Mac 暂无行为数据，按未播处理」，C1 落库后必须补播放守卫，
  否则播过的集仍会被启动清理删掉——这类「注释里的能力缺口」要跟着数据层一起收口。
- `swift test` 在当前工具链下默认只跑新测试运行器（显示 0 tests），
  要看 XCTest 结果得用 `swift test --filter <Suite>`。

## 未完成 / 下一步

- [ ] C3 原生剧集详情页（海报/简介/选集格/下载全部）——C1/C2 的落点都还没被界面消费。
- [ ] 真实站点联网验证：登录取 token、playlet 拉全集、下载前取新鲜直链。
- [ ] `SDDramaSession` 的 token 失效分支目前只按固定文案匹配，实际 errcode 需实测确认。

## 可复用经验

- 站点协议类代码先在 Python 侧留一份可读的「口径参考」，Swift 侧照抄结构时按
  「外层信封 → 解密 → 内层 data」逐层对齐，比对着报错猜快得多。
