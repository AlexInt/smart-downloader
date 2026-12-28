---
date: 2026-12-28
task: 自用 Smart Downloader 剩余功能问题
status: done
tags: [mac, ios, performance, downloads, player]
---

本轮用户明确要求修复功能问题并直接提交、push，不再次询问。登录未修改。两处用户原有 iOS 修改仍未提交。
- 目录归属以站点和剧 ID 预留；旧同名目录无明确所有者时保留、不给任一剧猜归属。
- Mac 网页与 iOS 库扫描后台化，结果用 URL/代际/库版本验证，启动清理等初始快照并重新核对 inode。
- WebKit 请求超时/取消实际取消、移除临时文件和等待者；每任务 fetcher/engine 共享原切片预算，取消检查贯穿重试。
- 本地回环播放服务有连接、请求头、读写等待上限；倒置姿态回归先失败后通过。
- 真机慢拖、外部站点路由/真实 WebKit 行为待实机验收，不能把构建或合成夹具冒称现场复现。具体验收见 HANDOFF §3。
