---
date: 2026-12-04
session: session-b411542a-5e23-4d97-bda1-a47e582bd1e5
task: 定位并修复 iOS 首次进站「年龄弹框只剩半透明层」的成因，Mac 侧取证
status: partial
tags: [browser, age-gate, ad-cleaner, wkwebview]
files:
  - iOS/SmartDownloader/Browser/AgeGateScript.swift
  - iOS/SmartDownloader/Browser/AdCleanerScript.swift
  - iOS/smoke/ageprobe.swift
  - iOS/smoke/agegate-fixture.html
  - docs/agents/conventions-browser-downloads.md
---

# 浏览页年龄门被广告词表误删（iOS 首次进站只剩半透明背板）

## 目标

用户实报：iOS 重装后第一次进 www.yeguodj.com，浏览页像被半透明层压住、年龄弹框看不到。
要在不改站点的前提下定位成因并修好自动放行。

## 结论先行

- **「视口太矮把弹窗裁出屏幕」不成立**：Mac 探针在 402×620 / 402×874 / 375×560 三档下，
  弹层 `scrollH=clientH=视口高`、确认按钮 399–447 全在可视区，自动点击 1 次即 `age-ok`。
- **能复现的成因是「我们自己的广告词表删掉了年龄门正文」**：站点弹窗正文容器类名是
  `.popup-ad`，命中 `AdCleanerScript` 词表 → CSS 预隐藏 + MutationObserver 0.3s 内同步删除，
  只剩半透明背板，年龄门脚本也因按钮不可见永不点击。合成页 `iOS/smoke/agegate-fixture.html` 一模一样复现。
- 修复已落地并在 Mac 上验证（合成页正反用例 + 真实站点 402×569/402×874 复跑通过）；
  **iOS 真机首次进站仍未验**（需用户重装清站点存储后看 `BROWSER:` 日志）。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 判定放在「命中词表之后、删除之前」 | 全量扫描每个节点都量 rect 会强制布局，视频站一屏几百节点顶不住 | 对每个新增节点先判年龄门 |
| 判定放「站点自己藏的就 return」之前 | 浮层根节点本身命中词表时，它在检查时正是 `visibility:hidden`，那个 return 会让保护永远走不到 | 只靠 `hasRealContent`（正文被藏后永远判空层） |
| 用 `inline !important` 还原可见性 | 词表是 `visibility:hidden !important`，只有行内 `!important` 能盖过；且不动 `display`，站点自己 `display:none` 的保持原样 | 改 CSS 选择器加 `:not([role="dialog"] *)`（老 Safari 不支持复杂 :not，会整条规则失效） |
| `gaveUp` 按弹窗节点算，不再永久放弃 | 冷加载水合会重渲染弹窗，旧节点的 4 次失败不该锁死新节点 | 放宽到更多次（仍是同一节点上重试，解决不了重渲染） |

## 踩坑

- 站点的年龄门正文类名就是 `.popup-ad`：**广告词表的误伤对象可能正是站点自己的合法弹窗**，
  只看「类名像广告」就删会连用户要点的按钮一起删掉。
- 卡在「M 上不复现」时，别急着按症状猜改法：先把探针视口换成 App 网页区实际尺寸（569pt 高）
  量一遍几何，几何排除掉之后，再回到「我们自己的脚本做了什么」这条线。
- WKWebView 的 `console.log` 不进 Xcode 控制台，所有判定都得经 messageHandler 回传；
  Mac 探针用非持久化存储就能每次复现「重装后第一次进站」。

## 未完成 / 下一步

- [ ] iOS 真机重装后首次进站验证：`BROWSER: ageGate scan/unhide/clicked/confirmed`、
      `BROWSER: adClean ageGateKept`，确认弹框完整可见、无残留遮罩。
- [ ] 若真机仍复现，抓日志区分：弹窗出现晚于 30s / 站点按 UA 发另一套 DOM / 还有别的层被误删。

## 可复用经验

- 「广告清理误伤站点合法弹窗」是通用风险：任何按类名删节点的清理，都要给「年龄门/登录框」
  这类必须保留的弹层留一条**内容判据**（年龄词 + 正向按钮），而不是靠类名白名单。
