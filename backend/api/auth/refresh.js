import {
  errorResponse,
  errorResponseFrom,
  json,
  parseJsonBody,
  requireString,
} from "../../lib/http.js";
import { refreshSupabaseSession } from "../../lib/supabase.js";

// POST /api/auth/refresh
// 请求 { refreshToken } → 200 { accessToken, refreshToken, expiresAt, userID }
export async function POST(request) {
  try {
    const body = await parseJsonBody(request);
    const refreshToken = requireString(body?.refreshToken, "refreshToken", { max: 4096 });
    const result = await refreshSupabaseSession(refreshToken);
    if (!result.ok) return errorResponse(401, "refresh_failed", result.detail);
    return json(200, result.session);
  } catch (err) {
    return errorResponseFrom(err, "auth/refresh");
  }
}
