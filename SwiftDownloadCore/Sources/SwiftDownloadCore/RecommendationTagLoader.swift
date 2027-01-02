import Foundation

/// 当前推荐列表的低优先级标签补查：全进程共享三个工作槽，按站点+剧号合并重叠请求。
/// 状态与缓存读取在串行后台队列，网络在固定并发队列；宿主收到单条结果后自行切回主线程。
public final class SDRecommendationTagLoader {
    public static let shared = SDRecommendationTagLoader()

    public final class Request {
        private let lock = NSLock()
        private var cancelled = false
        public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
        fileprivate var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }

    private struct Key: Hashable {
        let site: String
        let id: Int
    }
    private struct Subscriber {
        let request: Request
        let completion: (Int, String?) -> Void
    }
    private let dbURL: URL?
    private let fetch: (String, Int) -> String?
    private let state = DispatchQueue(label: "sd.recommendation-tags.state", qos: .utility)
    private let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "sd.recommendation-tags.fetch"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 3
        return queue
    }()
    private var pending: [Key: [Subscriber]] = [:]
    private var failedUntil: [Key: Date] = [:]

    init(dbURL: URL? = nil, fetch: @escaping (String, Int) -> String? = { site, id in
        try? SDDramaSession(target: SDDramaTarget(site: site, dramaID: String(id), episodeNumber: 1))
            .fetchRecommendationTags()
    }) {
        self.dbURL = dbURL
        self.fetch = fetch
    }

    /// completion 在后台队列回调；nil 表示暂未取到，空串是接口明确无标签。
    @discardableResult
    public func load(site: String, videoIDs: [Int], completion: @escaping (Int, String?) -> Void) -> Request {
        let request = Request()
        var seen = Set<Int>()
        let ids = videoIDs.filter { $0 > 0 && seen.insert($0).inserted }
        state.async {
            guard !request.isCancelled else { return }
            let cached = SDDramaCache.authoritativeRecommendationTags(site: site, videoIDs: ids, dbURL: self.dbURL)
            let now = Date()
            self.failedUntil = self.failedUntil.filter { $0.value > now }
            for id in ids {
                guard !request.isCancelled else { return }
                let key = Key(site: site, id: id)
                if let value = cached[id] { completion(id, value); continue }
                if self.failedUntil[key] != nil { completion(id, nil); continue }
                let subscriber = Subscriber(request: request, completion: completion)
                if self.pending[key] != nil {
                    self.pending[key, default: []].append(subscriber)
                    continue
                }
                self.pending[key] = [subscriber]
                self.workers.addOperation { self.resolve(key) }
            }
        }
        return request
    }

    /// 后台服务生命周期收尾：等待已入队的工作和结果回调全部退出（不能在回调里调用）。
    func waitUntilIdle() {
        state.sync {}
        workers.waitUntilAllOperationsAreFinished()
        state.sync {}
    }

    private func resolve(_ key: Key) {
        let interested = state.sync {
            guard pending[key]?.contains(where: { !$0.request.isCancelled }) == true else {
                pending.removeValue(forKey: key)
                return false
            }
            return true
        }
        guard interested else { return }
        // 等待工作槽期间可能已经打开详情，重新查本地，避免重复请求。
        var value = SDDramaCache.authoritativeRecommendationTags(site: key.site, videoIDs: [key.id], dbURL: dbURL)[key.id]
        if value == nil, let fetched = fetch(key.site, key.id) {
            let normalized = SDDramaCardMetadata(tags: fetched).tags ?? ""
            if SDDramaCache.saveRecommendationTags(site: key.site, videoID: key.id, tags: normalized, dbURL: dbURL) {
                // 若正常详情请求同时完成，优先使用最新详情标签。
                value = SDDramaCache.authoritativeRecommendationTags(site: key.site, videoIDs: [key.id], dbURL: dbURL)[key.id]
                    ?? normalized
            } else {
                value = normalized
            }
        }
        let result = value
        state.async {
            let subscribers = self.pending.removeValue(forKey: key) ?? []
            if result == nil { self.failedUntil[key] = Date().addingTimeInterval(60) }
            for subscriber in subscribers where !subscriber.request.isCancelled {
                subscriber.completion(key.id, result)
            }
        }
    }
}
