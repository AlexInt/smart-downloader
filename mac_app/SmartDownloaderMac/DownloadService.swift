import Foundation
import SwiftDownloadCore

/// Mac 下载桥：iOS 抽出的跨平台 Swift 核心 `SwiftDownloadCore`。
///
/// 状态口径仍与旧 Python 桥一致（`["state": "downloading"|... ]` 字典），
/// BrowserWebView / sniffer.js 一行不用改。进度回写切主线程。
/// 下载走 SDDownloadQueue（全局 4 集并行、切片预算 12）；完成后后台导出单文件 MP4。
final class DownloadService {
    var onStatus: (([String: Any]) -> Void)?

    private let queue = SDDownloadQueue(fetcher: SDURLSessionFetcher())
    private let lock = NSLock()
    private var current: [String: Any] = ["state": "idle", "current": 0, "total": 0,
                                          "message": "", "output": ""]
    private var titles: [String: String] = [:]   // id -> title（MP4 命名）
    private var activeIDs: Set<String> = []      // 排队 + 飞行中的任务 id（取消用）
    private var lastOutput: String = ""

    init() {
        queue.onStatus { [weak self] id, snap in
            self?.trackActive(id: id, snapshot: snap)
            self?.handle(id: id, snapshot: snap)
        }
    }

    private func trackActive(id: String, snapshot: SDTaskSnapshot) {
        lock.lock()
        if snapshot.state.isFinished { activeIDs.remove(id) } else { activeIDs.insert(id) }
        lock.unlock()
    }

    @discardableResult
    func start(url: String, title: String) -> Bool {
        guard !url.isEmpty else { return false }
        let task = SDDownloadTask(url: url, title: title)
        let ids = queue.enqueue([task])
        guard let id = ids.first else { return false }
        lock.lock(); titles[id] = title; lock.unlock()
        print("MAC_DBG [Download] enqueue url=\(url) title=\(title) id=\(id)")
        return true
    }

    /// 批量入队（剧集页批量下载用；当前仅嗅探单条，预留）
    @discardableResult
    func enqueue(_ items: [(url: String, title: String)]) -> Int {
        let tasks = items.map { SDDownloadTask(url: $0.url, title: $0.title) }
        let ids = queue.enqueue(tasks)
        lock.lock()
        for (index, id) in ids.enumerated() { titles[id] = items[index].title }
        lock.unlock()
        return ids.count
    }

    func status() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    private func handle(id: String, snapshot: SDTaskSnapshot) {
        switch snapshot.state {
        case .downloading:
            publish(["state": "downloading", "current": snapshot.current, "total": snapshot.total,
                     "message": "", "output": lastOutput], finished: false)
        case .done:
            let playlist = snapshot.outputURL?.path ?? ""
            lastOutput = playlist
            publish(["state": "done", "current": snapshot.current, "total": snapshot.total,
                     "message": "", "output": playlist], finished: true)
            lock.lock(); let title = titles[id] ?? "download"; lock.unlock()
            exportMP4(playlist: snapshot.outputURL, title: title,
                      current: snapshot.current, total: snapshot.total)
        case .failed(let message):
            publish(["state": "error", "current": 0, "total": 0,
                     "message": message, "output": ""], finished: true)
        default:
            return
        }
    }

    /// 后台把本地 HLS 导出为单文件 MP4；失败仅记日志，保留 HLS 产物与成功态。
    private func exportMP4(playlist: URL?, title: String, current: Int, total: Int) {
        guard let playlist else { return }
        DispatchQueue.global(qos: .utility).async {
            do {
                let mp4 = try SDMP4Exporter.export(playlist: playlist, preferredName: title)
                print("MAC_DBG [Download] MP4 导出完成 \(mp4.path)")
                self.publish(["state": "done", "current": current, "total": total,
                              "message": "", "output": mp4.path], finished: true)
            } catch {
                print("MAC_DBG [Download] MP4 导出失败（HLS 仍可用）: \(error.localizedDescription)")
            }
        }
    }

    private func publish(_ next: [String: Any], finished: Bool) {
        lock.lock()
        current = next
        lock.unlock()
        DispatchQueue.main.async { self.onStatus?(next) }
    }

    /// 取消当前活跃任务（sniffer 浮层「取消」按钮；B4）
    func cancelActive() {
        lock.lock()
        let active = activeIDs
        lock.unlock()
        for id in active { queue.cancel(id: id) }
        print("MAC_DBG [Download] cancel requested active=\(active.count)")
    }

    /// 保留旧接口名以防外部调用。
    func cancel(id: String) { queue.cancel(id: id) }
}
