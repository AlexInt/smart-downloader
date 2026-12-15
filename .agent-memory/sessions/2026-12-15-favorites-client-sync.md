---
date: 2026-12-15
session: orca_session_id:c232b3f5-886c-43ed-aaf2-c69ee87b9c04
task: 接入收藏同步、本地验收和 Apple 签名交接
status: done
tags: [sync, favorites, ios, macos]
files: [SwiftDownloadCore, iOS, mac_app]
---

# iOS 与 macOS 收藏共享客户端

## 结论先行

共享核心负责 v5 迁移和收藏同步，两端设置页接入系统 Apple 登录。两端使用相同的 HTTP 与 SQLite 测试夹具验证时序、快照和墓碑。真实设备验收状态见 HANDOFF §4。

## 关键决策与取舍

- 同步响应只确认本轮实际发送的本地版本。尚未发送或在途更新的 dirty 行留到下一轮。账号生命周期代际挡住退出或换账号后的迟到回调。
- 收藏版本使用 Unix 毫秒，与后端 RPC 对齐。SQLite 快照只补空剧名，已有集数和完整详情受到保护。

## 踩坑

- XcodeGen 2.46 会把嵌套 target attributes 写成字符串。Mac 生成工程通过签名 entitlement 配置 Apple 能力，iOS 的受版本控制工程保留结构化 capability。
- iOS 工程里的包 scheme 没有 Test Action，从 SwiftDownloadCore 目录直接运行独立 scheme 可在两平台执行完整 XCTest。无签名模拟器不能读 Keychain，本地 ad-hoc 签名可验证未登录启动。

## 未完成

见 HANDOFF §4。
