import Foundation
import SQLite3

/// Desktop foreground checking uses the same local acknowledgement ledger as iOS.
/// A check never persists fetched drama metadata or changes downloaded files.
public final class SDDramaUpdateChecker {
    public static let shared = SDDramaUpdateChecker()
    public static let didChange = Notification.Name("SDDramaUpdateChecker.didChange")
    private let queue = DispatchQueue(label: "smartdownloader.favorite-updates", qos: .utility)
    private let lock = NSLock()
    private var running = false

    private init() {}

    public func checkIfNeeded() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        lock.unlock()
        queue.async {
            let count = Self.run(fetch: { target in
                try SDDramaSession(target: target).fetchInfo(persist: false)
            })
            self.lock.lock()
            self.running = false
            self.lock.unlock()
            if count > 0 {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.didChange, object: nil)
                }
            }
        }
    }

    struct Candidate {
        let target: SDDramaTarget
        let version: Int
        let baseline: Int
        let checkedAt: String?
        let failures: Int
    }

    static func candidates(dbURL: URL?) -> [Candidate] {
        guard let db = SDDramaDatabase.open(dbURL: dbURL ?? SDDramaDatabase.dbURL()) else { return [] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = """
        SELECT f.site, f.drama_id, COALESCE(f.updated_at,0),
               COALESCE(s.baseline_sort, (SELECT MAX(e.sort) FROM drama_episodes e
                   WHERE e.site=f.site AND e.drama_id=f.drama_id), 0),
               s.checked_at, COALESCE(s.fail_count,0)
          FROM drama_favorites f
          LEFT JOIN drama_update_state s USING(site,drama_id)
          LEFT JOIN drama_cache c USING(site,drama_id)
         WHERE f.deleted_at IS NULL
           AND (c.update_status IS NULL OR c.update_status='' OR
                 (c.update_status NOT LIKE '%完结%' AND c.update_status NOT LIKE '%全%'))
           AND (s.latest_status IS NULL OR
                 (s.latest_status NOT LIKE '%完结%' AND s.latest_status NOT LIKE '%全%'))
         ORDER BY (s.checked_at IS NULL) DESC, s.checked_at ASC, f.site, f.drama_id;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var rows: [Candidate] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let site = SDBind.columnText(stmt, 0), let id = SDBind.columnText(stmt, 1) else { continue }
            rows.append(Candidate(target: SDDramaTarget(site: site, dramaID: id, episodeNumber: 1),
                                  version: SDBind.columnInt(stmt, 2) ?? 0,
                                  baseline: SDBind.columnInt(stmt, 3) ?? 0,
                                  checkedAt: SDBind.columnText(stmt, 4),
                                  failures: SDBind.columnInt(stmt, 5) ?? 0))
        }
        return rows
    }

    /// Injectable synchronous round for tests; production always runs on the utility queue.
    @discardableResult
    static func run(dbURL: URL? = nil, now: Date = Date(),
                    pause: () -> Void = { Thread.sleep(forTimeInterval: Double.random(in: 0.2...0.5)) },
                    fetch: (SDDramaTarget) throws -> SDAPIDramaInfo) -> Int {
        let stamp = ISO8601DateFormatter().string(from: now)
        let pending = candidates(dbURL: dbURL).filter { item in
            guard item.failures > 0, let checked = item.checkedAt,
                  let date = ISO8601DateFormatter().date(from: checked) else { return true }
            let hours = item.failures == 1 ? 6 : (item.failures == 2 ? 24 : 72)
            return now.timeIntervalSince(date) >= Double(hours * 3600)
        }.prefix(30)
        var count = 0
        var connectivityFailures = 0
        for candidate in pending {
            do {
                let info = try fetch(candidate.target)
                guard let latest = info.episodes.map(\.sort).filter({ $0 > 0 }).max() else {
                    throw URLError(.cannotParseResponse)
                }
                record(candidate, latest: latest, status: info.updateStatus, stamp: stamp, dbURL: dbURL)
                connectivityFailures = 0
            } catch {
                record(candidate, latest: nil, status: nil, stamp: stamp, dbURL: dbURL)
                let ns = error as NSError
                let connectivity = ns.domain == NSURLErrorDomain &&
                    [NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut, NSURLErrorCannotFindHost,
                     NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost,
                     NSURLErrorDNSLookupFailed, NSURLErrorSecureConnectionFailed].contains(ns.code)
                connectivityFailures = connectivity ? connectivityFailures + 1 : 0
            }
            count += 1
            if connectivityFailures >= 2 { break }
            pause()
        }
        return count
    }

    /// Do not recreate a state for a favorite removed/re-added while its request was in flight.
    private static func record(_ candidate: Candidate, latest: Int?, status: String?, stamp: String, dbURL: URL?) {
        guard let db = SDDramaDatabase.open(dbURL: dbURL ?? SDDramaDatabase.dbURL()) else { return }
        defer { sqlite3_close(db) }
        let sql = """
        INSERT INTO drama_update_state(site,drama_id,baseline_sort,latest_sort,latest_status,checked_at,fail_count)
        SELECT ?,?,?,?,?,?,? WHERE EXISTS (
          SELECT 1 FROM drama_favorites f WHERE f.site=? AND f.drama_id=?
          AND f.deleted_at IS NULL AND COALESCE(f.updated_at,0)=?)
        ON CONFLICT(site,drama_id) DO UPDATE SET
          baseline_sort=CASE WHEN drama_update_state.baseline_sort=0 AND drama_update_state.latest_sort IS NULL
                             AND excluded.latest_sort IS NOT NULL THEN excluded.baseline_sort
                             ELSE drama_update_state.baseline_sort END,
          latest_sort=COALESCE(MAX(drama_update_state.latest_sort,excluded.latest_sort),
                               drama_update_state.latest_sort,excluded.latest_sort),
          latest_status=COALESCE(excluded.latest_status,drama_update_state.latest_status),
          checked_at=excluded.checked_at,
          fail_count=CASE WHEN excluded.latest_sort IS NULL THEN drama_update_state.fail_count+1 ELSE 0 END;
        """
        SDDramaDatabase.execWrite(db, sql, what: "favorite update check") { stmt in
            SDBind.text(stmt, 1, candidate.target.site)
            SDBind.text(stmt, 2, candidate.target.dramaID)
            // An imported favorite with no local episode list cannot establish an unread baseline.
            SDBind.int(stmt, 3, candidate.baseline > 0 ? candidate.baseline : (latest ?? 0))
            SDBind.int(stmt, 4, latest)
            SDBind.text(stmt, 5, status)
            SDBind.text(stmt, 6, stamp)
            SDBind.int(stmt, 7, latest == nil ? 1 : 0)
            SDBind.text(stmt, 8, candidate.target.site)
            SDBind.text(stmt, 9, candidate.target.dramaID)
            SDBind.int(stmt, 10, candidate.version)
        }
    }
}
