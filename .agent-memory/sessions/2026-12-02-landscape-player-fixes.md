---
date: 2026-12-02
session: session-f55dc733-633d-408b-9198-88dcf4badc40
task: 定位并修复横屏播放器三处 UI / 手势缺陷
status: done
tags: [player, landscape, gesture, probe, xcuitest]
files:
  - iOS/SmartDownloader/player/PlayerFullscreenControlsView.swift
  - iOS/SmartDownloader/player/PlayerFullscreenController.swift
  - docs/agents/conventions-player.md
  - HANDOFF.md
---

# 横屏播放器三处缺陷：残留细线 / 更多浮层压锁定钮 / 亮度音量随帧率加倍

## 目标

用户实报「横屏界面 UI 和手势有问题，不好描述」，要求在模拟器里自证定位，并用日志记录分析过程。

## 结论先行

定位并修掉三处：① 全屏收起后底部残留的 2pt 细进度线（用户所说「白条」）——改为只在清屏模式保留；
② 「更多」浮层卡片右缘压进锁定钮一半——浮层打开期间右栏整列淡出、三条关闭路径都恢复；
③ 亮度/音量竖滑增量随刷新率加倍（120Hz 一滑到底）——按 `dt*60` 折回 60Hz 基准。
模拟器三向取证（像素扫描 + XCUITest 触控探针 + PLAYER_DBG 日志）复测通过，5 个探针用例全绿；
**手感与亮度实际生效幅度待用户真机确认**（模拟器 `UIScreen.brightness` 写入无效）。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 细进度线只在 `isCleanScreen` 保留 | 普通收起应全清；清屏时它才是唯一进度指示 | 彻底删掉（丢清屏下的进度暗示）；保持现状（用户已实报） |
| 浮层打开时右栏整列淡出 | 卡片必然压锁定钮，且浮层遮罩让两钮本就点不到，留着只会被劈成两半 | 只压锁定钮（右栏不对称）；挪卡片（会盖住更多按钮箭头） |
| 亮度/音量按 `dt*60` 归一 | 每事件累加速度正比于事件频率，ProMotion 是 60Hz 两倍 | 改按位移而非速度累加（改变既有手感，需重新调灵敏度） |

## 踩坑

- **像素取证要看 min 通道**：白线是半透明白叠在彩色视频上，`mean(R,G,B)` 最大值会被彩色内容带偏，只有 min 通道的抬升才稳定。滚动中位数作基线，阈值 lift>8 再人工看 crop。
- **XCUITest 截图默认是竖屏原生分辨率**：全屏（容器自转）画面必须 `rotate(90, expand=True)` 后才是横屏观感，坐标换算 `local_x = image_x/3`、`local_y = image_y/3 + 44.8`。曾把竖屏截图当横屏读，误以为「点更多按钮弹出的是抽屉」。
- **探针时序**：启动后 4.5s 内截图会抓到抽屉滑入/控件淡入的中间态，必须等动画结束再断言。
- **`simctl install` 可能换数据容器**：日志路径里的 Application UUID 会变，脚本里写死路径会失效，每次用 `find ... -name player-dbg.log` 现查。

## 未完成 / 下一步

- [ ] 用户真机看三处修复的手感（尤其 120Hz 上亮度/音量速度，日志 `adjust` 行已带 `dt/rate/step`）
- [ ] `HANDOFF.md` §4 第 3 条「带外慢速横拖仍可能起 2x」属可接受边界，未动
- [ ] 架构评审 ⑩（播放域可测接缝）可拿 `iOS/smoke/out/ltest` 这套探针当雏形

## 可复用经验

横屏（容器自转）域的视觉断言不要靠眼看截图，走「XCUITest 定态截图 + min 通道行扫描 + PLAYER_DBG 对账行」三件套，
把 `local_y = px/3 + 44.8` 记牢；时间类缺陷（增量、节流）一律先问「是否正比于事件频率」。
