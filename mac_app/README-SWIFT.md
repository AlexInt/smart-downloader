# macOS 原生 Swift App（A/B/C1/C2/C3 已完成）

这是 `mac_app/` 的原生版：浏览壳与下载核心都已 Swift 化，SQLite 数据层已落地。
旧 pywebview 入口仍保留回退，但默认交付入口是本目录的 Xcode 工程。

## 已替换的部分

- UI 主题与 iOS 一致：纸底/墨字/朱砂动作、浅深双外观、同一套 `PaperGlyphs` 线稿图标

- SwiftUI 窗口 + 原生顶部栏：后退 / 前进 / 刷新 / 地址栏 / 下载状态
- `WKWebView` + `WKScriptMessageHandler` 替换 pywebview
- 复用现有 `sniffer.js`：原生壳只显示右下角「候选流选择 + 下载」轻量浮层
- `sniffer.js` / `index.html` 里的 `pywebview.api.*` 由注入的兼容层桥接到 Swift，旧调用不用改
- 下载由 `SwiftDownloadCore` 驱动：m3u8 解析 / AES / 4 集并发 / MP4 导出 / 已下载库 / 保留期清理
- C1 SQLite（与 iOS 同 schema）：剧与集缓存、详情整包、集级行为数据、收藏与更新红点
- C2 站点接口：登录 token 缓存、AES 响应解密、全剧集直链；常量从随包 `video_auto.py` 读取
- C3 原生剧集详情页：缓存优先 + 后台刷新，海报 / 简介 / 标签 / 选集格 / 下载状态；
  与浏览嗅探下载共享同一个队列实例
- App 图标：`SmartDownloaderMac/Assets.xcassets/AppIcon.appiconset`，与 iOS 同一套设计稿图层合成
  （macOS 圆角形状 + 824 留白，系统不遮罩）

## 构建运行

前置：Xcode、XcodeGen（`brew install xcodegen`）；MP4 导出另需本机 ffmpeg（可用 `SD_FFMPEG` 指定）。

```bash
cd mac_app
bash build_swift_app.sh
```

脚本会生成工程、构建 Debug、直接打开 App。可选的底层验证：

从仓库根目录运行核心端到端冒烟（Apple 测试流）：

```bash
cd SwiftDownloadCore && bash smoke/build.sh && ./smoke/sdcoretest
```

重新生成 App 图标（改了设计稿图层后）：

```bash
swift docs/design/appicon-src/compose_macos_icon.swift mac_app/SmartDownloaderMac/Assets.xcassets
```

## 剧集页入口验证

顶部「剧集页」按钮只在当前地址能被 `SDDramaTarget.parse` 识别时显示，例如
`https://<host>/drama/{video|detail}/<数字ID>/`；输入站点首页时不显示。浏览页会监听
`WKWebView.url`、同文档导航和页面 `history.pushState/replaceState` 同步地址栏，因此站点
切到剧集详情后按钮也应出现。

## 当前边界

- C3 已接入原生剧集详情页；C4（13 集以后直点与批量选择）、C6（浏览 URL 自动路由）与 D/E/F 段见 `TODO.md`。
- 签名与公证尚未做；旧 `main.py` / py2app 入口仍在，待 F 段退役。
- 下载输出目录默认 `~/Downloads/tx/`（`SMARTDOWNLOADER_DIR` 可覆盖）。
