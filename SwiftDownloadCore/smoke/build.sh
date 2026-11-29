#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# SwiftPM 的 library target 不产出 .a，冒烟脚本直接把源文件一起编译，避免链接器找不到库。
swiftc -O \
  -I "$(swift build -c release --show-bin-path)/Modules" \
  -o smoke/sdcoretest \
  Sources/SwiftDownloadCore/*.swift \
  smoke/main.swift
echo "built: smoke/sdcoretest"
