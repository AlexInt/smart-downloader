#!/usr/bin/env bash
# iOS 冒烟构建（仅 macOS 运行，不属于 App 产物）
#
# 2026-12-12 起 iOS 源码依赖两个共享包（SwiftDownloadCore / PlayerCore），不再是
# 「一份文件列表直编」：先把包编成 dylib + swiftmodule，再把 iOS 侧依赖文件链进去。
#
# 用法：
#   bash iOS/smoke/build.sh          # 只构建 coretest / deduptest
#   cd iOS/smoke && SMARTDOWNLOADER_DIR="$PWD/out" ./coretest
#   cd iOS/smoke && SMARTDOWNLOADER_DIR="$PWD/out/dedup-fixture" ./deduptest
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

echo "== 编译 coretest"
swiftc -O -o coretest main.swift "${SMOKE_DEPS[@]}" "${LINK[@]}"

echo "== 编译 deduptest"
swiftc -O -o deduptest deduptest.swift "${SMOKE_DEPS[@]}" "${LINK[@]}"

echo "== 编译 datatest"
swiftc -O -o datatest datatest.swift "${SMOKE_DEPS[@]}" "${LINK[@]}"

echo "OK：coretest / deduptest / datatest 已更新"
