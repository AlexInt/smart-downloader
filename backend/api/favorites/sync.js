import {
  errorResponse,
  errorResponseFrom,
  json,
  parseBearer,
  parseJsonBody,
} from "../../lib/http.js";
import { validateSyncBody } from "../../lib/favorites.js";
import { applyFavoriteChanges } from "../../lib/supabase.js";

// POST /api/favorites/sync
// Authorization: Bearer <accessToken>
// 请求 { changes: [...] } → 200 { items: [...] }（该用户全量，含墓碑）
export async function POST(request) {
  try {
    const accessToken = parseBearer(request);
    const body = await parseJsonBody(request);
    const changes = validateSyncBody(body);
    const result = await applyFavoriteChanges(accessToken, changes);
    if (!result.ok) {
      if (result.status === 401) return errorResponse(401, "unauthorized", result.detail);
      return errorResponse(500, "upstream_error", result.detail);
    }
    return json(200, { items: result.items });
  } catch (err) {
    return errorResponseFrom(err, "favorites/sync");
  }
}
