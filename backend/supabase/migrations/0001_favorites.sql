-- 收藏同步 v1：一张表 + 一个 LWW 合并函数（与 backend/README.md 第 4.1 节一致）
-- 在 Supabase SQL Editor 或 supabase db push 执行一次即可（表/策略可重复执行，函数 create or replace）。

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
