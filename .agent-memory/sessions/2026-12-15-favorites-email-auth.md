---
date: 2026-12-15
session: unknown
task: 双端复用邮箱密码登录和注册
status: done
tags: [ios, macos, favorites, auth]
files: [SwiftDownloadCore/Sources/SwiftDownloadCore/FavoriteSync.swift, SwiftDownloadCore/Sources/SwiftDownloadCore/FavoriteSyncHTTP.swift, iOS/SmartDownloader/Settings/FavoriteSyncAccountView.swift]
---

# 收藏共享改用邮箱密码

## 目标

用同一个邮箱账号在 iPhone 和 Mac 同步收藏，简化登录与开发签名。

## 结论先行

两端改用共享邮箱密码注册及登录，并移除 Apple 登录能力和固定 Team。共享核心在 SwiftPM、iOS 模拟器和 macOS 各通过 68 个 XCTest。
生产共享客户端双会话验证登录、增删、重连和续期，两端界面运行验证到未登录设置页。

## 关键决策与取舍

| 决策 | 原因 |
| --- | --- |
| 共享账号表单、HTTP 入口及会话流程 | 两端复用已有同步生命周期，注册和登录共用一种会话响应 |
| 邮箱按后端 trim 且以 UTF-16 校验长度，密码原样提交 | 与后端 JavaScript 的字符串语义一致 |
| 用独立 SQLite 库、Keychain 服务和生产会话做联调 | 可以核对真实协议、续期和墓碑，同时隔离正常 App 数据 |

## 踩坑

模拟器和 Mac 的 ad-hoc 构建能验证 App 启动。Personal Team 的 profile 仍需使用对应 Apple ID 和实际设备验证。

## 未完成 / 下一步

- 真机验收按 [HANDOFF.md §4](../../HANDOFF.md#4-仍待确认的问题真正开着的) 执行。

## 可复用经验

本机联调生产账号时，仅在测试进程中读取授权凭据，单独隔离数据库和 Keychain，结束时确认远端测试收藏已取消且本地会话已删除。
