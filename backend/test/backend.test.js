import test from "node:test";
import assert from "node:assert/strict";

import { POST as refreshPOST } from "../api/auth/refresh.js";
import { POST as signinPOST } from "../api/auth/signin.js";
import { POST as signupPOST } from "../api/auth/signup.js";
import { POST as syncPOST } from "../api/favorites/sync.js";
import { validateSyncBody, LIMITS } from "../lib/favorites.js";
import { HttpError } from "../lib/http.js";

process.env.SUPABASE_URL = "https://example.supabase.co";
process.env.SUPABASE_ANON_KEY = "anon-key";

function jsonResponse(status, body) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json" },
  });
}

function textResponse(status, text) {
  return new Response(text, { status });
}

function fakeFetch(handler) {
  const calls = [];
  const fn = async (url, init = {}) => {
    calls.push({
      url: String(url),
      init,
      body: typeof init.body === "string" ? JSON.parse(init.body) : undefined,
    });
    return handler(String(url), init);
  };
  fn.calls = calls;
  return fn;
}

async function withFetch(fetchImpl, run) {
  const original = globalThis.fetch;
  globalThis.fetch = fetchImpl;
  try {
    return await run();
  } finally {
    globalThis.fetch = original;
  }
}

function jsonRequest(path, body, headers = {}) {
  return new Request(`https://api.test${path}`, {
    method: "POST",
    headers: { "content-type": "application/json", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

function validChange(overrides = {}) {
  return {
    site: "https://a.com",
    dramaID: "1",
    favorite: true,
    updatedAt: 1765785600123,
    favoritedAt: 1765785600000,
    name: "剧A",
    episodeCount: 30,
    ...overrides,
  };
}

function sessionJSON(overrides = {}) {
  return {
    access_token: "at-1",
    refresh_token: "rt-1",
    expires_in: 3600,
    expires_at: 1900000000,
    user: { id: "user-1" },
    ...overrides,
  };
}

// MARK: - validateSyncBody

test("validateSyncBody: 正常输入归一化，可选字段缺省为 null", () => {
  const [change] = validateSyncBody({
    changes: [{
      site: " https://a.com ",
      dramaID: "1",
      favorite: true,
      updatedAt: 1000,
      name: "  ",
      episodeCount: 0,
    }],
  });
  assert.deepEqual(change, {
    site: "https://a.com",
    dramaID: "1",
    favorite: true,
    updatedAt: 1000,
    favoritedAt: null,
    name: null,
    episodeCount: 0,
  });
});

test("validateSyncBody: 空 changes 允许（纯拉取）", () => {
  assert.deepEqual(validateSyncBody({ changes: [] }), []);
});

test("validateSyncBody: 非法输入一律 400", () => {
  const tooMany = Array.from({ length: LIMITS.maxChanges + 1 }, () => validChange());
  const badBodies = [
    [null],
    [[]],
    [{}],
    [{ changes: "x" }],
    [{ changes: [null] }],
    [{ changes: [validChange({ site: "" })] }],
    [{ changes: [validChange({ site: "x".repeat(LIMITS.site + 1) })] }],
    [{ changes: [validChange({ dramaID: 123 })] }],
    [{ changes: [validChange({ dramaID: "x".repeat(LIMITS.dramaID + 1) })] }],
    [{ changes: [validChange({ favorite: "true" })] }],
    [{ changes: [validChange({ updatedAt: 0 })] }],
    [{ changes: [validChange({ updatedAt: 1.5 })] }],
    [{ changes: [validChange({ updatedAt: "123" })] }],
    [{ changes: [validChange({ favoritedAt: -5 })] }],
    [{ changes: [validChange({ name: 12 })] }],
    [{ changes: [validChange({ name: "x".repeat(LIMITS.name + 1) })] }],
    [{ changes: [validChange({ episodeCount: -1 })] }],
    [{ changes: [validChange({ episodeCount: LIMITS.maxEpisodes + 1 })] }],
    [{ changes: [validChange({ episodeCount: 1.5 })] }],
    [{ changes: tooMany }],
  ];
  for (const body of badBodies) {
    assert.throws(
      () => validateSyncBody(body),
      (err) => err instanceof HttpError && err.status === 400,
    );
  }
});

// MARK: - /api/auth/signup & /api/auth/signin

async function assertBadAuthRequests(handler, path) {
  const f = fakeFetch(async () => jsonResponse(200, sessionJSON()));
  const badBodies = [
    {},
    { email: "user@example.com" },
    { password: "secret" },
    { email: 123, password: "secret" },
    { email: "a", password: "secret" },
    { email: "@b.com", password: "secret" },
    { email: "a@", password: "secret" },
    { email: "a@b@c", password: "secret" },
    { email: "   ", password: "secret" },
    { email: "user@example.com", password: "12345" },
    { email: "user@example.com", password: "x".repeat(73) },
    { email: "user@example.com", password: 123456 },
    { email: `${"a".repeat(321)}@b.com`, password: "secret" },
  ];
  await withFetch(f, async () => {
    for (const body of badBodies) {
      const res = await handler(jsonRequest(path, body));
      assert.equal(res.status, 400);
      assert.equal((await res.json()).error, "bad_request");
    }
    const badJSON = await handler(jsonRequest(path, "{not json"));
    assert.equal(badJSON.status, 400);
    assert.equal((await badJSON.json()).error, "bad_request");
  });
  assert.equal(f.calls.length, 0);
}

test("POST /api/auth/signup: 参数校验（坏 email / password 过短过长 / 类型错）不调 Supabase", async () => {
  await assertBadAuthRequests(signupPOST, "/api/auth/signup");
});

test("POST /api/auth/signin: 参数校验（坏 email / password 过短过长 / 类型错）不调 Supabase", async () => {
  await assertBadAuthRequests(signinPOST, "/api/auth/signin");
});

test("POST /api/auth/signup: 成功映射 session，email trim、password 不 trim 原样转发", async () => {
  const f = fakeFetch(async () => jsonResponse(200, sessionJSON()));
  const res = await withFetch(f, () =>
    signupPOST(jsonRequest("/api/auth/signup", {
      email: "  user@example.com  ",
      password: "  abcd  ",
    })));
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), {
    accessToken: "at-1",
    refreshToken: "rt-1",
    expiresAt: 1900000000,
    userID: "user-1",
  });
  assert.equal(f.calls.length, 1);
  assert.equal(f.calls[0].url, "https://example.supabase.co/auth/v1/signup");
  assert.equal(f.calls[0].init.method, "POST");
  assert.equal(f.calls[0].init.headers.apikey, "anon-key");
  assert.equal(f.calls[0].init.headers["content-type"], "application/json");
  assert.equal(f.calls[0].init.headers.authorization, undefined);
  assert.deepEqual(f.calls[0].body, {
    email: "user@example.com",
    password: "  abcd  ",
  });
});

test("POST /api/auth/signup: 邮箱已注册（400/422）→ 409 email_taken", async () => {
  const cases = [
    [400, { error_code: "user_already_exists", msg: "User already registered" }, "User already registered"],
    [422, { error_code: "user_already_exists", message: "A user with this email address has already been registered" }, "A user with this email address has already been registered"],
    [400, { error_code: "user_already_exists" }, "user_already_exists"],
  ];
  for (const [status, payload, detail] of cases) {
    const f = fakeFetch(async () => jsonResponse(status, payload));
    const res = await withFetch(f, () =>
      signupPOST(jsonRequest("/api/auth/signup", {
        email: "user@example.com",
        password: "secret",
      })));
    assert.equal(res.status, 409);
    assert.deepEqual(await res.json(), { error: "email_taken", detail });
  }
});

test("POST /api/auth/signup: GoTrue 200 但只有 user 没有 session → 403 email_confirmation_required", async () => {
  const payloads = [
    { id: "user-1", email: "user@example.com" },
    { user: { id: "user-1", email: "user@example.com" } },
  ];
  for (const payload of payloads) {
    const f = fakeFetch(async () => jsonResponse(200, payload));
    const res = await withFetch(f, () =>
      signupPOST(jsonRequest("/api/auth/signup", {
        email: "user@example.com",
        password: "secret",
      })));
    assert.equal(res.status, 403);
    const body = await res.json();
    assert.equal(body.error, "email_confirmation_required");
    assert.equal(typeof body.detail, "string");
    assert.ok(body.detail.length > 0);
  }
});

test("POST /api/auth/signup: 其他 4xx → 400 signup_failed", async () => {
  const f = fakeFetch(async () =>
    jsonResponse(422, { error_code: "weak_password", msg: "Password should be at least 6 characters." }));
  const res = await withFetch(f, () =>
    signupPOST(jsonRequest("/api/auth/signup", {
      email: "user@example.com",
      password: "secret",
    })));
  assert.equal(res.status, 400);
  assert.deepEqual(await res.json(), {
    error: "signup_failed",
    detail: "Password should be at least 6 characters.",
  });
});

test("POST /api/auth/signup: 上游 5xx / 网络异常 → 500 upstream_error", async () => {
  const broken = fakeFetch(async () => textResponse(502, "<html>bad gateway</html>"));
  const res500 = await withFetch(broken, () =>
    signupPOST(jsonRequest("/api/auth/signup", {
      email: "user@example.com",
      password: "secret",
    })));
  assert.equal(res500.status, 500);
  assert.deepEqual(await res500.json(), {
    error: "upstream_error",
    detail: "gotrue_status_502",
  });

  const offline = fakeFetch(async () => {
    throw new TypeError("fetch failed");
  });
  const resNet = await withFetch(offline, () =>
    signupPOST(jsonRequest("/api/auth/signup", {
      email: "user@example.com",
      password: "secret",
    })));
  assert.equal(resNet.status, 500);
  assert.deepEqual(await resNet.json(), {
    error: "upstream_error",
    detail: "fetch failed",
  });
});

test("POST /api/auth/signin: 成功映射 session，email trim、password 不 trim 原样转发", async () => {
  const f = fakeFetch(async () => jsonResponse(200, sessionJSON()));
  const res = await withFetch(f, () =>
    signinPOST(jsonRequest("/api/auth/signin", {
      email: "  user@example.com  ",
      password: "  abcd  ",
    })));
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), {
    accessToken: "at-1",
    refreshToken: "rt-1",
    expiresAt: 1900000000,
    userID: "user-1",
  });
  assert.equal(f.calls.length, 1);
  assert.equal(f.calls[0].url, "https://example.supabase.co/auth/v1/token?grant_type=password");
  assert.equal(f.calls[0].init.method, "POST");
  assert.equal(f.calls[0].init.headers.apikey, "anon-key");
  assert.equal(f.calls[0].init.headers["content-type"], "application/json");
  assert.equal(f.calls[0].init.headers.authorization, undefined);
  assert.deepEqual(f.calls[0].body, {
    email: "user@example.com",
    password: "  abcd  ",
  });
});

test("POST /api/auth/signin: 其他 4xx（invalid_credentials 等）→ 401 sign_in_failed", async () => {
  const cases = [
    [400, { error_code: "invalid_credentials", msg: "Invalid login credentials" }, "Invalid login credentials"],
    [401, { error: "invalid_grant", error_description: "Invalid credentials" }, "Invalid credentials"],
  ];
  for (const [status, payload, detail] of cases) {
    const f = fakeFetch(async () => jsonResponse(status, payload));
    const res = await withFetch(f, () =>
      signinPOST(jsonRequest("/api/auth/signin", {
        email: "user@example.com",
        password: "secret",
      })));
    assert.equal(res.status, 401);
    assert.deepEqual(await res.json(), { error: "sign_in_failed", detail });
  }
});

test("POST /api/auth/signin: 邮箱未确认（error_code 或文案）→ 403 email_confirmation_required", async () => {
  const cases = [
    [400, { error_code: "email_not_confirmed", msg: "Email not confirmed" }, "Email not confirmed"],
    [400, { error: "email_not_confirmed" }, "email_not_confirmed"],
    [422, { error_description: "Email not confirmed" }, "Email not confirmed"],
  ];
  for (const [status, payload, detail] of cases) {
    const f = fakeFetch(async () => jsonResponse(status, payload));
    const res = await withFetch(f, () =>
      signinPOST(jsonRequest("/api/auth/signin", {
        email: "user@example.com",
        password: "secret",
      })));
    assert.equal(res.status, 403);
    assert.deepEqual(await res.json(), {
      error: "email_confirmation_required",
      detail,
    });
  }
});

test("POST /api/auth/signin: 上游 5xx / 网络异常 → 500 upstream_error", async () => {
  const broken = fakeFetch(async () => jsonResponse(503, { msg: "GoTrue unavailable" }));
  const res500 = await withFetch(broken, () =>
    signinPOST(jsonRequest("/api/auth/signin", {
      email: "user@example.com",
      password: "secret",
    })));
  assert.equal(res500.status, 500);
  assert.deepEqual(await res500.json(), {
    error: "upstream_error",
    detail: "GoTrue unavailable",
  });

  const offline = fakeFetch(async () => {
    throw new Error("socket hang up");
  });
  const resNet = await withFetch(offline, () =>
    signinPOST(jsonRequest("/api/auth/signin", {
      email: "user@example.com",
      password: "secret",
    })));
  assert.equal(resNet.status, 500);
  assert.deepEqual(await resNet.json(), {
    error: "upstream_error",
    detail: "socket hang up",
  });
});

test("POST /api/auth/signin: 上游 200 但缺 session → 500 upstream_error", async () => {
  const f = fakeFetch(async () => jsonResponse(200, { user: { id: "user-1" } }));
  const res = await withFetch(f, () =>
    signinPOST(jsonRequest("/api/auth/signin", {
      email: "user@example.com",
      password: "secret",
    })));
  assert.equal(res.status, 500);
  assert.equal((await res.json()).error, "upstream_error");
});

test("POST /api/auth/signup / signin: 缺 SUPABASE 环境变量 → 500 server_misconfigured", async () => {
  const savedURL = process.env.SUPABASE_URL;
  const savedKey = process.env.SUPABASE_ANON_KEY;
  const f = fakeFetch(async () => jsonResponse(200, sessionJSON()));
  try {
    delete process.env.SUPABASE_URL;
    delete process.env.SUPABASE_ANON_KEY;
    for (const [handler, path] of [
      [signupPOST, "/api/auth/signup"],
      [signinPOST, "/api/auth/signin"],
    ]) {
      const res = await withFetch(f, () => handler(jsonRequest(path, {
        email: "user@example.com",
        password: "secret",
      })));
      assert.equal(res.status, 500);
      assert.equal((await res.json()).error, "server_misconfigured");
    }
    assert.equal(f.calls.length, 0);
  } finally {
    process.env.SUPABASE_URL = savedURL;
    process.env.SUPABASE_ANON_KEY = savedKey;
  }
});

// MARK: - /api/auth/refresh

test("POST /api/auth/refresh: 正常续期", async () => {
  const f = fakeFetch(async () => jsonResponse(200, sessionJSON({
    access_token: "at-2",
    refresh_token: "rt-2",
  })));
  const res = await withFetch(f, () =>
    refreshPOST(jsonRequest("/api/auth/refresh", { refreshToken: "rt-1" })));
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), {
    accessToken: "at-2",
    refreshToken: "rt-2",
    expiresAt: 1900000000,
    userID: "user-1",
  });
  assert.equal(f.calls[0].url, "https://example.supabase.co/auth/v1/token?grant_type=refresh_token");
  assert.equal(f.calls[0].init.headers.apikey, "anon-key");
  assert.deepEqual(f.calls[0].body, { refresh_token: "rt-1" });
});

test("POST /api/auth/refresh: 缺少 refreshToken → 400；上游拒绝 → 401", async () => {
  const f = fakeFetch(async () => jsonResponse(400, { error: "invalid_grant" }));
  const missing = await withFetch(f, () =>
    refreshPOST(jsonRequest("/api/auth/refresh", {})));
  assert.equal(missing.status, 400);
  assert.equal(f.calls.length, 0);

  const rejected = await withFetch(f, () =>
    refreshPOST(jsonRequest("/api/auth/refresh", { refreshToken: "stale" })));
  assert.equal(rejected.status, 401);
  const body = await rejected.json();
  assert.equal(body.error, "refresh_failed");
  assert.equal(body.detail, "invalid_grant");
});

// MARK: - /api/favorites/sync

test("POST /api/favorites/sync: 无 Bearer → 401，不调 Supabase", async () => {
  const f = fakeFetch(async () => jsonResponse(200, []));
  const res = await withFetch(f, () =>
    syncPOST(jsonRequest("/api/favorites/sync", { changes: [] })));
  assert.equal(res.status, 401);
  assert.equal((await res.json()).error, "unauthorized");
  assert.equal(f.calls.length, 0);
});

test("POST /api/favorites/sync: 坏 JSON / 非法 changes → 400", async () => {
  const f = fakeFetch(async () => jsonResponse(200, []));
  const headers = { authorization: "Bearer at-1" };
  const badJSON = await withFetch(f, () =>
    syncPOST(jsonRequest("/api/favorites/sync", "{oops", headers)));
  assert.equal(badJSON.status, 400);

  const badBody = await withFetch(f, () =>
    syncPOST(jsonRequest("/api/favorites/sync", { changes: [{ site: "x" }] }, headers)));
  assert.equal(badBody.status, 400);
  assert.equal(f.calls.length, 0);
});

test("POST /api/favorites/sync: 请求体超 2MB → 413，不调 Supabase", async () => {
  const f = fakeFetch(async () => jsonResponse(200, []));
  const huge = JSON.stringify({ changes: [], pad: "x".repeat(2 * 1024 * 1024 + 10) });
  const res = await withFetch(f, () =>
    syncPOST(jsonRequest("/api/favorites/sync", huge, { authorization: "Bearer at-1" })));
  assert.equal(res.status, 413);
  assert.equal((await res.json()).error, "payload_too_large");
  assert.equal(f.calls.length, 0);
});

test("POST /api/favorites/sync: 推送改动 + 返回全量（含墓碑）并做字段映射", async () => {
  const dbRows = [
    {
      user_id: "user-1",
      site: "https://a.com",
      drama_id: "1",
      name: "剧A",
      episode_count: 30,
      favorited_at: 1000,
      updated_at: 2000,
      deleted_at: null,
    },
    {
      user_id: "user-1",
      site: "https://b.com",
      drama_id: "2",
      name: null,
      episode_count: null,
      favorited_at: null,
      updated_at: 3000,
      deleted_at: 3000,
    },
  ];
  const f = fakeFetch(async () => jsonResponse(200, dbRows));
  const requestBody = {
    changes: [
      validChange(),
      { site: "https://b.com", dramaID: "2", favorite: false, updatedAt: 3000 },
    ],
  };
  const res = await withFetch(f, () =>
    syncPOST(jsonRequest("/api/favorites/sync", requestBody, { authorization: "Bearer at-1" })));
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), {
    items: [
      {
        site: "https://a.com",
        dramaID: "1",
        favorite: true,
        updatedAt: 2000,
        favoritedAt: 1000,
        name: "剧A",
        episodeCount: 30,
      },
      {
        site: "https://b.com",
        dramaID: "2",
        favorite: false,
        updatedAt: 3000,
      },
    ],
  });

  assert.equal(f.calls.length, 1);
  assert.equal(f.calls[0].url, "https://example.supabase.co/rest/v1/rpc/apply_favorite_changes");
  assert.equal(f.calls[0].init.method, "POST");
  assert.equal(f.calls[0].init.headers.apikey, "anon-key");
  assert.equal(f.calls[0].init.headers.authorization, "Bearer at-1");
  assert.deepEqual(f.calls[0].body, {
    p_changes: [
      {
        site: "https://a.com",
        drama_id: "1",
        favorite: true,
        updated_at: 1765785600123,
        favorited_at: 1765785600000,
        name: "剧A",
        episode_count: 30,
      },
      {
        site: "https://b.com",
        drama_id: "2",
        favorite: false,
        updated_at: 3000,
        favorited_at: null,
        name: null,
        episode_count: null,
      },
    ],
  });
});

test("POST /api/favorites/sync: 上游 401 → 401；上游异常 → 500 upstream_error", async () => {
  const unauthorized = fakeFetch(async () =>
    jsonResponse(401, { message: "JWT expired" }));
  const res401 = await withFetch(unauthorized, () =>
    syncPOST(jsonRequest("/api/favorites/sync", { changes: [] }, { authorization: "Bearer stale" })));
  assert.equal(res401.status, 401);
  assert.deepEqual(await res401.json(), { error: "unauthorized", detail: "JWT expired" });

  const broken = fakeFetch(async () => textResponse(502, "<html>bad gateway</html>"));
  const res500 = await withFetch(broken, () =>
    syncPOST(jsonRequest("/api/favorites/sync", { changes: [] }, { authorization: "Bearer at-1" })));
  assert.equal(res500.status, 500);
  assert.deepEqual(await res500.json(), {
    error: "upstream_error",
    detail: "postgrest_status_502",
  });
});

test("POST /api/favorites/sync: 网络异常 → 500 internal_error", async () => {
  const f = fakeFetch(async () => {
    throw new TypeError("fetch failed");
  });
  const res = await withFetch(f, () =>
    syncPOST(jsonRequest("/api/favorites/sync", { changes: [] }, { authorization: "Bearer at-1" })));
  assert.equal(res.status, 500);
  assert.equal((await res.json()).error, "internal_error");
});

test("服务端缺 SUPABASE 环境变量 → 500 server_misconfigured", async () => {
  const savedURL = process.env.SUPABASE_URL;
  const savedKey = process.env.SUPABASE_ANON_KEY;
  const f = fakeFetch(async () => jsonResponse(200, []));
  try {
    delete process.env.SUPABASE_URL;
    delete process.env.SUPABASE_ANON_KEY;
    const res = await withFetch(f, () =>
      syncPOST(jsonRequest("/api/favorites/sync", { changes: [] }, { authorization: "Bearer at-1" })));
    assert.equal(res.status, 500);
    assert.equal((await res.json()).error, "server_misconfigured");
    assert.equal(f.calls.length, 0);
  } finally {
    process.env.SUPABASE_URL = savedURL;
    process.env.SUPABASE_ANON_KEY = savedKey;
  }
});
