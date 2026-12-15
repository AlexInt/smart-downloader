---
date: 2026-12-11
session: session-5ae76cef-43a8-4214-9d8e-97b587b29126
task: Mac 设置页补齐对齐 iOS（外观/启动/快捷站点/恢复默认）
status: done
tags: [mac, settings, ios-parity]
files: [mac_app/SmartDownloaderMac/MacSettingsView.swift, mac_app/SmartDownloaderMac/MacAppearanceStore.swift, mac_app/SmartDownloaderMac/MacLaunchTab.swift, mac_app/SmartDownloaderMac/MacQuickLinkStore.swift, mac_app/SmartDownloaderMac/SmartDownloaderMacApp.swift, mac_app/SmartDownloaderMac/BrowserView.swift]
---

# Mac 设置页补齐对齐 iOS（外观/启动/快捷站点/恢复默认）

## 目标

用户「与 iOS 比设置里的内容缺的太多」：把 Mac App 设置页补到与 iOS 设置页同组同口径。

## 结论先行

做成了：设置页六组齐（显示·外观 / 启动进入 / 浏览·Web 剧集页开关 / 浏览页快捷站点增删改+默认单选 / 下载管理·保留期 / 关于·恢复默认带确认）；新增三个 Service（MacAppearanceStore / MacLaunchTab / MacQuickLinkStore），App 根下发外观与启动页，浏览页地址栏下方显示快捷站点条。`xcodebuild` BUILD SUCCEEDED，commit `308a74f`（feat/player-package）。
没做成/未做：视觉与交互未自验（等用户开 App 点验）；「播放器·全屏手势调节音量」Mac 无原生播放器，不设。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 只补齐 Mac 真正有的能力，不编造 iOS 专属项 | Mac 无原生播放器（视频走 WKWebView），音量手势项无处生效 | 逐行照抄 iOS 全部设置项 |
| 外观改动写入即 `NSApp.appearance` 下发（唯一入口） | 与 iOS「写入即全局生效、根部下发一次」同规；NSApp.appearance 是 Mac 对应物 | 只在启动时应用、设置页改完要重启 |
| 启动页只存不跳（下次启动生效） | 与 iOS 脚注口径一致，避免把用户从当前页掀走 | 选完立刻切侧边栏 |
| 恢复默认全量回默认 + 确认弹窗 | iOS restoreDefaults 就是全量；只重置部分会名不副实 | 沿用旧的只重置保留期 |

## 踩坑

- **上一轮会话留了半成品**：MacSettingsView 已引用 `quickLinkRow`/`appearancePicker`/`launchPicker`/`linkEditor` 但四个成员没写（不可编译），三个新 Store 也没接进 App 根（设置行存在但不生效）。接手先 `xcodebuild` 验一遍再改，别信「文件在就是好的」。
- 用户当时开的实例是 Xcode DerivedData 路径的旧构建（另有一个我 open 的新实例），两个同名 App 并存——用户看到的可能是旧版设置页；点验前先退出旧实例。
- Mac 构建 `xcodebuild` 同样要关沙箱：SPM 解析要写 `~/Library/Caches/org.swift.swiftpm`，沙箱内报 `cannot open … ManifestLoading … (Operation not permitted)`（AGENTS 只记了 iOS keychain 坑，Mac 是 SPM 缓存坑）。

## 未完成 / 下一步

- [ ] 用户开新构建点验设置页：六个组、三个选择浮层、站点编辑器增删改、恢复默认确认、外观即时生效、重启落在所选启动页
- [ ] 浏览页快捷站点条随设置改动的即时刷新（现在是页面重建时才重读，与 iOS「切回时重读」同口径，可接受）

## 可复用经验

- 中断会话留下的 Swift 半成品，第一步永远是编译一遍确认断点在哪，再续做。
