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
        self.playCountText = Self.parseCount(validText) != nil ? validText : nil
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

    public static func parseCount(_ text: String?) -> Int? {
        guard var value = text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty else { return nil }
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

    static func fromJSON(_ raw: String?) -> SDDramaCardMetadata {
        guard let raw, let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return SDDramaCardMetadata() }
        let count = object["play_count"] as? Int ?? parseCount(object["play_count"] as? String)
        let tags = (object["tags"] as? [String])?.joined(separator: " ") ?? object["tags"] as? String
        return SDDramaCardMetadata(playCount: count, playCountText: object["play_count_text"] as? String, tags: tags)
    }
}

extension SDDramaCache {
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
            if detail.playCount == nil || detail.tags == nil, let numericID = Int(key.dramaID) {
                stmt = nil
                if sqlite3_prepare_v2(db, """
                    SELECT play_count,play_count_text,tags FROM drama_related
                    WHERE site=? AND related_video_id=? ORDER BY updated_at DESC
                    """, -1, &stmt, nil) == SQLITE_OK {
                    SDBind.text(stmt, 1, key.site); SDBind.int(stmt, 2, numericID)
                    while sqlite3_step(stmt) == SQLITE_ROW, detail.playCount == nil || detail.tags == nil {
                        let related = SDDramaCardMetadata(playCount: SDBind.columnInt(stmt, 0), playCountText: SDBind.columnText(stmt, 1), tags: SDBind.columnText(stmt, 2))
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
