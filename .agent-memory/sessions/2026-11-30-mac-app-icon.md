---
date: 2026-11-30
session: unknown
task: 给 Mac App 补上缺失的 App 图标（与 iOS 同设计稿图层合成）
status: done
tags: [macos, app-icon, design-asset, swift]
files:
  - docs/design/appicon-src/compose_macos_icon.swift
  - mac_app/SmartDownloaderMac/Assets.xcassets/AppIcon.appiconset/
  - mac_app/SmartDownloaderMac.xcodeproj/project.pbxproj
  - AGENTS.md
  - HANDOFF.md
  - mac_app/README-SWIFT.md
---

# Mac App 图标补齐

## 目标

Mac App 之前完全没有图标资产（无 `Assets.xcassets`、无 `AppIcon`），用设计稿同一套图层补一个。

## 结论先行

已补齐：`mac_app/SmartDownloaderMac/Assets.xcassets/AppIcon.appiconset`（11 个尺寸 + Contents.json），
由 `docs/design/appicon-src/compose_macos_icon.swift` 从设计稿三层（`19:364` 记号 / `19:367` 印章 /
`19:368` 印文）合成。Debug 构建通过，产物含 `AppIcon.icns`，`Info.plist` 有 `CFBundleIconName=AppIcon`。
Finder/Dock 的实际显示效果待用户确认。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 复用设计稿图层机械合成，不重画记号 | AGENTS 明令禁止在代码里重画记号（曾返工一次） | 手绘一个「像」的图标 |
| macOS 形状自绘：824×824 圆角矩形 + 100pt 留白，圆角 185.4 | macOS 系统不遮罩，形状得自己画；824/185.4 接近 Big Sur 图标比例 | 直接复用 iOS 的整幅纸方图（Dock 里会是个方块） |
| 与 iOS 用同一批图层与同一相对摆位，只改形状与留白 | 两端品牌资产同源；差别只在平台形状 | 给 macOS 另做一版构图（会产生第二份真相） |
| 输出经典多尺寸 iconset（16→512@2x + 1024） | 所有 Xcode 版本 actool 都认，不依赖「单尺寸 mac 图标」新特性 | 只给单张 1024（依赖新 Xcode 行为） |
| 图标放在 `SmartDownloaderMac/Assets.xcassets`（目录源内） | XcodeGen 扫目录源自动进 Resources，无需在 project.yml 手写资源条目 | 在 project.yml 单独加一条（会与目录源重复） |

## 踩坑

- 沙箱里 `swift`/`xcodebuild` 会因 `~/.cache/clang/ModuleCache` 与 `~/Library/Caches/org.swift.swiftpm`
  不可写而失败（`unable to load standard library`）。解法：设
  `CLANG_MODULE_CACHE_PATH=/tmp/...` `SWIFT_MODULECACHE_PATH=/tmp/...`，并对 xcodebuild 放行工作区外写权限。
- XcodeGen 生成工程时会自动写 `ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon`（只要目录里有
  `AppIcon.appiconset`），不用手加；但目录源里新增 `.xcassets` 后要重新 `xcodegen generate` 才会进 Resources。

## 未完成 / 下一步

- [ ] 用户在 Finder/Dock 目视确认图标观感（缩放后印章是否够清晰）。
- [ ] 若要改构图（如恢复墨底 `#14171A` + 纸面板的设计稿原样），先改设计稿再重跑脚本，别在脚本里加形状。

## 可复用经验

- 同一套品牌资产跨 iOS/macOS 时，**只让脚本参数化平台形状与留白**，不要复制出第二份合成脚本，
  否则两端图标迟早跑偏。
