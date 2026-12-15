import { HttpError, requireString } from "./http.js";

export const LIMITS = {
  maxChanges: 1000,
  site: 512,
  dramaID: 128,
  name: 200,
  maxEpisodes: 100000,
};

function optionalString(value, field, max) {
  if (value === undefined || value === null) return null;
  if (typeof value !== "string") {
    throw new HttpError(400, "bad_request", `${field} 必须是字符串或 null`);
  }
  if (value.length > max) {
    throw new HttpError(400, "bad_request", `${field} 超过 ${max} 字符`);
  }
  const trimmed = value.trim();
  return trimmed === "" ? null : value;
}

function validateChange(raw, index) {
  const at = `changes[${index}]`;
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
    throw new HttpError(400, "bad_request", `${at} 必须是对象`);
  }
  const site = requireString(raw.site, `${at}.site`, { max: LIMITS.site });
  const dramaID = requireString(raw.dramaID, `${at}.dramaID`, { max: LIMITS.dramaID });
  if (typeof raw.favorite !== "boolean") {
    throw new HttpError(400, "bad_request", `${at}.favorite 必须是布尔值`);
  }
  if (!Number.isSafeInteger(raw.updatedAt) || raw.updatedAt <= 0) {
    throw new HttpError(400, "bad_request", `${at}.updatedAt 必须是正整数毫秒时间戳`);
  }
  let favoritedAt = null;
  if (raw.favoritedAt !== undefined && raw.favoritedAt !== null) {
    if (!Number.isSafeInteger(raw.favoritedAt) || raw.favoritedAt <= 0) {
      throw new HttpError(400, "bad_request", `${at}.favoritedAt 必须是正整数毫秒时间戳`);
    }
    favoritedAt = raw.favoritedAt;
  }
  const name = optionalString(raw.name, `${at}.name`, LIMITS.name);
  let episodeCount = null;
  if (raw.episodeCount !== undefined && raw.episodeCount !== null) {
    if (!Number.isInteger(raw.episodeCount) ||
        raw.episodeCount < 0 ||
        raw.episodeCount > LIMITS.maxEpisodes) {
      throw new HttpError(
        400,
        "bad_request",
        `${at}.episodeCount 必须是 0..${LIMITS.maxEpisodes} 的整数`,
      );
    }
    episodeCount = raw.episodeCount;
  }
  return {
    site,
    dramaID,
    favorite: raw.favorite,
    updatedAt: raw.updatedAt,
    favoritedAt,
    name,
    episodeCount,
  };
}

export function validateSyncBody(body) {
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    throw new HttpError(400, "bad_request", "请求体必须是 JSON 对象");
  }
  if (!Array.isArray(body.changes)) {
    throw new HttpError(400, "bad_request", "changes 必须是数组");
  }
  if (body.changes.length > LIMITS.maxChanges) {
    throw new HttpError(400, "bad_request", `changes 最多 ${LIMITS.maxChanges} 条`);
  }
  return body.changes.map(validateChange);
}
