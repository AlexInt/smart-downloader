# macOS 原生 Swift 壳（第一步）

这是 `mac_app/` 的原生重写第一步，**与旧 pywebview 版并存**，不会影响 `main.py` 入口。

## 已替换的部分

- UI 主题与 iOS 一致：纸底/墨字/朱砂动作、浅深双外观、同一套 `PaperGlyphs` 线稿图标

- SwiftUI 窗口 + 原生顶部栏：后退 / 前进 / 刷新 / 地址栏 / 下载状态
- `WKWebView` + `WKScriptMessageHandler` 替换 pywebview
- 复用现有 `sniffer.js`：原生壳只显示右下角「候选流选择 + 下载」轻量浮层
- `sniffer.js` / `index.html` 里的 `pywebview.api.*` 由注入的兼容层桥接到 Swift，旧调用不用改
- 下载仍调用现有 Python 核心：`download_worker.py` → `core.downloader.M3U8Downloader`，stdout 用 JSON 事件回报进度/完成/失败

## 构建运行

前置：Xcode、XcodeGen（`brew install xcodegen`）、一个带 `requests / m3u8 / pycryptodome` 的 Python 3。

```bash
cd mac_app
bash build_swift_app.sh
```

脚本会生成工程、构建 Debug、直接打开 App。默认从候选列表依次寻找可用 Python；也可显式指定：

```bash
SMARTDOWNLOADER_PYTHON=/path/to/python3 bash build_swift_app.sh
```

## 当前边界

- 第一步仍是「原生浏览器壳 + Python 下载桥」，不是完整 Swift 下载核心。
- Python 解释器与依赖不打包进 `.app`；打包/签名/公证是第三步。
- 下载输出目录沿用 Python 核心默认值 `~/Downloads/tx/`。
- 旧 `main.py` / py2app 流程保留，后续共享 Swift 核心完成后再退役。
