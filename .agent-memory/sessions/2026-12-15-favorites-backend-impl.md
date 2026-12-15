---
date: 2026-12-15
session: 4751ce81-99f3-4398-9623-9c97d79309b0
task: 按方案实现 Vercel 接口 + Supabase 迁移 + 单测
status: done
tags: [backend, sync, supabase, vercel]
files: [backend]
---

# 收藏同步后端落地（backend/）

## 目标

按 `backend/README.md` 方案把收藏同步后端写出来并本地验证。

## 结论先行

- `backend/` 已落地：3 个 Vercel Node Functions（Web Handler，ESM、零依赖，`api/auth/apple.js`、`api/auth/refresh.js`、`api/favorites/sync.js`）+ `lib/` + Supabase 迁移 + 17 条 `node --test` 单测（全过、不联网）。
- 迁移文件在一次性 Postgres 17 容器验证：可重复执行；此前已验证 LWW/墓碑/RLS 隔离。
- 已提交 `6bf56e4`（本地分支 `refactor/shared-ios-mac`，未 push）；已给 Alex 发 handoff 请其处理 GitHub push/PR、CI、Vercel 部署。
- 未做：客户端 Swift 改造（schema v5、同步客户端、两端登录入口）；后端未真正部署（缺 Vercel 域名与 Supabase 实值）。

## 关键决策与取舍

| 决策 | 为什么 | 被否掉的方案 |
| --- | --- | --- |
| 改写成纯 `.js` ESM（方案原写 `.ts`） | 零构建、Node 22 直接跑测试、Vercel Node runtime 原生加载；README 已同步 | Vercel 零配置 TS + 本地另加编译工具 |
| 用 Web Handler 签名 `export async function POST(request)` | 测试直接构造 `Request` 调 handler，不需要 mock req/res | Node `(req,res)` 适配 |
| 相对 import 全部显式带 `.js` | 避免 Vercel Node runtime 原生 ESM 下的 extensionless import 加载失败 | 无后缀 import |
| 输出统一 `{ error, detail }`，错误码在 README 列全 | 客户端只按状态码/错误码分支 | 透传上游 body |
| 上游 401/403 → 401 `unauthorized`；其他上游错误 → 500 `upstream_error` | 客户端只在 401 时 refresh 重试一次 | 502 细分错误 |

## 踩坑

- `docker exec` 读 heredoc 要加 `-i`，否则 psql 拿不到输入。
- 一次性验证迁移时忘了先建 `authenticated` 角色 → `grant execute ... to authenticated` 报错；真实 Supabase 自带该角色，验证脚本要自己建。

## 未完成 / 下一步

- [ ] Alex：GitHub push/PR、CI（`cd backend && npm test`）、Vercel 项目（Root=backend、Node 22、`SUPABASE_URL`/`SUPABASE_ANON_KEY`）
- [ ] 客户端：SwiftDownloadCore schema v5（`updated_at`/`deleted_at`/`dirty` + 回填）、墓碑过滤、`upsertStub`、同步客户端、Keychain、两端登录入口
- [ ] 双端真机端到端

## 可复用经验

- Vercel Node Functions 用纯 ESM `.js` + Web Handler 签名：零构建、零依赖、`node --test` 可直接测，比引入 TS/CLI 更省事。
