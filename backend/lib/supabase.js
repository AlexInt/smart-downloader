import { HttpError } from "./http.js";

// Supabase 只走两个 REST 面：
// - GoTrue（Auth）：email + password 注册 / 登录、refreshToken 换 session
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
  return data.error_description || data.msg || data.message || data.detail || data.error || data.error_code || fallback;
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

function errorText(data) {
  if (!data || typeof data !== "object") return "";
  return [
    data.error_code,
    data.error,
    data.msg,
    data.message,
    data.error_description,
    data.detail,
  ]
    .filter((value) => typeof value === "string")
    .join(" ");
}

function looksLikeUserWithoutSession(data) {
  if (!data || typeof data !== "object") return false;
  if (typeof data.id === "string" && data.id) return true;
  return !!(data.user && typeof data.user === "object" && (data.user.id || data.user.email));
}

async function authFetch(path, { body, fetchImpl = fetch } = {}) {
  try {
    return await supabaseFetch(path, { body, fetchImpl });
  } catch (err) {
    // 缺配置是 HttpError（server_misconfigured），交给上层 errorResponseFrom；
    // fetch 抛出的网络异常折算成 upstream_error。
    if (err instanceof HttpError) throw err;
    return { status: 0, data: null, networkError: err };
  }
}

function networkErrorResult(err) {
  return {
    ok: false,
    status: 500,
    code: "upstream_error",
    detail: err?.message || "network_error",
  };
}

export async function signUpWithEmail(email, password, fetchImpl = fetch) {
  const r = await authFetch("/auth/v1/signup", {
    body: { email, password },
    fetchImpl,
  });
  if (r.networkError) return networkErrorResult(r.networkError);
  if (r.status === 200) {
    const session = mapSession(r.data);
    if (session) return { ok: true, session };
    if (looksLikeUserWithoutSession(r.data)) {
      return {
        ok: false,
        status: 403,
        code: "email_confirmation_required",
        detail: upstreamDetail(
          r.data,
          "Supabase 仍开启 Confirm email：注册后需要邮箱确认，请在 Supabase 控制台关闭 Confirm email",
        ),
      };
    }
    return {
      ok: false,
      status: 500,
      code: "upstream_error",
      detail: upstreamDetail(r.data, "signup_response_missing_session"),
    };
  }
  if (r.status >= 400 && r.status < 500) {
    const emailTaken = (r.status === 400 || r.status === 422) &&
      /user_already_exists|already registered|already been registered/i.test(errorText(r.data));
    if (emailTaken) {
      return {
        ok: false,
        status: 409,
        code: "email_taken",
        detail: upstreamDetail(r.data, "email_taken"),
      };
    }
    return {
      ok: false,
      status: 400,
      code: "signup_failed",
      detail: upstreamDetail(r.data, "signup_failed"),
    };
  }
  return {
    ok: false,
    status: 500,
    code: "upstream_error",
    detail: upstreamDetail(r.data, `gotrue_status_${r.status}`),
  };
}

export async function signInWithEmail(email, password, fetchImpl = fetch) {
  const r = await authFetch("/auth/v1/token?grant_type=password", {
    body: { email, password },
    fetchImpl,
  });
  if (r.networkError) return networkErrorResult(r.networkError);
  if (r.status === 200) {
    const session = mapSession(r.data);
    if (session) return { ok: true, session };
    return {
      ok: false,
      status: 500,
      code: "upstream_error",
      detail: upstreamDetail(r.data, "signin_response_missing_session"),
    };
  }
  if (r.status >= 400 && r.status < 500) {
    if (/email_not_confirmed|email not confirmed/i.test(errorText(r.data))) {
      return {
        ok: false,
        status: 403,
        code: "email_confirmation_required",
        detail: upstreamDetail(r.data, "Email not confirmed"),
      };
    }
    return {
      ok: false,
      status: 401,
      code: "sign_in_failed",
      detail: upstreamDetail(r.data, "sign_in_failed"),
    };
  }
  return {
    ok: false,
    status: 500,
    code: "upstream_error",
    detail: upstreamDetail(r.data, `gotrue_status_${r.status}`),
  };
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
