---
date: 2026-11-30
session: unknown
task: 按新版 AGENTS.md 核对并更新 Mac A/B/C1/C2 的状态与规则文档
status: done
tags: [macos, docs, consistency]
files:
  - HANDOFF.md
  - TODO.md
  - README.md
  - docs/agents/conventions-data.md
  - docs/agents/conventions-drama-profile.md
---

# Mac C1/C2 文档收口

## 目标

按新版 `AGENTS.md` 统一 Mac A/B/C1/C2 的状态描述与规则文档，清掉旧口径。

## 结论先行

已更新交接、待办、README 与两份域约定：Mac 现状、B4/B6 描述、多形态表述、
C1 数据层与 C2 站点接口映射均已对齐代码。未改代码，未重跑构建或测试。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 现状只更新 `HANDOFF.md`，`TODO.md` 保留打勾清单 | 沿用文档单一来源规则，避免状态多处漂移 | 在各 README/约定里再写一份当前进度 |
| 域约定只补 Mac 实现映射，不改写 iOS 规则 | Mac 与 iOS 共用口径，但主语不同；原规则仍以 iOS 为准 | 把 iOS 全文复制成 Mac 版 |
| `pywebview` 只保留在“旧入口/OST 兼容层”语境 | 新壳已切 WKWebView；直接删除会让历史文件树失真 | 全文抹掉该词 |

## 踩坑

- `agent-memory/scripts/new.sh` 自动给 slug 前置当天日期；slug 若已带日期会生成
  `2026-11-30-2026-11-30-...` 重复前缀。传不带日期的 slug，或手工改文件名与索引。
- 文档收口不能只改“当前状态”：B4 的桥接线、B6 的“暂无行为数据”这类**能力缺口注释**
  会残留在已完成项里，搜索关键词时要一起扫描。

## 未完成 / 下一步

- [ ] 真实站点联网与 Mac 真机下载链路仍未验，等实际验证后再更新 `HANDOFF.md`。

## 可复用经验

能力落地后做文档收口时，按「状态文档 → 打勾清单 → README/入口说明 → 域约定映射」
四层顺序扫一遍，并用关键词搜索旧桥接、旧能力缺口和旧 dated 状态行。
