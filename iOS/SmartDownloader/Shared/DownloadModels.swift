import Foundation

// MARK: - 下载领域模型（跨域共享的纯数据）
//
// 从 Downloader.swift 抽出：TaskState / DownloadError 被下载页、剧集页、浏览页多处引用，
// 不该住在 1029 行的下载核心里。本文件无 IO、不 import SwiftUI；
// TaskState.isFinished 只是纯派生计算属性，不算行为。

enum TaskState: Equatable {
    case waiting
    case parsing
    case downloading
    case saving
    case done
    case failed(String)
}

extension TaskState {
    /// 已结束（成功/失败）的任务不再算「活跃下载」，允许同 URL 主动重试
    var isFinished: Bool {
        switch self {
        case .done, .failed: return true
        default: return false
        }
    }
}

/// 单集下载态的**唯一**派生：磁盘账本（available）优先，其次最新任务的状态/进度。
/// 剧集页、选集面板、全屏抽屉都问这里；不要再各写一个 switch（曾有两份逐字复制、
/// 连魔法数 0.03/0.99 都相同，`done` 的来源却不同 —— 同一集可能一页闭环、一页未下载）。
enum EpisodePhaseResolver {
    static func phase(available: Bool,
                      taskState: TaskState?,
                      current: Int = 0,
                      total: Int = 0) -> EpisodeDownloadPhase {
        if available { return .done }
        guard let taskState else { return .idle }
        switch taskState {
        case .done:
            return .done
        case .failed(let message):
            return .failed(message)
        case .waiting:
            return .queued
        case .parsing, .saving:
            return .active(0.03)   // 解析/保存阶段还没切片进度，给一点可见起点
        case .downloading:
            let ratio = total > 0 ? Double(current) / Double(total) : 0.03
            return .active(min(max(ratio, 0.03), 0.99))
        }
    }
}

enum DownloadError: LocalizedError {
    case badStatus(Int)
    case notMediaPlaylist
    case emptySegments
    case missingKey
    case decryptFailed(Int32)
    case shortSegment(Int, Int)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .cancelled: return "已手动删除"
        case .badStatus(let code): return "HTTP 状态码 \(code)"
        case .notMediaPlaylist: return "不是有效的 m3u8 媒体播放列表"
        case .emptySegments: return "播放列表中没有切片"
        case .missingKey: return "解密密钥下载失败"
        case .decryptFailed(let status): return "AES 解密失败 (CCCrypt=\(status))"
        case .shortSegment(let expected, let got): return "切片下载不完整 (期望 \(expected) 字节, 实得 \(got))"
        }
    }
}
