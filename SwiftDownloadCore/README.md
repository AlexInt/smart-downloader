# SwiftDownloadCore

跨平台下载核心（macOS / iOS），从 iOS `Downloads/Downloader.swift` 抽出平台无关部分。
**纯 Foundation + CommonCrypto**，不依赖 Combine / SwiftUI / WebKit / SQLite。

## 架构

| 文件 | 职责 |
|---|---|
| `Models.swift` | 状态快照 / 错误 / 任务入参（纯数据） |
| `PlaylistParser.swift` | m3u8 解析纯函数（多级选流、KEY/MAP/BYTERANGE/IV） |
| `Crypto.swift` | AES-128-CBC 裸解密（无填充） |
| `Network.swift` | `SDFetching` 协议 + URLSession 默认实现（TrustAll / Safari 头 / IP 直连 / fallback 注入） |
| `Engine.swift` | 流水窗口并发管线 + 本地 HLS 落盘 + 状态回调 |

## 平台差异靠注入，不靠条件编译扩散

- **WebKit 兜底（WAF TLS 指纹拦截时）**：`SDURLSessionFetcher.fallback` 由宿主注入——
  iOS 接 `WebKitFetcher`（WKDownload），Mac 可留 nil（必要时再接）。
- **输出目录**：`SDDownloadEngine.downloadsDir()` 读环境变量 `SMARTDOWNLOADER_DIR`；
  默认 macOS `~/Downloads/tx`、iOS `Documents/Downloads`。
- **状态回写**：核心发闭包，UI 层自行切主线程（Mac `DownloadService` 已切）。

## iOS 侧现状

iOS App **暂仍用** `iOS/SmartDownloader/Downloads/Downloader.swift` 的实现（已真机验证通过），
本包是 Mac 侧在用；待 Mac 侧跑稳后再评估 iOS 是否切换，避免动已验证的手势/播放链路。

## 验证

```bash
cd SwiftDownloadCore
swift test                       # 4 项解析单测
bash smoke/build.sh              # 编译端到端冒烟
SMARTDOWNLOADER_DIR=<目录> ./smoke/sdcoretest [m3u8 URL]   # Apple 测试流 181 片 → PASS
```

`SwiftDownloadCore/.build/` 与 `smoke/sdcoretest` 已 gitignore。
