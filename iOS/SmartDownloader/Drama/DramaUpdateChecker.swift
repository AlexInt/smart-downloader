import Foundation

// MARK: - 收藏剧更新检查（Service）
//
// 进 App / 回前台时，把「收藏」里的剧串行问一遍站点：线上最新集号有没有超过
// 用户已确认的集号（baseline）。结果只写 drama_update_state，**不碰 drama_cache**——
// 批量场景下站点偶发返回半截集列表，走 saveInfo 会连带删掉本地已下载集的记录；
// 真正的元数据刷新仍然只发生在用户进剧集页时。
//
// 节奏（用户 2026-11-20 拍板）：
//   - 只查收藏；单轮最多 30 部
//   - 串行请求 + 200~500ms 抖动（站点 WAF 对高频敏感）
//   - 整轮 6 小时内不重复；失败的剧按 6h / 24h / 72h 退避
//   - 连续两个连接层失败（离线 / 蜂窝被墙）直接中止本轮，不把 30 部全打满
//
// 线程：与 DramaSession 一致，状态只在主线程访问；请求回调本来就回主线程。

extension Notification.Name {
    /// 一轮检查结束且状态有变化（ProfileViewModel 据此重读红点）
    static let dramaUpdatesDidChange = Notification.Name("DramaUpdatesDidChange")
}

final class DramaUpdateChecker {

    static let shared = DramaUpdateChecker()

    /// 单轮上限（用户拍板 30 部；收藏更多时按「最久没检查」轮转）
    static let maxPerRound = 30
    /// 整轮最小间隔：防止频繁冷启动/切前台反复打站点
    static let roundInterval: TimeInterval = 6 * 3600
    private static let lastRoundKey = "DramaUpdateChecker.lastRoundAt"

    private var running = false
    private var pending: [DramaUpdateStore.Candidate] = []
    private var checkedCount = 0
    private var updatedCount = 0
    private var failedCount = 0
    private var consecutiveConnectivityFailures = 0
    private var aborted = false
    private var roundStartedAt: CFAbsoluteTime = 0

    private init() {}

    /// 入口：进 App / 回前台调用（重复调用安全，内部节流 + 在飞保护）
    func checkIfNeeded(reason: String) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.checkIfNeeded(reason: reason) }
            return
        }
        guard !isDeterministicPreview else {
            print("PLAYER_DBG [Update] skip reason=previewMode trigger=\(reason)")
            return
        }
        guard !running else {
            print("PLAYER_DBG [Update] skip reason=alreadyRunning trigger=\(reason)")
            return
        }
        let last = UserDefaults.standard.double(forKey: Self.lastRoundKey)
        let elapsed = Date().timeIntervalSince1970 - last
        if last > 0, elapsed < Self.roundInterval {
            let left = Int((Self.roundInterval - elapsed) / 60)
            print("PLAYER_DBG [Update] skip reason=interval left=\(left)m<\(Int(Self.roundInterval / 3600))h trigger=\(reason)")
            return
        }

        let all = DramaUpdateStore.candidates()
        let eligible = all.filter { isEligible($0) }
        let picked = Array(eligible.prefix(Self.maxPerRound))
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastRoundKey)
        guard !picked.isEmpty else {
            print("PLAYER_DBG [Update] skip reason=noCandidates favorites=\(all.count) trigger=\(reason)")
            return
        }

        running = true
        aborted = false
        pending = picked
        checkedCount = 0
        updatedCount = 0
        failedCount = 0
        consecutiveConnectivityFailures = 0
        roundStartedAt = CFAbsoluteTimeGetCurrent()
        print("PLAYER_DBG [Update] round begin trigger=\(reason) favorites=\(all.count) "
              + "eligible=\(eligible.count) picked=\(picked.count)")
        runNext()
    }

    /// 新增收藏后调用：清掉整轮节流，让下一次进前台立刻把新收藏纳入检查
    ///（不在这里直接发请求——收藏动作本身不应该被网络拖慢）
    func invalidateRoundThrottle() {
        UserDefaults.standard.set(0.0, forKey: Self.lastRoundKey)
        print("PLAYER_DBG [Update] throttle cleared reason=favoriteAdded")
    }

    // MARK: 候选筛选（退避）

    private func isEligible(_ candidate: DramaUpdateStore.Candidate) -> Bool {
        guard candidate.failCount > 0, let raw = candidate.checkedAt,
              let checkedAt = ISO8601DateFormatter().date(from: raw) else { return true }
        let cooldown: TimeInterval
        switch candidate.failCount {
        case 1: cooldown = 6 * 3600
        case 2: cooldown = 24 * 3600
        default: cooldown = 72 * 3600
        }
        let wait = Date().timeIntervalSince(checkedAt)
        if wait < cooldown {
            print("PLAYER_DBG [Update] backoff \(candidate.site)#\(candidate.dramaID) "
                  + "fail=\(candidate.failCount) wait=\(Int(wait / 60))m<\(Int(cooldown / 3600))h")
            return false
        }
        return true
    }

    // MARK: 串行执行

    private func runNext() {
        guard !aborted else {
            finish()
            return
        }
        guard !pending.isEmpty else {
            finish()
            return
        }
        let candidate = pending.removeFirst()
        let target = DramaTarget(site: candidate.site, dramaID: candidate.dramaID)
        let session = DramaSession(target: target)
        print("PLAYER_DBG [Update] request \(target.site)#\(target.dramaID) "
              + "name=\(candidate.name ?? "nil") baseline=\(candidate.baselineSort) "
              + "latest=\(candidate.latestSort.map(String.init) ?? "nil") remaining=\(pending.count)")

        session.fetchInfo { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let info):
                self.consecutiveConnectivityFailures = 0
                let latest = info.episodes.map(\.sort).max() ?? 0
                let hasUpdate = latest > candidate.baselineSort
                let hadUpdate = (candidate.latestSort ?? 0) > candidate.baselineSort
                DramaUpdateStore.recordSuccess(site: candidate.site, dramaID: candidate.dramaID,
                                               latestSort: latest, status: info.updateStatus,
                                               seedBaseline: candidate.baselineSort)
                self.checkedCount += 1
                if hasUpdate { self.updatedCount += 1 }
                print("PLAYER_DBG [Update] success \(candidate.site)#\(candidate.dramaID) "
                      + "latest=\(latest) baseline=\(candidate.baselineSort) "
                      + "hasUpdate=\(hadUpdate)->\(hasUpdate) status=\(info.updateStatus ?? "nil")")
            case .failure(let error):
                DramaUpdateStore.recordFailure(site: candidate.site, dramaID: candidate.dramaID,
                                               seedBaseline: candidate.baselineSort)
                self.checkedCount += 1
                self.failedCount += 1
                if Self.isConnectivityFailure(error) {
                    self.consecutiveConnectivityFailures += 1
                } else {
                    self.consecutiveConnectivityFailures = 0
                }
                print("PLAYER_DBG [Update] failure \(candidate.site)#\(candidate.dramaID) "
                      + "err=\(error.localizedDescription) connectivity=\(Self.isConnectivityFailure(error)) "
                      + "streak=\(self.consecutiveConnectivityFailures)")
                if self.consecutiveConnectivityFailures >= 2 {
                    self.aborted = true
                    print("PLAYER_DBG [Update] abort reason=connectivity streak=\(self.consecutiveConnectivityFailures) "
                          + "skipped=\(self.pending.count)")
                }
            }
            // 剧间抖动：串行 + 200~500ms，避免固定节奏被 WAF 认出来
            let delay = 0.2 + Double.random(in: 0...0.3)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.runNext()
            }
        }
    }

    private func finish() {
        running = false
        pending = []
        let elapsed = Int((CFAbsoluteTimeGetCurrent() - roundStartedAt) * 1000)
        print("PLAYER_DBG [Update] round end checked=\(checkedCount) updated=\(updatedCount) "
              + "failed=\(failedCount) aborted=\(aborted) ms=\(elapsed)")
        if updatedCount > 0 || failedCount > 0 {
            NotificationCenter.default.post(name: .dramaUpdatesDidChange, object: nil)
        }
    }

    // MARK: 环境判定

    /// 样张模式（模拟器定帧截图）必须零网络：否则样张内容会随站点返回漂移
    private var isDeterministicPreview: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-dramaPreview") || args.contains("-playerPreview")
    }

    /// 连接层失败（离线 / DNS / 超时 / 网络被掐）：连续两次就中止整轮
    private static func isConnectivityFailure(_ error: Error) -> Bool {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { return false }
        return [NSURLErrorNotConnectedToInternet,
                NSURLErrorTimedOut,
                NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost,
                NSURLErrorNetworkConnectionLost,
                NSURLErrorDNSLookupFailed,
                NSURLErrorSecureConnectionFailed].contains(ns.code)
    }
}
