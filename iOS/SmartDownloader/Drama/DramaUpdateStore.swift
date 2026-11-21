import Foundation
import SQLite3

// MARK: - 收藏剧「是否有更新」状态（Service）
//
// 与 drama_cache 分开存的原因：缓存行会被下载接口 / 详情接口随时刷新，而
// 「用户已经确认到第几集」是用户视角的账本，不能被任何一次元数据刷新覆盖。
//
// 语义（AGENTS 第 5/7 条：Service 只读写，建表在 DramaDatabase）：
//   baseline_sort  用户已确认/看过的集号 —— 播放更新集、点收藏时抬高（进页只读）
//   latest_sort    最近一次批量检查看到的线上集号
//   hasUpdate      = latest_sort > baseline_sort（现算，不落列）
//
// 首次检查的种子：收藏是本次更新之前就有的（库里没有 state 行）时，
// 用本地缓存的最大集号当 baseline 落库——否则升级后第一次检查会把每一部
// 老收藏都标成「有更新」。点收藏时也会当场写一次 baseline，口径一致。
//
// 线程约定：与其它 Service 相同，连接按次开关；调用方负责主线程 / 串行队列。

enum DramaUpdateStore {

    /// 单部剧的更新状态（ProfileViewModel 装配「红点」只读这个）
    struct State {
        let baselineSort: Int
        /// nil = 还没成功检查过
        let latestSort: Int?

        var hasUpdate: Bool { (latestSort ?? 0) > baselineSort }
    }

    /// 批量检查的候选行（一次查询拿全，Checker 只做节流/排序/预算）
    struct Candidate {
        let site: String
        let dramaID: String
        let name: String?
        let baselineSort: Int
        let latestSort: Int?
        /// 最近一次「成功或失败」的检查时间（退避判定用）
        let checkedAt: String?
        let failCount: Int
    }

    // MARK: 读

    /// 批量读状态（一次连接）：键 = "site#dramaID"；没有 state 行的剧不出现在结果里
    static func states(for keys: [(site: String, dramaID: String)]) -> [String: State] {
        guard !keys.isEmpty, let db = DramaDatabase.open() else { return [:] }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        let sql = """
        SELECT baseline_sort, latest_sort FROM drama_update_state WHERE site=? AND drama_id=?;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            DramaDatabase.fail(db, "updateState batch prepare")
            return [:]
        }
        defer { sqlite3_finalize(stmt) }

        var result: [String: State] = [:]
        for key in keys {
            let id = "\(key.site)#\(key.dramaID)"
            guard result[id] == nil else { continue }   // 同剧重复键只读一次
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            DramaDatabase.bind(stmt, 1, key.site)
            DramaDatabase.bind(stmt, 2, key.dramaID)
            guard sqlite3_step(stmt) == SQLITE_ROW else { continue }
            let baseline = Int(sqlite3_column_int(stmt, 0))
            let latest = sqlite3_column_type(stmt, 1) == SQLITE_NULL
                ? nil : Int(sqlite3_column_int(stmt, 1))
            result[id] = State(baselineSort: baseline, latestSort: latest)
        }
        return result
    }

    /// 全部收藏里的待检查候选：收藏表 JOIN 缓存（跳过已完结的剧），
    /// 没有 state 行的剧用本地缓存最大集号当 baseline 种子，按「最久没检查」排序。
    /// 退避与单轮预算不在这里做——那是 Checker 的策略，不是数据口径。
    static func candidates() -> [Candidate] {
        guard let db = DramaDatabase.open() else {
            print("PLAYER_DBG [Update] candidates FAIL reason=openDB")
            return []
        }
        defer { sqlite3_close(db) }
        let sql = """
        SELECT f.site, f.drama_id, c.name,
               COALESCE(s.baseline_sort,
                        (SELECT MAX(e.sort) FROM drama_episodes e
                          WHERE e.site = f.site AND e.drama_id = f.drama_id), 0) AS baseline,
               s.latest_sort, s.checked_at, COALESCE(s.fail_count, 0)
        FROM drama_favorites f
        LEFT JOIN drama_update_state s ON s.site = f.site AND s.drama_id = f.drama_id
        LEFT JOIN drama_cache c ON c.site = f.site AND c.drama_id = f.drama_id
        WHERE c.update_status IS NULL OR c.update_status = ''
           OR (c.update_status NOT LIKE '%完结%' AND c.update_status NOT LIKE '%全%')
        ORDER BY (s.checked_at IS NULL) DESC, s.checked_at ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            DramaDatabase.fail(db, "updateCandidates prepare")
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [Candidate] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(Candidate(
                site: DramaDatabase.text(stmt, 0) ?? "",
                dramaID: DramaDatabase.text(stmt, 1) ?? "",
                name: DramaDatabase.text(stmt, 2),
                baselineSort: Int(sqlite3_column_int(stmt, 3)),
                latestSort: sqlite3_column_type(stmt, 4) == SQLITE_NULL
                    ? nil : Int(sqlite3_column_int(stmt, 4)),
                checkedAt: DramaDatabase.text(stmt, 5),
                failCount: Int(sqlite3_column_int(stmt, 6))))
        }
        print("PLAYER_DBG [Update] candidates favorites=\(rows.count)")
        return rows
    }

    // MARK: 写

    /// 检查成功：记下线上集号；baseline 只在首次插入时用种子值，之后永不被这里改动
    static func recordSuccess(site: String, dramaID: String, latestSort: Int,
                              status: String?, seedBaseline: Int) {
        guard let db = DramaDatabase.open() else { return }
        defer { sqlite3_close(db) }
        let now = ISO8601DateFormatter().string(from: Date())
        DramaDatabase.execWrite(db, """
        INSERT INTO drama_update_state
          (site, drama_id, baseline_sort, latest_sort, latest_status, checked_at, fail_count)
        VALUES (?,?,?,?,?,?,0)
        ON CONFLICT(site, drama_id) DO UPDATE SET
          latest_sort=excluded.latest_sort,
          latest_status=excluded.latest_status,
          checked_at=excluded.checked_at,
          fail_count=0
        """, what: "update success \(site)#\(dramaID)") { stmt in
            DramaDatabase.bind(stmt, 1, site)
            DramaDatabase.bind(stmt, 2, dramaID)
            sqlite3_bind_int(stmt, 3, Int32(max(seedBaseline, 0)))
            sqlite3_bind_int(stmt, 4, Int32(max(latestSort, 0)))
            DramaDatabase.bind(stmt, 5, status ?? "")
            DramaDatabase.bind(stmt, 6, now)
        }
    }

    /// 检查失败：只累计次数与时间（供退避），不动 latest 与 baseline
    static func recordFailure(site: String, dramaID: String, seedBaseline: Int) {
        guard let db = DramaDatabase.open() else { return }
        defer { sqlite3_close(db) }
        let now = ISO8601DateFormatter().string(from: Date())
        DramaDatabase.execWrite(db, """
        INSERT INTO drama_update_state (site, drama_id, baseline_sort, checked_at, fail_count)
        VALUES (?,?,?,?,1)
        ON CONFLICT(site, drama_id) DO UPDATE SET
          checked_at=excluded.checked_at,
          fail_count=fail_count + 1
        """, what: "update failure \(site)#\(dramaID)") { stmt in
            DramaDatabase.bind(stmt, 1, site)
            DramaDatabase.bind(stmt, 2, dramaID)
            sqlite3_bind_int(stmt, 3, Int32(max(seedBaseline, 0)))
            DramaDatabase.bind(stmt, 4, now)
        }
    }

    /// 「已读」回执：用户实际播放到的集号抬成 baseline（只升不降）。
    /// 不存在行时插入——收藏当场写 baseline 也走这里，保证口径只有一个入口。
    static func acknowledge(site: String, dramaID: String, sort: Int) {
        guard sort > 0 else { return }
        guard let db = DramaDatabase.open() else { return }
        defer { sqlite3_close(db) }
        DramaDatabase.execWrite(db, """
        INSERT INTO drama_update_state (site, drama_id, baseline_sort) VALUES (?,?,?)
        ON CONFLICT(site, drama_id) DO UPDATE SET
          baseline_sort=MAX(baseline_sort, excluded.baseline_sort)
        """, what: "update acknowledge \(site)#\(dramaID)") { stmt in
            DramaDatabase.bind(stmt, 1, site)
            DramaDatabase.bind(stmt, 2, dramaID)
            sqlite3_bind_int(stmt, 3, Int32(sort))
        }
        print("PLAYER_DBG [Update] acknowledge \(site)#\(dramaID) baseline>=\(sort)")
    }

    /// 只更新**已存在**的状态行（播放页用）：没有收藏/没有更新状态时不插入新行，
    /// 避免给未收藏的剧制造无意义的 update_state。
    static func acknowledgeIfTracked(site: String, dramaID: String, sort: Int) {
        guard sort > 0, let db = DramaDatabase.open() else { return }
        defer { sqlite3_close(db) }
        DramaDatabase.execWrite(db, """
        UPDATE drama_update_state
           SET baseline_sort = MAX(baseline_sort, ?)
         WHERE site=? AND drama_id=?;
        """, what: "update acknowledgeIfTracked \(site)#\(dramaID)") { stmt in
            sqlite3_bind_int(stmt, 1, Int32(sort))
            DramaDatabase.bind(stmt, 2, site)
            DramaDatabase.bind(stmt, 3, dramaID)
        }
        print("PLAYER_DBG [Update] acknowledgeIfTracked \(site)#\(dramaID) sort=\(sort)")
    }

    /// 取消收藏：清掉该剧的更新状态，避免取消后残留的行与将来重新收藏的旧基线
    static func remove(site: String, dramaID: String) {
        guard let db = DramaDatabase.open() else { return }
        defer { sqlite3_close(db) }
        DramaDatabase.execWrite(db, "DELETE FROM drama_update_state WHERE site=? AND drama_id=?;",
                                what: "update state delete \(site)#\(dramaID)") { stmt in
            DramaDatabase.bind(stmt, 1, site)
            DramaDatabase.bind(stmt, 2, dramaID)
        }
        print("PLAYER_DBG [Update] state removed \(site)#\(dramaID)")
    }
}
