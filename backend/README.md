# 收藏同步开发方案（Vercel + Supabase）v1

> 2026-12-15 · 范围：iOS / macOS 两端「收藏」同步
> 原则：**最简单、最有效**——能不加的都不加，加上的每一块都直接对应用户可感知的结果。

## 1. 目标与范围

只做一件事：**同一个同步账号（邮箱 + 密码）下，iOS 与 macOS 的「我的-收藏」最终一致**。

v1 做：

- 收藏 / 取消收藏的双向同步；取消用墓碑（`deleted_at`）记录，防止另一端把旧收藏推回来。
- 另一端能看到新收藏，且**卡片有剧名和集数**（同步最小快照）。
- 同步时机：启动 / 回前台 / 收藏变动后 / 手动刷新，不做常驻轮询。

v1 明确不做（是刻意砍掉，不是遗漏）：

| 不做 | 原因 |
|---|---|
| 封面图片同步 | 需上传收割后的 JPEG + Storage + 异端下载入本地封面缓存，是整条链路里最重的一块；先不做，异端打开剧集页时会自己收割 |
| 追更状态、点赞、播放历史 / 进度 | 进度写得频繁、需要节流与按集合并，单独做 |
| 实时推送 / 后台同步 / 分页游标 | 收藏是几十到几百条的静态小数据，一次全量拉取最简单 |
| 匿名账号 / 设备配对码 / 多账号本地分区 | 先只做「登录同步账号才同步，不登录纯本地」 |
| 站点登录态（Cookie / token） | 永远不同步，各端自己登录 |

## 2. 架构：一条同步链路，Vercel 只做薄网关

```text
iOS / macOS App（SwiftDownloadCore，纯 URLSession）
        │  HTTPS + Bearer accessToken
        ▼
Vercel Functions（backend/api，无状态，不存数据）
  ├─ POST /api/auth/signup       邮箱 + 密码注册 → Supabase session
  ├─ POST /api/auth/signin       邮箱 + 密码登录 → Supabase session
  ├─ POST /api/auth/refresh      refreshToken → 新 session
  └─ POST /api/favorites/sync    推本地改动 + 拉该用户全量（一条事务）
        │
        ▼
Supabase
  ├─ Auth      Email + Password → JWT（RLS 用 auth.uid()）
  └─ Postgres  public.favorites + public.apply_favorite_changes(jsonb)
```

三条取舍：

1. **App 只认 Vercel 一个 base URL**：不放 Supabase URL / key 进 App，换表结构不改客户端，以后加同步项只动后端与共享包。
2. **合并放在 Postgres 函数里**：一次事务内「应用改动 + 返回全量」，没有读-改-写竞态；Vercel 只做校验和字段映射（约 150 行）。
3. **不用 Supabase 官方 Swift SDK、不用 Firebase**：共享核心保持零三方依赖，原生 `URLSession` 够了。

## 3. 身份与登录

- 登录方式：**Supabase Auth 邮箱 + 密码**（GoTrue 原生 email/password）。不需要 Apple 开发者账号，也不再使用 Sign in with Apple；不引入任何三方依赖。
- 注册：`POST /api/auth/signup`（body `{ email, password }`）→ 转发 GoTrue `/auth/v1/signup` → 返回 `accessToken / refreshToken / expiresAt / userID`；App 存 **Keychain**。
- 登录：`POST /api/auth/signin`（body `{ email, password }`）→ 转发 GoTrue `/auth/v1/token?grant_type=password` → 返回同一 session 结构。
- **两端同一邮箱 + 密码即同一账号**：首次注册在任一端完成，另一端直接用同一邮箱密码登录即可，Supabase 不区分平台。
- **必须在 Supabase 控制台关闭 Confirm email**（Auth → Providers → Email → Confirm email 关）：否则注册不会返回 session，`/api/auth/signup` 返回 403 `email_confirmation_required`（登录未确认邮箱同样返回 403 `email_confirmation_required`）。
- 校验：`email` trim 后 1..320 字符且形如 `a@b`；`password` **不 trim**，长度 6..72。
- 未登录：所有收藏功能照常本地工作（本地 SQLite 仍是唯一数据源），改动照样写入 `dirty=1` 排队；登录后第一次同步一起推上去。
- 登出：只删 Keychain token，**不删本地收藏**。
- 换账号：本地数据不按账号分区；登录时把本地仍有效的收藏标 `dirty=1`，并入当前账号（LWW 决定胜负，见 §6）。
- 站点登录与同步账号完全无关。

服务端只需要两个环境变量：`SUPABASE_URL`、`SUPABASE_ANON_KEY`。**不需要在 Vercel 放 service_role key**——同步接口把用户的 Bearer token 原样转给 Supabase，由 RLS 兜底。

## 4. 数据模型

### 4.1 Supabase（服务端唯一真相）

`backend/supabase/migrations/0001_favorites.sql`：

```sql
create table if not exists public.favorites (
  user_id       uuid    not null references auth.users(id) on delete cascade,
  site          text    not null,
  drama_id      text    not null,
  name          text,
  episode_count integer,
  favorited_at  bigint,              -- 收藏动作时间，Unix 毫秒
  updated_at    bigint  not null,    -- 最后一次动作时间，Unix 毫秒（LWW 依据）
  deleted_at    bigint,              -- 非空 = 取消收藏墓碑
  primary key (user_id, site, drama_id)
);

alter table public.favorites enable row level security;

drop policy if exists own_favorites on public.favorites;
create policy own_favorites on public.favorites
  for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

-- 应用一批改动并按 LWW 合并，返回该用户全量（含墓碑）
create or replace function public.apply_favorite_changes(p_changes jsonb)
returns setof public.favorites
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  with incoming as (
    select distinct on (site, drama_id)
           site, drama_id, favorite, updated_at, favorited_at, name, episode_count
    from jsonb_to_recordset(coalesce(p_changes, '[]'::jsonb)) as c(
      site text, drama_id text, favorite boolean, updated_at bigint,
      favorited_at bigint, name text, episode_count integer
    )
    where site is not null and site <> ''
      and drama_id is not null and drama_id <> ''
      and updated_at is not null and updated_at > 0
      and favorite is not null
    order by site, drama_id, updated_at desc
  )
  insert into public.favorites as f
    (user_id, site, drama_id, name, episode_count, favorited_at, updated_at, deleted_at)
  select
    v_uid, site, drama_id,
    case when favorite then name else null end,
    case when favorite then episode_count else null end,
    case when favorite then coalesce(favorited_at, updated_at) else null end,
    updated_at,
    case when favorite then null else updated_at end
  from incoming
  on conflict (user_id, site, drama_id) do update set
    name          = case when excluded.deleted_at is null then coalesce(excluded.name, f.name) else f.name end,
    episode_count = case when excluded.deleted_at is null then coalesce(excluded.episode_count, f.episode_count) else f.episode_count end,
    favorited_at  = case when excluded.deleted_at is null then coalesce(excluded.favorited_at, f.favorited_at) else f.favorited_at end,
    updated_at    = excluded.updated_at,
    deleted_at    = excluded.deleted_at
  where excluded.updated_at > f.updated_at;

  return query
    select * from public.favorites where user_id = v_uid;
end;
$$;

revoke all on function public.apply_favorite_changes(jsonb) from public;
grant execute on function public.apply_favorite_changes(jsonb) to authenticated;
```

约定：

- **所有时间字段用 Unix 毫秒 `bigint`**，不用 `timestamptz`/ISO 字符串：Swift / JS / SQL 都比数字，没有时区和格式解析问题。
- 身份键 `(user_id, site, drama_id)`。`site` 原样存（`scheme://host[:port]`），**不在这一步做 www/http 规范化**——本地 7 张表都以 site 为键，迁移风险大于收益。
- 墓碑永久保留（一行几十字节）。v1 不做清理任务。
- 快照只存 `name` + `episode_count`，够收藏卡片显示。取消收藏时保留旧快照字段。

### 4.2 本地 SQLite（`SwiftDownloadCore/DramaDatabase.swift`）

`drama_favorites` 保留现有列，新增三列：

```sql
updated_at INTEGER,                       -- 本地最后动作时间，Unix 毫秒；NULL = 旧版本行
deleted_at INTEGER,                       -- 非空 = 墓碑（取消收藏）
dirty      INTEGER NOT NULL DEFAULT 0     -- 1 = 有待推送的本地改动
```

- `schemaVersion` 4 → 5，走现有 `addColumns` 缺列补列，幂等。迁移时把旧行回填：`updated_at = created_at 的毫秒值（解析失败为 0）`、`dirty = 1`（老设备登录后把存量收藏推上去）。
- 所有读取路径加 `deleted_at IS NULL`：`SDDramaFavorites.isFavorite` / `favorites()`、iOS `DramaUpdateStore.candidates()`（JOIN 收藏表的 SQL）。
- 写入语义：
  - 收藏：`INSERT ... ON CONFLICT DO UPDATE`，`created_at = now ISO8601`、`updated_at = now 毫秒`、`deleted_at = NULL`、`dirty = 1`。
  - 取消收藏：**不删行**，改为 `deleted_at = now 毫秒`、`updated_at = now 毫秒`、`dirty = 1`；保留现有的 `SDDramaUpdate.remove(...)`。
  - `created_at` 继续给收藏页排序（`ORDER BY created_at DESC`），UI 代码零改动。
- 推给服务端的行：`WHERE dirty = 1 OR (updated_at IS NULL AND deleted_at IS NULL)`（后者兜住旧入口写入的行）。
- 墓碑不显示在 UI；数量与「历史收藏过的剧」同阶，不用清理。

### 4.3 异端快照补全

- 拉到 `favorite: true` 且带 `name` 的条目时，调用新增的 `SDDramaCache.upsertStub(site:dramaID:name:episodeCount:)`：**只在该剧缓存行不存在或 `name` 为空时写 `name` / `episode_count`**，绝不覆盖已有详情、封面、集列表、`update_status`、`api_detail`。没有 `update_status` 所以不会混进「追更」列表。
- 「我的-收藏」卡片总集数：现有取 `drama_episodes` 最大集号，为空时回退 `entry.episodeCount`（iOS `ProfileViewModel`、Mac `MacProfileView` 各一处）。这样没拉过详情的异端也能显示「30集」。
- 封面保持本端行为：没有本地封面就显示占位，打开剧集页后由现有收割逻辑补齐。

## 5. HTTP 契约

所有接口：`Content-Type: application/json`；错误统一 `{ "error": "code", "detail": "..." }`。原生 App 不需要 CORS。
错误码：`bad_request`(400)、`signup_failed`(400)、`sign_in_failed`(401)、`unauthorized`(401)、`email_confirmation_required`(403)、`email_taken`(409)、`payload_too_large`(413)、`refresh_failed`(401)、`upstream_error`(500)、`server_misconfigured`(500)、`internal_error`(500)。

### `POST /api/auth/signup`

```json
// 请求
{ "email": "user@example.com", "password": "secret123" }
// 200：session
{ "accessToken": "<supabase jwt>", "refreshToken": "<...>", "expiresAt": 1765785600, "userID": "<uuid>" }
```

- 校验：`email` 必须是字符串，trim 后 1..320 字符且形如 `a@b`（本地部分和域名非空、各一个 `@`）；`password` 必须是字符串、**不 trim**、长度 6..72。校验失败 → 400 `bad_request`，不调 Supabase。
- 转发：`POST {SUPABASE_URL}/auth/v1/signup`，头 `apikey: SUPABASE_ANON_KEY` + `content-type: application/json`，body `{ "email": "<trimmed>", "password": "<原样不 trim>" }`。
- 成功（GoTrue 返回 `access_token` / `refresh_token` / `user.id`）→ 200，session 结构同上。
- GoTrue 200 但只有 user 没有 session（Supabase 还开着 Confirm email）→ 403 `{ "error": "email_confirmation_required", "detail": "..." }`。
- 邮箱已注册（GoTrue 400/422，`user_already_exists` / `already registered` / `already been registered`）→ 409 `{ "error": "email_taken", "detail": "..." }`。
- 其他上游 4xx（如弱密码）→ 400 `{ "error": "signup_failed", "detail": "..." }`。
- 网络异常 / 上游 5xx → 500 `{ "error": "upstream_error", "detail": "..." }`。

### `POST /api/auth/signin`

```json
// 请求
{ "email": "user@example.com", "password": "secret123" }
// 200：同 /api/auth/signup 的 session 结构
```

- 校验与 signup 相同：`email` trim 后 1..320 字符且形如 `a@b`；`password` 不 trim、长度 6..72。校验失败 → 400 `bad_request`，不调 Supabase。
- 转发：`POST {SUPABASE_URL}/auth/v1/token?grant_type=password`，头 `apikey: SUPABASE_ANON_KEY` + `content-type: application/json`，body `{ "email": "<trimmed>", "password": "<原样不 trim>" }`。
- 成功 → 200 同样 session 结构（两端同一邮箱密码即同一账号；首次注册可在任一端）。
- GoTrue 返回邮箱未确认（`error_code: "email_not_confirmed"` 或文案 `Email not confirmed`）→ 403 `{ "error": "email_confirmation_required", "detail": "..." }`。
- 其他上游 4xx（`invalid_credentials` 等）→ 401 `{ "error": "sign_in_failed", "detail": "..." }`。
- 网络异常 / 上游 5xx → 500 `{ "error": "upstream_error", "detail": "..." }`。

### `POST /api/auth/refresh`

```json
// 请求
{ "refreshToken": "<...>" }
// 200：同 /api/auth/signup 的 session 结构
```

转发到 `{SUPABASE_URL}/auth/v1/token?grant_type=refresh_token`，body `{ "refresh_token": "..." }`。失败返回 401（客户端视为登录失效）。

### `POST /api/favorites/sync`

```text
Authorization: Bearer <accessToken>
```

```json
// 请求：本地所有待推送改动（没有就发空数组，即纯拉取）
{
  "changes": [{
    "site": "https://example.com",
    "dramaID": "123",
    "favorite": true,
    "updatedAt": 1765785600123,
    "favoritedAt": 1765785600123,
    "name": "剧名",
    "episodeCount": 30
  }]
}

// 200：该用户全量（含墓碑），不分页、不带游标
{
  "items": [{
    "site": "https://example.com",
    "dramaID": "123",
    "favorite": true,
    "updatedAt": 1765785600123,
    "favoritedAt": 1765785600123,
    "name": "剧名",
    "episodeCount": 30
  }, {
    "site": "https://other.com",
    "dramaID": "456",
    "favorite": false,
    "updatedAt": 1765785600999
  }]
}
```

- 取消收藏的 `changes` 只需 `site / dramaID / favorite:false / updatedAt`；服务端保留旧快照。
- 墓碑在 `items` 里是 `favorite:false`，其余字段可缺省。
- 校验：`changes` ≤ 1000 条；`site` ≤ 512、`dramaID` ≤ 128、`name` ≤ 200、`episodeCount` 0…100000、`updatedAt > 0`；同一请求内重复键服务端取 `updatedAt` 最大的一条（SQL 里已 `distinct on`）。不合法 → 400。
- 转发方式：`POST {SUPABASE_URL}/rest/v1/rpc/apply_favorite_changes`，头 `apikey: SUPABASE_ANON_KEY` + `Authorization: Bearer <用户 token>`，body `{ "p_changes": [/* snake_case 键 */] }`。PostgREST 返回 401 时原样透传 401，其他错误 500。
- 同步接口**不额外调用 GoTrue `/auth/v1/user`**：JWT 校验与 `auth.uid()` 都由 PostgREST/RLS 完成，少一跳。

## 6. 客户端同步算法（`SwiftDownloadCore`）

一次 `POST /api/favorites/sync` 同时完成推送与拉取。

```text
触发（收藏变动防抖 1s / 启动 / 回前台 / 登录成功 / 手动刷新）
  → 未登录：返回
  → 单飞：已在同步中则记 pending，本次结束后再跑一轮
  → accessToken 快过期（剩余 < 60s）或上次 401：先 /auth/refresh
  → 读 dirty 行（含 drama_cache 的 name / episode_count 快照）→ POST sync
      401 → refresh 一次后重试一次；仍 401 → 清 Keychain 登录态，本地不动、dirty 保留
      网络失败 / 5xx → 直接返回，dirty 保留，下次触发重试
  → 一个 SQLite 事务内应用 items（见下）
  → 通知 Profile 刷新（若当前正在看收藏页）
```

应用 `items` 的规则（逐条）：

1. 本地该行 `dirty == 1 && local.updated_at > item.updatedAt`：**跳过**，保留本地改动，下一次同步再推。
2. 其余情况一律以服务端为准：`created_at` 用 `favoritedAt`（服务端为空则保留原值）、`updated_at = item.updatedAt`、`deleted_at = favorite ? NULL : item.updatedAt`、`dirty = 0`。墓碑也落一行本地行（查询已过滤，不显示）。
3. `favorite == true` 且带 `name`：`upsertStub` 补缓存。
4. 本地 dirty 行未出现在响应里：保留 `dirty = 1`（防御性，RPC 原子提交正常不会发生）。

几个边界：

- **首次登录 / 换账号**：把本地所有 active 收藏标 `dirty = 1`（`updated_at` 为空则用 `created_at` 毫秒值，仍为空用当前时间），并入当前账号。LWW 决定与服务端冲突的胜负。
- **时钟**：以「动作发生时间」作为 LWW 依据，离线改动按真实先后合并；依赖设备时钟正常（NTP）。极端错误时钟不在 v1 处理范围。
- **并发**：同步进行中用户又改了收藏 → 新改动 `updated_at` 更大且 `dirty=1`；响应返回后按规则 1 保留，下一轮推上去。
- **触发节流**：连续收藏/取消只发一次（防抖 1s）；单飞保证同一时刻只有一条 sync 在途。
- **并发约定**：共享核心按 AGENTS 走 GCD + completion，不用 async/await。

## 7. 代码落点

### 后端（`backend/`，已落地）

```text
backend/
├── README.md                          ← 本方案
├── api/
│   ├── auth/signup.js                 # POST：email + password 注册 → session
│   ├── auth/signin.js                 # POST：email + password 登录 → session
│   ├── auth/refresh.js                # POST：refreshToken → session
│   └── favorites/sync.js              # POST：校验 + 字段映射 + 转发 RPC
├── lib/
│   ├── http.js                        # JSON 响应 / HttpError / 请求体解析 / Bearer / 邮箱与不 trim 字符串校验
│   ├── favorites.js                   # changes 字段校验（上限与契约一致）
│   └── supabase.js                    # GoTrue（注册/登录/续期）/ PostgREST fetch 封装 + 字段映射
├── supabase/migrations/0001_favorites.sql
├── test/backend.test.js               # node --test：校验 / 鉴权 / 映射 / 错误分支
├── .env.example                       # SUPABASE_URL、SUPABASE_ANON_KEY
├── .gitignore
└── package.json                       # ESM、Node 22.x，无框架、无运行时依赖
```

实现约定：接口文件导出 `export async function POST(request)`（Vercel Node Functions 的 Web Handler 签名，`Request → Response`）；相对 import 一律带 `.js` 后缀，Node 直接可加载、无需构建；全部用内置 `fetch`。

本地验证（不装依赖、不联网）：

```bash
cd backend && npm test
```

部署后冒烟：

```bash
curl -i -X POST https://<vercel-domain>/api/favorites/sync \
  -H 'content-type: application/json' -d '{"changes":[]}'            # 期望 401 unauthorized
curl -i -X POST https://<vercel-domain>/api/auth/refresh \
  -H 'content-type: application/json' -d '{"refreshToken":"bogus"}'  # 期望 401 refresh_failed
curl -i -X POST https://<vercel-domain>/api/auth/signin \
  -H 'content-type: application/json' -d '{"email":"user@example.com","password":"wrong-pass"}'  # 期望 401 sign_in_failed
```

### 客户端（后续实现，供排期参考）

| 文件 | 改动 |
|---|---|
| `SwiftDownloadCore/.../DramaDatabase.swift` | schema v5 + `drama_favorites` 三列 + 旧行回填 |
| `SwiftDownloadCore/.../DramaSocialService.swift` | `isFavorite/favorites` 过滤墓碑；`setFavorite` 改写墓碑与 dirty；新增 `pendingChanges()` / `applyServerItems()` |
| `SwiftDownloadCore/.../FavoriteSync.swift`（新） | 线协议模型、LWW 纯函数、HTTP 客户端（URLSession、completion） |
| `SwiftDownloadCore/.../Keychain.swift`（新） | session 存取（`SecItem`） |
| `SwiftDownloadCore/.../DramaCacheService.swift` | `upsertStub`（只补空） |
| iOS `Drama/DramaDatabase.swift` | 旧 UserDefaults 收藏迁移 INSERT 补 `dirty=1` 与 `updated_at` |
| iOS `Drama/DramaUpdateStore.swift` | `candidates()` SQL 加 `f.deleted_at IS NULL` |
| iOS `Profile/ProfileViewModel.swift`、Mac `MacProfileView.swift` | 收藏卡集数回退 `episodeCount` |
| iOS/Mac 设置页 | 「账号与同步」区：邮箱 + 密码注册 / 登录 / 退出 / 状态 / 立即同步（不再需要 Sign in with Apple capability） |

## 8. 实施顺序与验收

1. **Supabase + Vercel 上线**：建 Supabase 项目、跑迁移 SQL、在 Auth → Providers → Email 关闭 Confirm email（否则 signup 返回 403 `email_confirmation_required`）；Vercel 新建项目（Root Directory 指向 `backend/`）并部署四个函数（signup / signin / refresh / sync）。
   - 验收：无 token `curl` sync → 401；坏 body → 400；坏 email / 短密码 signup → 400；`/api/auth/refresh` 用假 token → 401；`/api/auth/signin` 错密码 → 401 `sign_in_failed`；真实账号注册与登录（Confirm email 关闭时返回 200 session）在第 4 步登录后验。
2. **共享核心本地层**：schema v5、墓碑、dirty、`upsertStub`、查询过滤。
   - 验收：`SwiftDownloadCore` 单测（迁移后列存在、取消收藏是墓碑且不出现在 `favorites()`、重新收藏覆盖墓碑）；现有 51 个单测全过。
3. **同步客户端**：线协议、LWW 应用、HTTP、Keychain；纯合并逻辑单独抽函数测。
   - 验收：XCTest 覆盖「本地更新赢 / 服务端更新赢 / 墓碑删除 / 本地 dirty 不被旧响应覆盖 / 首次登录推送存量」；假传输冒烟跑通 push + apply。
4. **两端接入**：邮箱 + 密码注册 / 登录、设置页账号区、收藏变动/启动/回前台触发同步。
   - 验收：iOS 与 Mac 用同一邮箱 + 密码（任一端注册、另一端登录），真机可注册、登录、退出、手动同步。
5. **双端端到端**：
   - iOS 收藏 A → Mac 同步出现 A（剧名 + 集数，封面占位）→ Mac 打开 A 后封面补齐。
   - Mac 取消收藏 A → iOS 同步后 A 消失。
   - 两端断网各自改（收藏 B / 取消 A）→ 联网同步后两端一致。
   - 退出登录后本地收藏仍在、可正常收藏；重新登录后继续同步。
   - token 过期：自动 refresh 后同步成功，无感。

## 9. 后续（v2 才考虑，不在本期）

- **封面同步**：收割好的 JPEG 上传 Supabase Storage（`{userID}/{sha256(site#dramaID)}.jpg`），表加 `cover_path`，拉取后下载进本地 `DramaCoverCache`。等 v1 跑通、用户确实需要再说。
- 追更 / 点赞 / 播放进度：各做各的接口与合并，不复用收藏的「全量拉取」。
- 收藏量级异常大（数千条以上）时再加 `updated_at` 游标增量拉取。
