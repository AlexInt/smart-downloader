---
date: 2026-11-28
session: unknown
task: 原生顶栏、首页、下载浮层统一纸本浅深主题
status: done
tags: [macos, swiftui, theme, paper]
files: []
---

# macOS UI 主题对齐 iOS 纸本视觉

## 目标

用户要求「mac 的 UI 主题要和 iOS 一致」。

## 结论先行

- 新增 `PaperTheme.swift`：19 个纸本 token 与 iOS `DWColor.paper*` 浅/深值逐项一致（脚本校验 `token parity: True`）。
- 原生顶栏改纸底/墨字/朱砂、22pt 边距、52pt 行高；后退/前进/刷新直接复用 iOS `PaperGlyphs.swift`。
- 首页改「观影」纸本卡片，移除 emoji 与系统蓝，支持浅深色。
- Swift 壳右下角下载浮层改纸本/朱砂，深色模式走同一套动态色；旧 pywebview 工具栏保持原样。
- 窗口与显示名统一为「观影」。提交 `1925ddb`，Debug/Release 构建通过，App 已重新打开。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| macOS 镜像 iOS token，不直接编译 iOS DesignTokens | iOS 文件依赖 UIKit，macOS 编译不过；镜像值可脚本校验 | 强塞 UIKit 版 token（编译失败） |
| 直接复用 PaperGlyphs.swift | 文件只有 SwiftUI Shape，跨平台可编译，图标几何同源 | Mac 重画一套 SF Symbol（字形/线宽漂移） |
| 只改 Swift 壳浮层，旧 pywebview 工具栏不动 | 新壳是交付入口，旧壳保留回退 | 同时改旧壳（扩大回归面） |
| 首页品牌改「观影」 | 与 iOS 显示名一致 | 保留 Smart Downloader（两端品牌不一致） |

## 踩坑

- `NSColor` 的 RGB 初始化器是小写 `init(srgbRed:green:blue:alpha:)`，不是 UIKit 的 `sRGBRed`。
- 动态色表达式拆成 red/green/blue 三个局部常量，避免 Swift 类型检查超时。

## 未完成 / 下一步

- [ ] 真机浅色/深色各看一次顶栏、首页、下载浮层（项目禁止浏览页截图，只能目视确认）
- [ ] 第二步共享 Swift 下载核心时，把 PaperTheme 与 iOS token 的脚本校验固化成测试

## 可复用经验

- 跨平台同一套视觉：色值用脚本逐项对账，矢量图元直接共享源文件，比人工记「两边一样」可靠。
