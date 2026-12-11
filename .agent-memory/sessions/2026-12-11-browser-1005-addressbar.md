---
date: 2026-12-11
session: browser-1005-addressbar
task: 修浏览页连 Shadowrocket 后 -1005「网络连接已中断」+ 失败时地址栏被清空
status: done
tags: [browser, network, webview]
files: [iOS/SmartDownloader/Browser/BrowserView.swift]
---

# 浏览页 -1005 与地址栏清空修复（Shadowrocket 全局路由定案）

## 结论先行

- **-1005 不是 App bug**：Shadowrocket「全局路由=配置」把 yeguodj.com 分流直连，等于没代理仍撞 WAF；用户切「代理（Global）」后站点立开，App 内也正常（年龄门自动确认、广告清理、滚动解锁全链路日志确认）。
- **地址栏清空是真 bug，已修**（`952378f`）：导航失败瞬间 `webView.url` 变 nil，KVO 无条件回写空串。现 KVO 跳过空串 + `didFailProvisionalNavigation` 回填 `lastMainURL`，按「前往」即可重试。
- 失败提示卡（错误码+换网/开代理建议）仍未做，待用户拍板。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 失败时主动回填失败目标而非只防空串 | 用户可直接重试，不用重新输入 | 只跳过空串（地址栏停在旧页地址，语义错） |
| 浏览页不做 IP 直连/fake-ip | WKWebView 无连接层/代理 API；实测该站主站拒 IP 直连（TLS 握手期 RST，与 CDN「按 SNI 掐」方向相反） | 复用下载链路的 IP 直连 |

## 踩坑

- 同一站点不同域名行为不同：`www.yeguodj.com` 301 → `yeguodj.com`，Mac 本地 DNS 是 fake-ip 段（198.18.x）说明 Mac 走了代理——「Mac 能开手机不能」先查代理分流再查代码。
- 判 -1005 vs -1001 有诊断价值：-1005 = 连接建立后被 RST（分流直连/出口被掐），-1001 = 根本连不上。

## 未完成 / 下一步

- [ ] 失败提示卡（明显错误态 + 「换网/开代理」建议）：用户拍板后做
- [ ] -1005 时可提示「检查代理分流是否把站点直连了」

## 可复用经验

- 用户报「App 打不开某站」时先问代理工具分流模式（配置 vs 全局）+ 用 Safari 同址对照，一次分清网络问题与 App 问题。
