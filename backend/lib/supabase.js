import { HttpError } from "./http.js";

// Supabase 只走两个 REST 面：
// - GoTrue（Auth）：Apple identityToken / refreshToken 换 session
// - PostgREST（RPC）：apply_favorite_changes(jsonb)，用调用方 Bearer token + RLS 鉴权
// 只用 anon key；fetchImpl 可注入，单测不联网。

export function supabaseConfig() {
  const url = (process.env.SUPABASE_URL || "").trim().replace(/\/+$/, "");
  const anonKey = (process.env.SUPABASE_ANON_KEY || "").trim();
  if (!url || !anonKey) {
    throw new HttpError(500, "server_misconfigured", "缺少 SUPABASE_URL 或 SUPABASE_ANON_KEY");
  }
  return { url, anonKey };
}

async function supabaseFetch(path, { method = "POST", headers = {}, body, fetchImpl = fetch } = {}) {
  const { url, anonKey } = supabaseConfig();
  const response = await fetchImpl(`${url}${path}`, {
    method,
    headers: {
      apikey: anonKey,
      "content-type": "application/json",
      ...headers,
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  let data = null;
  if (text) {
    try {
      data = JSON.parse(text);
    } catch {
      data = null;
    }
  }
  return { status: response.status, data };
}

function upstreamDetail(data, fallback = "supabase_request_failed") {
  if (!data || typeof data !== "object") return fallback;
  return data.error_description || data.msg || data.message || data.detail || data.error || fallback;
}

function mapSession(data) {
  if (!data || typeof data !== "object") return null;
  const accessToken = data.access_token;
  const refreshToken = data.refresh_token;
  const userID = data.user?.id;
  const expiresAt = Number.isFinite(data.expires_at)
    ? data.expires_at
    : Math.floor(Date.now() / 1000) + Number(data.expires_in || 3600);
  if (typeof accessToken !== "string" || !accessToken ||
      typeof refreshToken !== "string" || !refreshToken ||
      typeof userID !== "string" || !userID) {
    return null;
  }
  return { accessToken, refreshToken, expiresAt, userID };
}

function sessionResult(status, data, fallback) {
  const session = status === 200 ? mapSession(data) : null;
  if (!session) return { ok: false, status: 401, detail: upstreamDetail(data, fallback) };
  return { ok: true, session };
}

export async function exchangeAppleIdToken(identityToken, fetchImpl = fetch) {
  const r = await supabaseFetch("/auth/v1/token?grant_type=id_token", {
    body: { provider: "apple", id_token: identityToken },
    fetchImpl,
  });
  return sessionResult(r.status, r.data, "apple_sign_in_failed");
}

export async function refreshSupabaseSession(refreshToken, fetchImpl = fetch) {
  const r = await supabaseFetch("/auth/v1/token?grant_type=refresh_token", {
    body: { refresh_token: refreshToken },
    fetchImpl,
  });
  return sessionResult(r.status, r.data, "refresh_failed");
}

export function toDbChange(change) {
  return {
    site: change.site,
    drama_id: change.dramaID,
    favorite: change.favorite,
    updated_at: change.updatedAt,
    favorited_at: change.favoritedAt ?? null,
    name: change.name ?? null,
    episode_count: change.episodeCount ?? null,
  };
}

export function toApiItem(row) {
  const item = {
    site: row.site,
    dramaID: row.drama_id,
    favorite: row.deleted_at === null || row.deleted_at === undefined,
    updatedAt: Number(row.updated_at),
  };
  if (row.favorited_at !== null && row.favorited_at !== undefined) {
    item.favoritedAt = Number(row.favorited_at);
  }
  if (row.name !== null && row.name !== undefined) item.name = row.name;
  if (row.episode_count !== null && row.episode_count !== undefined) {
    item.episodeCount = Number(row.episode_count);
  }
  return item;
}

export async function applyFavoriteChanges(accessToken, changes, fetchImpl = fetch) {
  const r = await supabaseFetch("/rest/v1/rpc/apply_favorite_changes", {
    headers: { authorization: `Bearer ${accessToken}` },
    body: { p_changes: changes.map(toDbChange) },
    fetchImpl,
  });
  if (r.status === 401 || r.status === 403) {
    return { ok: false, status: 401, detail: upstreamDetail(r.data, "unauthorized") };
  }
  if (r.status !== 200 || !Array.isArray(r.data)) {
    return {
      ok: false,
      status: 500,
      detail: upstreamDetail(r.data, `postgrest_status_${r.status}`),
    };
  }
  return { ok: true, items: r.data.map(toApiItem) };
}
