#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/../../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/sd-perf-XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
export SMARTDOWNLOADER_DIR="$work"
export SD_FFMPEG="$(command -v ffmpeg)"
"$SD_FFMPEG" -hide_banner -loglevel error -f lavfi -i 'color=c=black:s=32x32:r=25' \
  -t 0.4 -an -c:v libx264 -pix_fmt yuv420p -f mpegts "$work/fixture.ts"
scratch="${SD_PERF_SCRATCH:-$work/build}"
swift build --package-path "$repo/SwiftDownloadCore" --scratch-path "$scratch"
bin="$(swift build --package-path "$repo/SwiftDownloadCore" --scratch-path "$scratch" --show-bin-path)"
if [[ -f "$bin/libSwiftDownloadCore.a" ]]; then
  module="$bin"
  objects=("$bin/libSwiftDownloadCore.a")
else
  module="$bin/Modules"
  objects=("$bin"/SwiftDownloadCore.build/*.o)
fi
swiftc -I "$module" "$repo/mac_app/SmartDownloaderMac/MacDownloadProgressRelay.swift" \
  "$repo/mac_app/SmartDownloaderMac/DownloadService.swift" \
  "$repo/mac_app/smoke/download-performance/main.swift" "${objects[@]}" -lsqlite3 -o "$work/check"
"$work/check"
