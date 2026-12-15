import {
  errorResponse,
  errorResponseFrom,
  json,
  parseJsonBody,
  requireString,
} from "../../lib/http.js";
import { exchangeAppleIdToken } from "../../lib/supabase.js";

// POST /api/auth/apple
// 请求 { identityToken } → 200 { accessToken, refreshToken, expiresAt, userID }
export async function POST(request) {
  try {
    const body = await parseJsonBody(request);
    const identityToken = requireString(body?.identityToken, "identityToken", { max: 8192 });
    const result = await exchangeAppleIdToken(identityToken);
    if (!result.ok) return errorResponse(401, "apple_sign_in_failed", result.detail);
    return json(200, result.session);
  } catch (err) {
    return errorResponseFrom(err, "auth/apple");
  }
}
