#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# 生成/更新 Xcode 工程（XcodeGen 已安装：brew install xcodegen）
xcodegen generate --spec project.yml

APP="$PWD/build/SwiftDD/Build/Products/Debug/Smart Downloader.app"
xcodebuild \
  -project SmartDownloaderMac.xcodeproj \
  -scheme SmartDownloaderMac \
  -configuration Debug \
  -derivedDataPath build/SwiftDD \
  CODE_SIGNING_ALLOWED=NO \
  build

open "$APP"
echo "已打开：$APP"
