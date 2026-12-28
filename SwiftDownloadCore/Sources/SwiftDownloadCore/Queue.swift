import Foundation

// MARK: - 多任务下载队列（B3）
//
// 与 iOS SeriesDownloadCoordinator 同口径：全 App 同时下载的**集数**上限 4，
// 多个入口共用名额；每集内部仍 6 并发切片，全局切片预算 12（见 SDDownloadEngine.globalSliceBudget）。
// 与 iOS 不同点：Mac 暂无站点 API（C2 未做），入队即带直链，不需要「取新鲜直链」回调。
//
// 线程约定：所有可变状态只在 lock 内读写；engine.run 与回调都在锁外调用，避免死锁。
// 状态回写走闭包（任意线程），宿主自行切主线程。

public final class SDDownloadQueue: @unchecked Sendable {
    /// 全 App 同时下载的集数上限（不是每个入口各算一份）
    public static let maxConcurrentTasks = 4

    private struct QueuedItem {
        let id: String
        let task: SDDownloadTask
        let resolve: (() throws -> SDDownloadTask)?
    }

    private let engine: SDDownloadEngine
    private let lock = NSLock()
    private var pending: [QueuedItem] = []
    private var runningCount = 0
    private var snapshots: [String: SDTaskSnapshot] = [:]
    private var recent: [String] = []
    public static let terminalHistoryLimit = 512
    private var activeURLs: Set<String> = []   // 排队 + 飞行中的 url，用于去重；终态移除
    private var runningURLs: [String: String] = [:]   // id -> url（飞行中，终态从 activeURLs 移除）
    private var statusHandler: ((String, SDTaskSnapshot) -> Void)?

    public init(fetcher: any SDFetching, layout: SDDownloadLayout = .macFlat) {
        self.engine = SDDownloadEngine(fetcher: fetcher, layout: layout)
    }

    /// 注册状态回调（id = 任务 id）。任意线程回调，宿主切主线程。
    public func onStatus(_ handler: @escaping (String, SDTaskSnapshot) -> Void) {
        lock.lock(); statusHandler = handler; lock.unlock()
    }

    /// 入队一批任务（按传入顺序排队），返回各任务 id。已在飞行/排队的同 url 任务会被跳过。
    @discardableResult
    public func enqueue(_ tasks: [SDDownloadTask]) -> [String] {
        enqueueItems(tasks.map { ($0, nil) })
    }

    /// Reserve the queue slot before requesting a short-lived episode URL. Cancellation/identity apply from creation.
    public func enqueueResolving(_ placeholder: SDDownloadTask, resolve: @escaping () throws -> SDDownloadTask) -> String? {
        enqueueItems([(placeholder, resolve)]).first
    }

    private func enqueueItems(_ entries: [(SDDownloadTask, (() throws -> SDDownloadTask)?)]) -> [String] {
        lock.lock()
        var ids: [String] = []
        for (task, resolve) in entries where !activeURLs.contains(task.url) {
            let id = UUID().uuidString
            engine.setCancelled(id, false)
            pending.append(QueuedItem(id: id, task: task, resolve: resolve))
            snapshots[id] = SDTaskSnapshot(state: .waiting)
            activeURLs.insert(task.url)
            ids.append(id)
        }
        lock.unlock()
        pump()
        return ids
    }

    public func status(id: String) -> SDTaskSnapshot? {
        lock.lock(); defer { lock.unlock() }
        return snapshots[id]
    }

    /// 最近一次有状态变化的任务（供单任务 UI 显示；完整列表由 B5 承担）
    public func latestSnapshot() -> SDTaskSnapshot? {
        lock.lock(); defer { lock.unlock() }
        return snapshots.values.first { if case .waiting = $0.state { return false } else { return true } }
    }

    public func cancel(id: String) {
        lock.lock()
        if let index = pending.firstIndex(where: { $0.id == id }) {
            let item = pending.remove(at: index)
            activeURLs.remove(item.task.url)
            let snapshot = SDTaskSnapshot(state: .failed(message: "已手动取消"))
            snapshots[id] = snapshot
            retainFinishedLocked(id)
            engine.forgetTask(id)
            let handler = statusHandler
            lock.unlock()
            handler?(id, snapshot)
        } else if runningURLs[id] != nil {
            // pump 取出任务后不再重置取消标记，防止刚取消的任务继续下载。
            engine.setCancelled(id, true)
            lock.unlock()
        } else { lock.unlock() }
    }

    private func retainFinishedLocked(_ id: String) {
        recent.append(id)
        if recent.count > Self.terminalHistoryLimit { snapshots.removeValue(forKey: recent.removeFirst()) }
    }

    public func runningTotal() -> Int {
        lock.lock(); defer { lock.unlock() }
        return runningCount
    }

    /// 从队列取任务填满并行名额。挑任务和启动分开：启动必须在锁外，避免持锁跑管线。
    private func pump() {
        lock.lock()
        var toStart: [QueuedItem] = []
        while runningCount < Self.maxConcurrentTasks, !pending.isEmpty {
            let item = pending.removeFirst()
            toStart.append(item)
            runningURLs[item.id] = item.task.url
            runningCount += 1
        }
        lock.unlock()

        for item in toStart {
            if let resolve = item.resolve {
                DispatchQueue.global(qos: .utility).async { [weak self] in
                    guard let self else { return }
                    do {
                        guard !self.engine.taskIsCancelled(item.id) else { throw SDDownloadError.cancelled }
                        self.handle(item.id, SDTaskSnapshot(state: .parsing))
                        let task = try resolve()
                        guard !self.engine.taskIsCancelled(item.id) else { throw SDDownloadError.cancelled }
                        self.run(item.id, task: task)
                    } catch {
                        let message = self.engine.taskIsCancelled(item.id) ? "已手动取消" : error.localizedDescription
                        self.handle(item.id, SDTaskSnapshot(state: .failed(message: message)))
                        self.finishOne(item.id)
                    }
                }
            } else { run(item.id, task: item.task) }
            print("MAC_DBG [Queue] start id=\(item.id) title=\(item.task.title) global=\(runningTotal())/\(Self.maxConcurrentTasks)")
        }
    }

    private func run(_ id: String, task: SDDownloadTask) {
        engine.run(task: task, taskID: id, onStatus: { [weak self] snap in self?.handle(id, snap) },
                   completion: { [weak self] in self?.finishOne(id) })
    }

    private func handle(_ id: String, _ snap: SDTaskSnapshot) {
        lock.lock()
        snapshots[id] = snap
        if snap.state.isFinished {
            retainFinishedLocked(id)
            // 终态：从去重表移除（与 iOS「已结束任务可重试」同口径）
            if let url = runningURLs.removeValue(forKey: id) {
                activeURLs.remove(url)
            }
        }
        let handler = statusHandler
        lock.unlock()
        handler?(id, snap)
    }

    private func finishOne(_ id: String) {
        engine.forgetTask(id)
        lock.lock()
        runningCount = max(0, runningCount - 1)
        let hasPending = !pending.isEmpty
        let remaining = runningCount
        lock.unlock()
        print("MAC_DBG [Queue] finish id=\(id) global=\(remaining)/\(Self.maxConcurrentTasks)")
        if hasPending { pump() }
    }
}
