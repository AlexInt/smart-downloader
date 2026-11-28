import Foundation

/// 第一步的下载桥：Swift 壳通过 Process 调现有 Python `M3U8Downloader`。
/// 只负责「找一个能 import requests/m3u8/Crypto 的 Python + 解析 worker 的 JSON 事件」，
/// 不重写下载逻辑。后续共享 Swift 核心落地后可整体替换本类，BrowserView 不用改。
final class DownloadService {
    private let lock = NSLock()
    private var process: Process?
    private var starting = false
    private var current: [String: Any] = [
        "state": "idle", "current": 0, "total": 0, "message": "", "output": ""
    ]
    var onStatus: (([String: Any]) -> Void)?

    func start(url: String, title: String) -> Bool {
        lock.lock()
        guard process == nil, !starting, !url.isEmpty else {
            lock.unlock()
            return false
        }
        starting = true
        // 不能在持锁时调用 set()：set 自己也会拿同一把 NSLock（旧版会死锁）
        current = ["state": "downloading", "current": 0, "total": 0, "message": "", "output": ""]
        let snapshot = current
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.onStatus?(snapshot) }

        resolvePython { [weak self] python in
            guard let self else { return }
            guard let python else {
                self.finishError("找不到带 requests/m3u8/Crypto 的 Python。可设置环境变量 SMARTDOWNLOADER_PYTHON 指向可用解释器。")
                return
            }
            self.launchWorker(python: python, url: url, title: title)
        }
        return true
    }

    func status() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    // MARK: - Python 解析

    private func resolvePython(completion: @escaping (URL?) -> Void) {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let configured = ProcessInfo.processInfo.environment["SMARTDOWNLOADER_PYTHON"] {
            candidates.append(URL(fileURLWithPath: configured))
        }
        let home = fm.homeDirectoryForCurrentUser
        candidates += [
            home.appendingPathComponent(".local/bin/python3"),
            URL(fileURLWithPath: "/opt/homebrew/bin/python3"),
            URL(fileURLWithPath: "/usr/local/bin/python3"),
            home.appendingPathComponent("miniforge3/bin/python3"),
            URL(fileURLWithPath: "/usr/bin/python3"),
        ]
        tryNext(candidates, completion: completion)
    }

    private func tryNext(_ candidates: [URL], completion: @escaping (URL?) -> Void) {
        guard let candidate = candidates.first else {
            completion(nil)
            return
        }
        guard FileManager.default.isExecutableFile(atPath: candidate.path) else {
            tryNext(Array(candidates.dropFirst()), completion: completion)
            return
        }
        let probe = Process()
        probe.executableURL = candidate
        probe.arguments = ["-c", "import requests, m3u8, Crypto"]
        probe.standardOutput = Pipe()
        probe.standardError = Pipe()
        probe.terminationHandler = { task in
            if task.terminationStatus == 0 {
                completion(candidate)
            } else {
                self.tryNext(Array(candidates.dropFirst()), completion: completion)
            }
        }
        do {
            try probe.run()
        } catch {
            self.tryNext(Array(candidates.dropFirst()), completion: completion)
        }
    }

    // MARK: - Worker

    private func launchWorker(python: URL, url: String, title: String) {
        let worker = Bundle.main.resourceURL?.appendingPathComponent("download_worker.py")
            ?? URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("download_worker.py")
        guard FileManager.default.fileExists(atPath: worker.path) else {
            finishError("缺少 download_worker.py（\(worker.path)）")
            return
        }

        let task = Process()
        task.executableURL = python
        task.arguments = [worker.path, url, title]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe          // 合并 stderr；只解析 JSON 行，其余作为诊断尾部保留

        lock.lock()
        process = task
        starting = false
        lock.unlock()

        let ioLock = NSLock()
        var buffer = Data()
        var diagnostic = ""
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            ioLock.lock()
            buffer.append(data)
            var lines: [String] = []
            while let range = buffer.firstRange(of: Data("\n".utf8)) {
                lines.append(String(data: buffer.subdata(in: buffer.startIndex..<range.lowerBound), encoding: .utf8) ?? "")
                buffer.removeSubrange(buffer.startIndex...range.upperBound - 1)
            }
            if lines.isEmpty {
                let text = String(data: data, encoding: .utf8) ?? ""
                diagnostic = String((diagnostic + text).suffix(1200))
            }
            ioLock.unlock()
            for line in lines { self.consume(line: line) }
        }

        task.terminationHandler = { [weak self] finished in
            self?.workerTerminated(finished, diagnostic: diagnostic)
        }
        do {
            try task.run()
            print("MAC_DBG [Download] worker start python=\(python.lastPathComponent) url=\(url)")
        } catch {
            finishError(error.localizedDescription)
        }
    }

    private func consume(line: String) {
        guard let data = line.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = event["event"] as? String else { return }
        switch kind {
        case "progress":
            set([
                "state": "downloading",
                "current": event["current"] ?? 0,
                "total": event["total"] ?? 0,
                "message": "",
                "output": ""
            ])
        case "done":
            finish([
                "state": "done",
                "current": 0,
                "total": 0,
                "message": "",
                "output": event["output"] ?? ""
            ])
        case "error":
            finishError(event["message"] as? String ?? "下载失败")
        default:
            break
        }
    }

    private func workerTerminated(_ task: Process, diagnostic: String) {
        guard let state = status()["state"] as? String, state != "done", state != "error" else { return }
        if task.terminationStatus == 0 {
            finish(["state": "done", "current": 0, "total": 0, "message": "", "output": ""])
        } else {
            let detail = diagnostic.trimmingCharacters(in: .whitespacesAndNewlines)
            finishError("Python worker 退出 \(task.terminationStatus)" + (detail.isEmpty ? "" : "：\(detail)"))
        }
    }

    private func set(_ next: [String: Any]) {
        lock.lock()
        current = next
        let snapshot = current
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.onStatus?(snapshot) }
    }

    private func finish(_ next: [String: Any]) {
        lock.lock()
        current = next
        process = nil
        starting = false
        lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.onStatus?(next) }
    }

    private func finishError(_ message: String) {
        finish(["state": "error", "current": 0, "total": 0, "message": message, "output": ""])
    }
}
