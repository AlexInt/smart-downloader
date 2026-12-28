#!/usr/bin/env bash
# iOS 冒烟构建（仅 macOS 运行，不属于 App 产物）
#
# 2026-12-12 起 iOS 源码依赖两个共享包（SwiftDownloadCore / PlayerCore），不再是
# 「一份文件列表直编」：先把包编成 dylib + swiftmodule，再把 iOS 侧依赖文件链进去。
#
# 用法：
#   bash iOS/smoke/build.sh          # 构建全部冒烟/调查工具
#   cd iOS/smoke && SMARTDOWNLOADER_DIR="$PWD/out" ./coretest
#   cd iOS/smoke && SMARTDOWNLOADER_DIR="$PWD/out/dedup-fixture" ./deduptest
#   cd iOS/smoke && SMARTDOWNLOADER_DIR="$PWD/out/data-fixture" ./datatest
#   cd iOS/smoke && ./videocli "<剧集页URL>"          # 真实站点取 m3u8
#   cd iOS/smoke && ./ageprobe "<首页URL>" 20 both    # 年龄门/广告清理探针（本地 fixture 见文件头）
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd ../.. && pwd)"
OUT="$PWD/out/modules"
mkdir -p "$OUT"

echo "== 编译共享包模块 → $OUT"
swiftc -O -emit-library -emit-module -module-name SwiftDownloadCore \
  -o "$OUT/libSwiftDownloadCore.dylib" \
  -emit-module-path "$OUT/SwiftDownloadCore.swiftmodule" \
  "$ROOT"/SwiftDownloadCore/Sources/SwiftDownloadCore/*.swift

swiftc -O -emit-library -emit-module -module-name PlayerCore \
  -o "$OUT/libPlayerCore.dylib" \
  -emit-module-path "$OUT/PlayerCore.swiftmodule" \
  "$ROOT"/PlayerCore/Sources/PlayerCore/*.swift

# iOS 侧依赖（App 源文件直编；只取冒烟需要的，不含 UIKit/SwiftUI 页面）
SMOKE_DEPS=(
  ../SmartDownloader/Shared/DownloadModels.swift
  ../SmartDownloader/Shared/DramaModels.swift
  ../SmartDownloader/Shared/PlaybackProgress.swift
  ../SmartDownloader/Downloads/Downloader.swift
  ../SmartDownloader/Downloads/StaleDownloadService.swift
  ../SmartDownloader/Settings/DownloadRetentionPreferences.swift
  ../SmartDownloader/Downloads/DiskUsageService.swift
  ../SmartDownloader/Drama/DramaCache.swift
  ../SmartDownloader/Drama/DramaDatabase.swift
  ../SmartDownloader/Drama/DramaDetailData.swift
  ../SmartDownloader/Drama/EpisodeActionsStore.swift
  ../SmartDownloader/Drama/RecommendedDrama.swift
  DramaCoverCacheStub.swift
  ../SmartDownloader/Infra/WebKitFetcher.swift
)

LINK=(-I "$OUT" -L "$OUT" -lSwiftDownloadCore -lPlayerCore
      -Xlinker -rpath -Xlinker "$OUT")
# 只链核心（不含 iOS App 源文件）的工具
CORE_ONLY=(-I "$OUT" -L "$OUT" -lSwiftDownloadCore
           -Xlinker -rpath -Xlinker "$OUT")

echo "== 编译 coretest"
swiftc -O -o coretest main.swift "${SMOKE_DEPS[@]}" "${LINK[@]}"

echo "== 编译 deduptest"
swiftc -O -o deduptest deduptest.swift "${SMOKE_DEPS[@]}" "${LINK[@]}"

echo "== 编译 datatest"
swiftc -O -o datatest datatest.swift "${SMOKE_DEPS[@]}" "${LINK[@]}"

# 站点调查工具：请求头 / AES 已归核心，自身只留协议编排与输出
# （单文件 + @main 需要 -parse-as-library，否则 swiftc 会把它当 main.swift 脚本）
echo "== 编译 dumpdrama / videocli"
swiftc -O -parse-as-library -o dumpdrama dumpdrama.swift "${CORE_ONLY[@]}"
swiftc -O -parse-as-library -o videocli videocli.swift "${CORE_ONLY[@]}"

# WebKit 探针：ageprobe 的脚本在核心里，wkrouteprobe 不依赖任何共享代码
echo "== 编译 ageprobe / wkrouteprobe"
swiftc -O -parse-as-library -o ageprobe ageprobe.swift "${CORE_ONLY[@]}" -framework AppKit -framework WebKit
swiftc -O -o wkrouteprobe wkrouteprobe.swift -framework AppKit -framework WebKit

# playtest 要用 App 自己的本地 HLS 服务（它依赖 iOS 的 DownloadEngine.downloadsDir，
# 所以连同 iOS 依赖集一起编）
echo "== 编译 fetchtest / playtest"
swiftc -O -o fetchtest fetchtest.swift
swiftc -O -parse-as-library -o playtest playtest.swift \
  ../SmartDownloader/Infra/LocalMediaServer.swift "${SMOKE_DEPS[@]}" "${LINK[@]}" \
  -framework AVFoundation -framework Network

echo "OK：coretest / deduptest / datatest / dumpdrama / videocli / ageprobe / wkrouteprobe / fetchtest / playtest 已更新"
