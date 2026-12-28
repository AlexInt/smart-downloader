---
date: 2026-12-28
task: 自用 Smart Downloader 功能 Bug 修复
status: done
tags: [download, mac, ios, player, python, regression]
---

# 功能 Bug 修复

- 用户要求仅修功能 Bug，不考虑登录；不改变真实下载资料、不推送。本次保留用户原有 iOS project 和 ready watchdog 变更。
- 下载输出必须先暂存、验证、落位；旧下载失败/取消不可被破坏。Mac 不同任务通过独立 ID 关联和取消，直到成功导出 MP4 才结束。共享 HLS Range/清单和路径检查同源。
- iOS 下载限额、节流、观察者生命周期、取消与删除反馈；播放器的 seek 回调按序列及当前 item 校验。
- 缓存 SQL 失败回滚；Python 异步队列退出、切片偏移与同名文件隔离。
- Mac MP4 保留期需用户明确开启；外部播放记录未知，默认关闭。测试发现 NSURL 元数据缓存影响删除前复核，改用即时文件属性与 inode。
- 回归验证和未测边界以 HANDOFF §3 为准。七个功能提交均已本地完成。
