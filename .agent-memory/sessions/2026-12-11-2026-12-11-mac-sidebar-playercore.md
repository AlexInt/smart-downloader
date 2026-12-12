---
date: 2026-12-11
session: unknown
task: Mac App 侧边栏/下载链路连环修复 + Player 判据下沉独立包
status: done
tags: [mac, playercore, 侧边栏, 下载]
files: [mac_app/SmartDownloaderMac, PlayerCore, iOS/SmartDownloader/player, HANDOFF.md]
---

# Mac 侧边栏/下载修复 + PlayerCore 独立包

## 目标

修 Mac App 下载完成找不到 MP4、三处状态不同步，并按用户拍板补 magpie 式侧边栏与 iOS 式下载/我的 tab；把播放域判据下沉成独立 SPM 包。

## 结论先行

做成：真实站点端到端下载全绿；MP4 自删 bug 修复；侧边栏（可收起 + 下载/我的/设置页 + 我的页设置入口）落地；剧集页左右布局 + 收藏；剧集链接路由策略。PlayerCore SPM 包接入 iOS，6 类判据下沉、22 单测全过、iOS BUILD 通过。当前状态：分支 feat/player-package，未 push。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 磁盘是已下载唯一事实源（SDEpisodeIndex.downloadedSorts） | SQLite downloaded 标记不可靠（浮层下载不写、旧目录被删） | 信 SQLite 标记（实测 3935 ep9 downloaded=0 但 MP4 在盘上） |
| MP4 导出后先移出 HLS 目录再删目录 | MP4Exporter 把 MP4 写在切片目录里，删目录连 MP4 一起删 | 只删切片文件保留目录（用户拍板 MP4-only） |
| 顶栏/浮层/选集格吃同一份 current | 三条独立管道互相不知，剧集任务只喂选集格 | 各页面各自轮询（桥一断就卡「开始下载...」） |
| PlayerCore 只收零数据依赖纯判据 | 可单测、其他项目可引用；不碰 AVFoundation/UIKit | 整个 player/ 目录搬包（数据/UI 耦合搬不动） |

## 踩坑

- 浮层卡「开始下载...」：根因是 JS 轮询走 pywebview.api.get_status() 桥调用，桥断就不刷新；原生推送 __sdSetStatus 却没人消费。改轮询直读原生推送变量，桥只兜底。
- 下载完 MP4 消失：日志「MP4 导出完成」后紧接「HLS 切片已清理」，MP4 写在切片目录里被连锅端。日志是唯一证据。
- xcodegen 重生成工程会丢 project.yml 未列的 LaunchSplashView.swift → sources 必须显式列。
- `open .app` 启动的进程 stdout 全进 /dev/null → 加了 MacDebugLogMirror 把 stdout 镜像到文件，否则「埋了日志等于没埋」。
- compress 服务熔断（多次 3 连败）——会议历史折叠失败，靠直接干活推进。

## 未完成 / 下一步

- 用户逐项拍板后再排期：① 手势状态机、② 启动清理聚合、⑧ 三处重复坐标合并；浏览页失败提示卡（m00302）。
- Mac 侧未验：侧边栏各页真实操作（下载中/我的/设置）、剧集页左右布局视觉。
- HANDOFF §3/§7 已更新；分支 feat/player-package 未 push，按惯例等用户要求。
