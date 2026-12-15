---
date: 2026-12-15
session: 4751ce81-99f3-4398-9623-9c97d79309b0
task: 在 backend/ 写收藏同步 v1 方案
status: done
tags: [backend, sync, supabase, vercel]
files: [backend/README.md]
---

# 收藏同步方案（Vercel + Supabase）

## 目标

用户（cloud bot）要求在 `backend/` 写一份 Vercel + Supabase 同步收藏的开发方案，要求最简单、最有效。

## 结论先行

- 方案落在 `backend/README.md`（仅方案，尚未写实现代码）：Sign in with Apple → Supabase Auth；Vercel 三个薄接口（apple / refresh / favorites.sync）；Postgres 一张 `favorites` 表 + 一个 `apply_favorite_changes(jsonb)` 函数做 LWW 合并并返回用户全量（含墓碑）；客户端全量推拉、无游标、无封面同步。
- 方案里的迁移 SQL 已用一次性 Postgres 17 容器实跑验证：建表/RLS/函数语法、LWW、墓碑、重复键取最大、跨用户隔离全部通过。
- 未做：后端接口实现、客户端改造（schema v5 等）都等 cloud / 用户排期。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| App 只连 Vercel 薄网关，合并放 Postgres 函数 | 一个 base URL、不放 Supabase key 进 App、单事务无读改写竞态 | App 直连 PostgREST；Vercel 里写合并逻辑 |
| 时间字段统一 Unix 毫秒 bigint | Swift/JS/SQL 都直接比数字，免时区与格式解析 | timestamptz + ISO8601 字符串 |
| 本地 `drama_favorites` 原地软删（加 updated_at/deleted_at/dirty 三列） | 单表单真相，UI 查询只加 `deleted_at IS NULL` | 另建 outbox 表（两份状态易分叉） |
| 每次 sync 推 dirty + 拉全量（含墓碑） | 收藏量小，无游标、无分页、离线任意久也能收敛 | 增量游标分页 |
| 同步快照只带 `name` + `episode_count`，异端 `upsertStub` 只补空 | 保证异端收藏卡片不消失；不碰详情缓存 | 同步封面（最重，v2） |
| v1 登录不带 nonce | GoTrue 对 Apple 原生 id_token 的 nonce 有 hex/base64url 编码问题，且钥匙串复用凭据会省 nonce | 照搬 Web 的 nonce 流程 |
| 不改 `site` 规范化 | 本地 7 张表以 site 为键，迁移风险大于收益 | 这时统一 www/https |

## 踩坑

- 无（本回合只写方案；SQL 验证时发现 `docker exec` 读 heredoc 必须加 `-i`，否则 psql 拿到空输入，非方案问题）。

## 未完成 / 下一步

- [ ] cloud：按 `backend/README.md` 落 Vercel 函数 + Supabase 迁移与 Apple provider 配置
- [ ] 客户端：`SwiftDownloadCore` schema v5（三列 + 回填）、墓碑过滤、`upsertStub`、sync 客户端 + Keychain、两端设置页登录入口
- [ ] 双端真机端到端（收藏/取消/断网冲突/退出重登/token 刷新）
- [ ] v2：封面同步（Storage）

## 可复用经验

- 同步类需求先定「谁是真源 + 冲突怎么判 + 删除怎么留痕」三件事，再谈接口；小数据全量拉取往往比增量协议更稳更简单。
