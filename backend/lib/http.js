// 统一的 HTTP 小工具：JSON 响应、错误类型、请求体解析。
// 接口都是 Vercel Node Functions 的 Web Handler 签名（Request → Response），
// 没有三方依赖，Node 测试里直接 import 即可调用。

export class HttpError extends Error {
  constructor(status, code, detail) {
    super(detail || code);
    this.name = "HttpError";
    this.status = status;
    this.code = code;
    this.detail = detail;
  }
}

export function json(status, body) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

export function errorResponse(status, code, detail) {
  return json(status, detail ? { error: code, detail } : { error: code });
}

export function errorResponseFrom(err, scope) {
  if (err instanceof HttpError) return errorResponse(err.status, err.code, err.detail);
  console.error(`[${scope}] ${err?.name || "Error"}: ${err?.message || err}`);
  return errorResponse(500, "internal_error", "服务端内部错误");
}

const MAX_BODY_BYTES = 2 * 1024 * 1024;

export async function parseJsonBody(request, maxBytes = MAX_BODY_BYTES) {
  const text = await request.text();
  if (Buffer.byteLength(text, "utf8") > maxBytes) {
    throw new HttpError(413, "payload_too_large", `请求体超过 ${maxBytes} 字节`);
  }
  if (!text.trim()) throw new HttpError(400, "bad_request", "请求体为空");
  try {
    return JSON.parse(text);
  } catch {
    throw new HttpError(400, "bad_request", "请求体不是合法 JSON");
  }
}

export function parseBearer(request) {
  const raw = request.headers.get("authorization") || "";
  const match = /^Bearer\s+(.+)$/i.exec(raw.trim());
  if (!match || !match[1].trim()) {
    throw new HttpError(401, "unauthorized", "缺少 Authorization: Bearer <accessToken>");
  }
  return match[1].trim();
}

export function requireString(value, field, { max = 4096 } = {}) {
  if (typeof value !== "string") {
    throw new HttpError(400, "bad_request", `${field} 必须是字符串`);
  }
  const trimmed = value.trim();
  if (!trimmed) throw new HttpError(400, "bad_request", `${field} 不能为空`);
  if (value.length > max) {
    throw new HttpError(400, "bad_request", `${field} 超过 ${max} 字符`);
  }
  return trimmed;
}
