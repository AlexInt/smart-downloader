import Foundation
import SwiftDownloadCore

/// Mac 下载桥：iOS 抽出的跨平台 Swift 核心 `SwiftDownloadCore`。
///
/// 状态口径仍与旧 Python 桥一致（`["state": "downloading"|... ]` 字典），
/// 这样 BrowserWebView / sniffer.js 一行不用改。进度回写切主线程。
final class DownloadService {
    var onStatus: (([String: Any]) -> Void)?

    private let engine = SDDownloadEngine(fetcher: SDURLSessionFetcher())
    private let lock = NSLock()
    private var current: [String: Any] = ["state": "idle", "current": 0, "total": 0,
                                          "message": "", "output": ""]
    private var taskID: String?
    private var isRunning = false

    func start(url: String, title: String) -> Bool {
        lock.lock()
        guard !isRunning, !url.isEmpty else { lock.unlock(); return false }
        isRunning = true
        let id = UUID().uuidString
        taskID = id
        current = ["state": "downloading", "current": 0, "total": 0, "message": "", "output": ""]
        let snapshot = current
        lock.unlock()
        DispatchQueue.main.async { self.onStatus?(snapshot) }

        let task = SDDownloadTask(url: url, title: title)
        engine.setCancelled(id, false)
        engine.run(task: task, taskID: id, onStatus: { [weak self] state in
            self?.apply(state)
        }, completion: { [weak self] in
            self?.engine.setCancelled(id, false)
        })
        print("MAC_DBG [Download] Swift core start url=\(url) title=\(title)")
        return true
    }

    func status() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    private func apply(_ snapshot: SDTaskSnapshot) {
        let next: [String: Any]
        switch snapshot.state {
        case .downloading:
            next = ["state": "downloading", "current": snapshot.current, "total": snapshot.total,
                    "message": "", "output": ""]
        case .done(let output):
            next = ["state": "done", "current": snapshot.current, "total": snapshot.total,
                    "message": "", "output": output]
        case .failed(let message):
            next = ["state": "error", "current": 0, "total": 0, "message": message, "output": ""]
        default:
            return
        }
        publish(next, finished: snapshot.state.isFinished)
    }

    private func publish(_ next: [String: Any], finished: Bool) {
        lock.lock()
        current = next
        if finished {
            isRunning = false
            taskID = nil
        }
        lock.unlock()
        DispatchQueue.main.async { self.onStatus?(next) }
    }

    /// 保留旧接口名以防外部调用；当前无取消按钮，暂不接线。
    func cancel() {
        lock.lock()
        let id = taskID
        lock.unlock()
        if let id { engine.setCancelled(id, true) }
    }
}
