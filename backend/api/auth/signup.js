import {
  errorResponse,
  errorResponseFrom,
  json,
  parseJsonBody,
  requireEmail,
  requireRawString,
} from "../../lib/http.js";
import { signUpWithEmail } from "../../lib/supabase.js";

// POST /api/auth/signup
// 请求 { email, password } → 200 { accessToken, refreshToken, expiresAt, userID }
export async function POST(request) {
  try {
    const body = await parseJsonBody(request);
    const email = requireEmail(body?.email, "email");
    const password = requireRawString(body?.password, "password", { min: 6, max: 72 });
    const result = await signUpWithEmail(email, password);
    if (!result.ok) return errorResponse(result.status, result.code, result.detail);
    return json(200, result.session);
  } catch (err) {
    return errorResponseFrom(err, "auth/signup");
  }
}
