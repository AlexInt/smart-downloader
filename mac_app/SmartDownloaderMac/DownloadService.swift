import Foundation
import SwiftDownloadCore

/// Mac 下载桥：iOS 抽出的跨平台 Swift 核心 `SwiftDownloadCore`。
///
/// 状态口径仍与旧 Python 桥一致（`["state": "downloading"|... ]` 字典），
/// 这样 BrowserWebView / sniffer.js 一行不用改。进度回写切主线程。
/// 下载完成（本地 HLS 落盘）后再后台导出单文件 MP4；导出失败不打断成功态。
final class DownloadService {
    var onStatus: (([String: Any]) -> Void)?

    private let engine = SDDownloadEngine(fetcher: SDURLSessionFetcher())
    private let lock = NSLock()
    private var current: [String: Any] = ["state": "idle", "current": 0, "total": 0,
                                          "message": "", "output": ""]
    private var taskID: String?
    private var isRunning = false
    private var currentTitle = ""

    func start(url: String, title: String) -> Bool {
        lock.lock()
        guard !isRunning, !url.isEmpty else { lock.unlock(); return false }
        isRunning = true
        let id = UUID().uuidString
        taskID = id
        currentTitle = title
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
        switch snapshot.state {
        case .downloading:
            publish(["state": "downloading", "current": snapshot.current, "total": snapshot.total,
                     "message": "", "output": ""], finished: false)
        case .done:
            // HLS 已落盘；先把「下载完成」发出去，再后台导出 MP4，
            // 导出结果通过第二次 done 事件刷新 output（UI 只认 state，不会重复弹提示）。
            publish(["state": "done", "current": snapshot.current, "total": snapshot.total,
                     "message": "", "output": snapshot.outputURL?.path ?? ""], finished: true)
            exportMP4(playlist: snapshot.outputURL, title: currentTitle,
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
