#!/bin/bash
# Pass the Debug product directory of a locally built Mac Xcode project.
set -euo pipefail
cd "$(dirname "$0")/../../.."
P="${1:?Pass Xcode derivedDataPath/mac/Build/Products/Debug}"
D="$(mktemp -d)"
trap 'rm -rf "$D"' EXIT
python3 mac_app/smoke/poster-card/verify.py
xcrun swiftc -parse-as-library -I "$P" mac_app/SmartDownloaderMac/{MacPosterCard,PaperTheme}.swift \
    mac_app/smoke/poster-card/RenderCheck.swift "$P/SwiftDownloadCore.o" -lsqlite3 -o "$D/render"
"$D/render"
