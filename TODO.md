# TODO.md — macOS 与 iOS 功能对齐

> 规则（用户 2026-11-29）：**做完一个打勾一个**。每项只在本文件维护状态；完成时同步改 `HANDOFF.md` 的「待真机验证」段。
> iOS 侧的既有待办（架构评审 ①②⑧ 三处尾巴、三条 UI 真机验证、共享包迁移后的运行时回归、全屏白条）仍在 `HANDOFF.md §4/§7`，不在此重复。

## A. 壳与弹窗（已完成，待你重装确认）

- [x] A1 原生 Swift 窗口 + WKWebView 替换 pywebview（`9b4c5a9`）
- [x] A2 UI 主题对齐 iOS 纸本：19 个 token 浅/深、线稿图标、顶栏/首页/下载浮层（`1925ddb`）
- [x] A3 下载完成/失败不再弹 JS alert，状态只进原生顶栏（`ae689f1`）
- [x] A4 接入 iOS 广告清理 + 年龄门脚本，页面加载前注入（`ae689f1`）
- [x] A5 网页 alert / confirm / prompt 一律不弹原生面板（`dbb5acf`）
- [x] A6 `window.open` / `target=_blank` 与 iOS 一致直接丢弃（`dbb5acf`）
- [x] A6b 播放页推广浮层（下载 APP / 领 VIP / 扫码）自动隐藏（`PlayerPopupGuardScript`，待真机确认）
- [x] A6c 正片前贴片广告：自动点「跳过广告」按钮 / 隐藏「广告 N 秒后自动关闭」广告条（`PlayerAdSkipScript`，待真机确认）
- [x] A6d 下载浮层可拖动（左侧把手，位置存 localStorage）
- [ ] A7 真机确认：重装后浏览/播放/下载全程无任何弹窗

## B. 下载域（约 2–3 天）

- [x] B1 把 iOS `Downloads/Downloader.swift` 抽成跨平台 Swift 核心（`SwiftDownloadCore`，4 单测 + Apple 测试流端到端 PASS；Mac App 已接入，iOS 暂不切换）
- [x] B2 macOS 输出 MP4 适配器（`SDMP4Exporter`，ffmpeg 无损重封装；下载完成后自动导出单文件 MP4，失败保留 HLS；冒烟 181 片 → 58MB MP4 PASS）
- [x] B3 下载队列：多任务入队、全局 4 集并行（切片预算 12 已在引擎）+ 同 URL 去重（`SDDownloadQueue`，6 单测含 4 集上限/去重验证）
- [x] B4 取消 / 重试 / 失败原因（引擎取消语义对齐 iOS；原生浮层经 `WKScriptMessageHandler` 兼容桥接线，旧 `pywebview.api.*` 仍可用；失败原因带主机名 + 已取消不缀错误信息）
- [x] B5 已下载列表（`SDLibrary` 扫描/同集去重/删除 3 单测；Mac 原生「已下载」面板：两级剧/集结构、散装、单文件、纸本视觉）
- [x] B6 保留期清理（`SDStaleCleaner` 3 单测；启动自动清超期集，UserDefaults 配置天数默认 15，0=关闭；C1 落地后播放守卫改读 SQLite 行为数据，解析不到身份的散装资源仍按未播保守处理）
- [x] B7 状态非阻断：进度 / 完成 / 失败只在界面内显示（B4 已含：原生顶栏 + 浮层按钮态，无任何 JS alert）

## C. 剧集页与数据层（约 1 周）

- [x] C1 SQLite 缓存（剧 / 集 / 收藏 / 进度，与 iOS 同 schema；SwiftDownloadCore 落地，9 项相关单测 PASS）
- [x] C2 站点 API：登录 token、AES 解密、取全剧集直链（复用 `video_auto.py` 的口径；`SDDramaSession` + 5 单测，详情整包落库）
- [x] C3 原生剧集详情页：海报 / 简介 / 标签 / 选集格 / 下载全部（缓存优先 + 后台刷新；共享下载队列；Debug 构建与 10 项相关单测 PASS；URL KVO + 同文档导航 + JS history 钩子已补强 SPA 检测，真实站点详情链路 2026-12-11 已验）
- [ ] C4 「查看全部」13 集以后直点下载；批量全选 / 下载所选
- [ ] C5 更新提示：收藏按钮已完成（2026-12-11，点击手感待点验）；收藏红边 + 更新角标未做
- [x] C6 浏览页剧集 URL 路由到原生剧集页（含 SPA pushState，即 iOS 的 A4 方案；2026-12-11 完成，iOS 真机待验）

## D. 播放器（约 1 周）

- [ ] D1 本地 HLS 播放（内置本地 HTTP 服务，与 iOS 同构）
- [ ] D2 上下滑切集、单播放器常驻、相邻集预热
- [ ] D3 手势：点按 / 长按 2x / 横滑 seek（松手生效）/ 左缘返回
- [ ] D4 倍速 / 选集面板 / 清屏 / 静音 / 更多菜单
- [ ] D5 全屏（旋转容器 + 控制层）与拖动预览缩略图
- [ ] D6 播放进度记忆（续播）与「已看完」

## E. 我的与设置（约 2–3 天）

- [x] E1 「我的」：历史 / 收藏 / 追更 / 点赞 四分类 + 筛选（Mac「我的」页已落地，2026-12-11）
- [ ] E2 收藏页「复制ID」（dramaID 逗号分隔）
- [x] E3 设置：快捷站点（默认加载）、外观（跟随系统 / 浅 / 深）、「打开 Web 剧集页」开关（2026-12-11 完成，待点验）
- [x] E4 设置：下载保留期、启动进入页、恢复默认（2026-12-11 完成，待点验）

## F. 打包（约 2 天）

- [ ] F1 不依赖系统 Python：共享 Swift 核心落地后移除 `download_worker.py` 与 `core/` 依赖
- [ ] F2 ffmpeg：改为随包或改用 AVFoundation 重封装
- [ ] F3 签名与公证
- [ ] F4 删除旧 pywebview 入口（`mac_app/main.py` / `api.py` / `setup.py` / `build_app.sh`）

## 顺序与估时

A ✅ → **B（2–3 天）** → C（1 周）→ D（1 周）→ E（2–3 天）→ F（2 天）。合计两到三周，逐块可用。

> 2026-12-12 起插了一条主线：iOS 接共享包 `SwiftDownloadCore`（剩余项见 `HANDOFF.md §7`），
> Mac 的 C4 / C5 / D / F 暂缓排期，等主线收口后再继续。
