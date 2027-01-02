import Foundation
import SQLite3

/// Site-supplied popularity, not the user's local playback history.
public struct SDDramaCardMetadata: Equatable, Sendable {
    public let playCount: Int?
    public let playCountText: String?
    public let tags: String?

    public init(playCount: Int? = nil, playCountText: String? = nil, tags: String? = nil) {
        let validText = playCountText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.playCount = playCount.flatMap { $0 >= 0 ? $0 : nil } ?? Self.parseCount(validText)
        self.playCountText = Self.parseCount(validText) != nil ? Self.normalizedCountText(validText) : nil
        let parts = (tags ?? "").components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "/、,，|#")))
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        let cleaned = parts.filter { seen.insert($0).inserted }.joined(separator: " / ")
        self.tags = cleaned.isEmpty ? nil : cleaned
    }

    public var displayPlayCount: String {
        if let playCountText { return playCountText }
        guard let count = playCount else { return "—" }
        if count >= 100_000_000 { return String(format: "%.1f亿", locale: Locale(identifier: "en_US_POSIX"), Double(count) / 100_000_000) }
        if count >= 10_000 { return String(format: "%.1f万", locale: Locale(identifier: "en_US_POSIX"), Double(count) / 10_000) }
        return String(count)
    }

    /// Mac 网页列表实测为「6.6W播放」，显示去掉重复的播放后缀并统一万单位。
    private static func normalizedCountText(_ text: String?) -> String? {
        guard var value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasSuffix("播放") { value.removeLast(2) }
        value = value.trimmingCharacters(in: .whitespaces)
        if let range = value.range(of: #"[Ww](?=\+?$)"#, options: .regularExpression) {
            value.replaceSubrange(range, with: "万")
        }
        return value
    }

    public static func parseCount(_ text: String?) -> Int? {
        guard var value = normalizedCountText(text)?.lowercased(), !value.isEmpty else { return nil }
        value = value.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "，", with: "")
        if value.hasSuffix("+") { value.removeLast() }
        let units: [(String, Double)] = [("万", 10_000), ("萬", 10_000), ("亿", 100_000_000), ("億", 100_000_000),
                                         ("k", 1_000), ("m", 1_000_000), ("b", 1_000_000_000)]
        var multiplier = 1.0
        for (suffix, factor) in units where value.hasSuffix(suffix) {
            value.removeLast(suffix.count); multiplier = factor; break
        }
        value = value.trimmingCharacters(in: .whitespaces)
        guard value.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil,
              let number = Double(value), let count = Int(exactly: (number * multiplier).rounded()), count >= 0 else { return nil }
        return count
    }

    /// Stable sorting, unknown values always follow known values in either direction.
    public static func ordered<T>(_ items: [T], ascending: Bool, count: (T) -> Int?) -> [T] {
        items.enumerated().sorted { a, b in
            switch (count(a.element), count(b.element)) {
            case let (x?, y?) where x != y: return ascending ? x < y : x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }

    /// nil = 字段缺失/类型错误；空字符串 = 接口明确没有标签。
    static func detailTags(_ value: Any?) -> String? {
        let raw: String
        if let list = value as? [String] { raw = list.joined(separator: " ") }
        else if let text = value as? String { raw = text }
        else { return nil }
        return SDDramaCardMetadata(tags: raw).tags ?? ""
    }

    static func fromJSON(_ raw: String?) -> SDDramaCardMetadata {
        guard let raw, let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return SDDramaCardMetadata() }
        let count = object["play_count"] as? Int ?? parseCount(object["play_count"] as? String)
        let tags = detailTags(object["tags"]) ?? object["tags"] as? String
        return SDDramaCardMetadata(playCount: count, playCountText: object["play_count_text"] as? String, tags: tags)
    }
}

/// 网站卡片可能把状态、播放量和剧名紧挨着输出，或省略「播放」两字。
/// 仅从开头消费有明确特征的元数据，不截断真正的剧名。
public struct SDRecommendationCardText: Equatable, Sendable {
    public let title: String?
    public let playCountText: String?
    public let status: String?

    public init(_ raw: String?) {
        var rest = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var play: String?
        var badge: String?
        var progress: String?
        let number = #"[0-9]+(?:[,，][0-9]{3})*(?:\.[0-9]+)?"#
        let unit = #"[Ww万萬亿億kKmMbB]"#
        let update = #"(?:更新至|更新到|已更新至?)\s*第?\s*[0-9]+\s*[集话話]"#
        let statusWords = #"(?:完结|完結|全集|连载|連載|新)"#
        func consume(_ pattern: String) -> String? {
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)),
                  let range = Range(match.range, in: rest),
                  let value = Range(match.range(at: 1), in: rest) else { return nil }
            let result = String(rest[value])
            rest.removeSubrange(range)
            rest = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            return result
        }
        // 例如「新5.1W更新至第8集 剧名」和「完结5.8W播放 剧名」。
        for _ in 0..<6 {
            if progress == nil, let value = consume("^(" + update + ")") {
                progress = value.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            } else if badge == nil, let value = consume("^(" + statusWords + #")(?=\s*(?:"# + number + #"\s*"# + unit + #"?\s*\+?\s*播放|"# + number + #"\s*"# + unit + #"\s*\+?\s*"# + update + "|" + update + #")|[\r\n]|$)"#) {
                badge = value
            } else if play == nil, let value = consume("^(" + number + #"\s*"# + unit + #"?\s*\+?)\s*播放"#) {
                play = value.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            } else if play == nil, let value = consume("^(" + number + #"\s*"# + unit + #"\s*\+?)\s*(?="# + update + #"|[\r\n])"#) {
                play = value.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            } else {
                break
            }
        }
        let clean = rest.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        title = clean.isEmpty ? nil : clean
        playCountText = SDDramaCardMetadata(playCountText: play).playCountText
        status = badge ?? progress
    }
}

extension SDRecommendation {
    /// 同时修复已有缓存与新收割数据；不修改剧号、封面或真实标签。
    public var normalizedCard: SDRecommendation {
        let parsed = SDRecommendationCardText(title)
        let supplied = SDDramaCardMetadata.parseCount(playCountText) != nil ? playCountText : nil
        let meta = SDDramaCardMetadata(playCount: playCount, playCountText: supplied ?? parsed.playCountText)
        let badge = serializeStatusText?.trimmingCharacters(in: .whitespacesAndNewlines)
        return SDRecommendation(videoID: videoID, title: parsed.title, cover: cover, tags: tags,
                                playCount: meta.playCount, playCountText: meta.playCountText,
                                serializeStatusText: badge?.isEmpty == false ? badge : parsed.status,
                                contentAccessType: contentAccessType)
    }
}

/// 同一套海报角标数据：最多两行，按真实场景决定内容，不虚构下载量或集数。
public struct SDPosterBadge: Equatable, Sendable {
    public let primary: String
    public let secondary: String?

    public init?(primary: String?, secondary: String? = nil) {
        let clean: (String?) -> String? = { text in
            guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty, value != "—" else { return nil }
            return value
        }
        let first = clean(primary), second = clean(secondary)
        guard let value = first ?? second else { return nil }
        self.primary = value
        self.secondary = first != nil && second != value ? second : nil
    }

    /// 库里暂未统计容量时仍保留明确的占位；散装文件不能冒充某一集。
    private init(validPrimary: String, secondary: String?) {
        self.primary = validPrimary
        self.secondary = secondary
    }

    public static func downloaded(countText: String, sizeText: String?) -> SDPosterBadge {
        let primary = countText.trimmingCharacters(in: .whitespacesAndNewlines)
        let size = sizeText?.trimmingCharacters(in: .whitespacesAndNewlines)
        return SDPosterBadge(validPrimary: primary.isEmpty ? "本地文件" : primary,
                             secondary: size?.isEmpty == false ? size : "—")
    }

    public static func profile(progress: String, status: String?, finished: Bool = false) -> SDPosterBadge? {
        if finished { return SDPosterBadge(primary: progress, secondary: "已下完") }
        // 观看进度本来有当前集与总集两个字段，两行显示避免三列卡窄宽截断。
        let parts = progress.components(separatedBy: " / ")
        if parts.count == 2 { return SDPosterBadge(primary: parts[0], secondary: "共 " + parts[1]) }
        return SDPosterBadge(primary: progress, secondary: status)
    }

    public static func recommendation(status: String?, access: String?) -> SDPosterBadge? {
        SDPosterBadge(primary: status, secondary: access?.lowercased() == "vip" ? "VIP" : nil)
    }
}

extension SDDramaCache {
    public static func enrichedRecommendations(site: String, items: [SDRecommendation], dbURL: URL? = nil) -> [SDRecommendation] {
        let keys = items.compactMap { item -> (String, String)? in
            item.videoID.map { (site, String($0)) }
        }
        let values = cardMetadata(for: keys, dbURL: dbURL)
        return items.map { raw in
            let item = raw.normalizedCard
            let current = SDDramaCardMetadata(playCount: item.playCount, playCountText: item.playCountText, tags: item.tags)
            let cached = item.videoID.flatMap { values["\(site)#\($0)"] }
            return SDRecommendation(videoID: item.videoID, title: item.title, cover: item.cover,
                tags: cached?.tags ?? current.tags,
                playCount: current.playCount ?? cached?.playCount,
                playCountText: current.playCount != nil ? current.playCountText : cached?.playCountText,
                serializeStatusText: item.serializeStatusText, contentAccessType: item.contentAccessType)
        }
    }

    /// 仅查询该剧自己的详情标签或独立补查缓存；标签列表页的分类不算完整标签。
    static func authoritativeRecommendationTags(site: String, videoIDs: [Int], dbURL: URL? = nil) -> [Int: String] {
        guard !videoIDs.isEmpty, let db = SDDramaDatabase.open(dbURL: dbURL ?? SDDramaDatabase.dbURL()) else { return [:] }
        defer { sqlite3_close(db) }
        var result: [Int: String] = [:]
        for id in Set(videoIDs) {
            var stmt: OpaquePointer?
            var tags: String?
            if sqlite3_prepare_v2(db, "SELECT tags, api_detail FROM drama_cache WHERE site=? AND drama_id=?", -1, &stmt, nil) == SQLITE_OK {
                SDBind.text(stmt, 1, site); SDBind.text(stmt, 2, String(id))
                if sqlite3_step(stmt) == SQLITE_ROW {
                    tags = SDDramaCardMetadata(tags: SDBind.columnText(stmt, 0)).tags
                        ?? SDDramaCardMetadata.fromJSON(SDBind.columnText(stmt, 1)).tags
                }
            }
            sqlite3_finalize(stmt)
            if let known = tags ?? supplementalRecommendationTags(site: site, dramaID: String(id), db: db) {
                result[id] = known
            }
        }
        return result
    }

    private static func supplementalRecommendationTags(site: String, dramaID: String, db: OpaquePointer?) -> String? {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, """
            SELECT tags FROM drama_recommendation_tags
            WHERE site=? AND drama_id=? AND (tags<>'' OR checked_at>=?)
            """, -1, &stmt, nil) == SQLITE_OK else { return nil }
        SDBind.text(stmt, 1, site); SDBind.text(stmt, 2, dramaID)
        sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970 - 86_400)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return SDDramaCardMetadata(tags: SDBind.columnText(stmt, 0)).tags ?? ""
    }

    /// Read the existing detail columns, fallback to raw detail or the newest recommendation for the same site/id.
    /// One connection per batch, no network and no on-screen SQLite queries.
    public static func cardMetadata(for keys: [(site: String, dramaID: String)], dbURL: URL? = nil) -> [String: SDDramaCardMetadata] {
        guard !keys.isEmpty, let db = SDDramaDatabase.open(dbURL: dbURL ?? SDDramaDatabase.dbURL()) else { return [:] }
        defer { sqlite3_close(db) }
        var result: [String: SDDramaCardMetadata] = [:]
        for key in keys {
            let id = "\(key.site)#\(key.dramaID)"
            guard result[id] == nil else { continue }
            var detail = SDDramaCardMetadata()
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT play_count,play_count_text,tags,api_detail FROM drama_cache WHERE site=? AND drama_id=?", -1, &stmt, nil) == SQLITE_OK {
                SDBind.text(stmt, 1, key.site); SDBind.text(stmt, 2, key.dramaID)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    let stored = SDDramaCardMetadata(playCount: SDBind.columnInt(stmt, 0), playCountText: SDBind.columnText(stmt, 1), tags: SDBind.columnText(stmt, 2))
                    let raw = stored.playCount == nil || stored.tags == nil ? SDDramaCardMetadata.fromJSON(SDBind.columnText(stmt, 3)) : SDDramaCardMetadata()
                    detail = SDDramaCardMetadata(playCount: stored.playCount ?? raw.playCount,
                        playCountText: stored.playCount != nil ? stored.playCountText : raw.playCountText,
                        tags: stored.tags ?? raw.tags)
                }
                sqlite3_finalize(stmt)
            }
            if detail.tags == nil, let tags = supplementalRecommendationTags(site: key.site, dramaID: key.dramaID, db: db),
               !tags.isEmpty {
                detail = SDDramaCardMetadata(playCount: detail.playCount, playCountText: detail.playCountText, tags: tags)
            }
            if detail.playCount == nil || detail.tags == nil, let numericID = Int(key.dramaID) {
                stmt = nil
                if sqlite3_prepare_v2(db, """
                    SELECT play_count,play_count_text,tags,title FROM drama_related
                    WHERE site=? AND related_video_id=? ORDER BY updated_at DESC
                    """, -1, &stmt, nil) == SQLITE_OK {
                    SDBind.text(stmt, 1, key.site); SDBind.int(stmt, 2, numericID)
                    while sqlite3_step(stmt) == SQLITE_ROW, detail.playCount == nil || detail.tags == nil {
                        let rawCount = SDBind.columnText(stmt, 1)
                        let parsed = SDRecommendationCardText(SDBind.columnText(stmt, 3))
                        let related = SDDramaCardMetadata(playCount: SDBind.columnInt(stmt, 0),
                            playCountText: SDDramaCardMetadata.parseCount(rawCount) != nil ? rawCount : parsed.playCountText,
                            tags: SDBind.columnText(stmt, 2))
                        detail = SDDramaCardMetadata(playCount: detail.playCount ?? related.playCount,
                            playCountText: detail.playCount != nil ? detail.playCountText : related.playCountText,
                            tags: detail.tags ?? related.tags)
                    }
                    sqlite3_finalize(stmt)
                }
            }
            result[id] = detail
        }
        return result
    }
}
