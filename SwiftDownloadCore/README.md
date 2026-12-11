# SwiftDownloadCore

跨平台核心（macOS / iOS），从 iOS `Downloads/Downloader.swift` 抽出平台无关部分，并补齐 Mac App 所需的剧集数据层与站点接口。
下载引擎为**纯 Foundation + CommonCrypto**；SQLite 数据层用系统 `SQLite3`，全包不依赖 Combine / SwiftUI / WebKit，也不依赖任何第三方库。

## 架构

| 文件 | 职责 |
|---|---|
| `Models.swift` | 状态快照 / 错误 / 任务入参（纯数据） |
| `PlaylistParser.swift` | m3u8 解析纯函数（多级选流、KEY/MAP/BYTERANGE/IV） |
| `Crypto.swift` | AES-128-CBC 裸解密（无填充） |
| `Network.swift` | `SDFetching` 协议 + URLSession 默认实现（TrustAll / Safari 头 / IP 直连 / fallback 注入） |
| `Engine.swift` | 流水窗口并发管线 + 本地 HLS 落盘 + 状态回调 |
| `Queue.swift` | 多任务队列（全局 4 集并行 + 同 URL 去重） |
| `MP4Exporter.swift` | macOS 单文件 MP4 导出（ffmpeg `-c copy` 无损重封装） |
| `Library.swift` | 已下载库扫描 / 同集去重 / 删除 |
| `StaleCleaner.swift` | 保留期清理（播放守卫走 C1 行为数据） |
| `DramaModels.swift` | 剧集/站点纯数据模型（C1/C2） |
| `DramaDatabase.swift` | SQLite 统一连接与迁移（schema v4，与 iOS 逐字一致） |
| `DramaCacheService.swift` / `EpisodeActionsService.swift` / `DramaSocialService.swift` | 剧与集缓存（详情整包落库）/ 集级行为数据 / 收藏与更新红点 |
| `DramaAPI.swift` | 站点剧集接口：token 缓存、AES 解密、全剧集直链（常量从 `video_auto.py` 解析） |

## 平台差异靠注入，不靠条件编译扩散

- **WebKit 兜底（WAF TLS 指纹拦截时）**：`SDURLSessionFetcher.fallback` 由宿主注入——
  iOS 接 `WebKitFetcher`（WKDownload），Mac 可留 nil（必要时再接）。
- **输出目录**：`SDDownloadEngine.downloadsDir()` 读环境变量 `SMARTDOWNLOADER_DIR`；
  默认 macOS `~/Downloads/tx`、iOS `Documents/Downloads`。
- **状态回写**：核心发闭包，UI 层自行切主线程（Mac `DownloadService` 已切）。
- **站点接口**：`SDDramaSession` 的 `apiPost` 可注入，单测离线构造加密信封；账号/AES 常量运行时从 `video_auto.py` 解析，代码中不硬编码站点。

## iOS 侧现状

iOS App **暂仍用** `iOS/SmartDownloader/Downloads/Downloader.swift` 的实现（已真机验证通过），
本包是 Mac 侧在用；待 Mac 侧跑稳后再评估 iOS 是否切换，避免动已验证的手势/播放链路。

## 验证

```bash
cd SwiftDownloadCore
swift test --filter <Suite>      # XCTest 用例（当前工具链下直接 swift test 可能显示 0 tests）
bash smoke/build.sh              # 编译端到端冒烟
SMARTDOWNLOADER_DIR=<目录> ./smoke/sdcoretest [m3u8 URL]   # Apple 测试流 181 片 → PASS
```

`SwiftDownloadCore/.build/` 与 `smoke/sdcoretest` 已 gitignore。
