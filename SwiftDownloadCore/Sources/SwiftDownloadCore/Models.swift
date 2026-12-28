import Foundation

// MARK: - 下载领域模型（跨平台纯数据，无 Combine / UIKit / WebKit）
//
// 与 iOS Shared/DownloadModels.swift 口径一致：状态、错误、任务快照。
// 跨平台核心只暴露闭包回调，不绑定任何 UI 框架。

/// 单任务状态快照（值类型，UI 层自己决定如何绑定）
public struct SDTaskSnapshot: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case waiting
        case parsing
        case downloading
        case saving
        case done(output: String)
        case failed(message: String)

        public var isFinished: Bool {
            switch self {
            case .done, .failed: return true
            default: return false
            }
        }
    }

    public var state: State
    public var current: Int
    public var total: Int
    public var message: String
    public var outputURL: URL?
    public var isHLSFolder: Bool

    public init(state: State = .waiting, current: Int = 0, total: Int = 0,
                message: String = "", outputURL: URL? = nil, isHLSFolder: Bool = false) {
        self.state = state
        self.current = current
        self.total = total
        self.message = message
        self.outputURL = outputURL
        self.isHLSFolder = isHLSFolder
    }
}

public enum SDDownloadError: LocalizedError, Equatable, Sendable {
    case badStatus(Int)
    case notMediaPlaylist
    case emptySegments
    case missingKey
    case decryptFailed(Int32)
    case shortSegment(expected: Int, got: Int)
    case cancelled
    case network(String)
    case invalidURL
    case invalidOutputPath

    public var errorDescription: String? {
        switch self {
        case .cancelled: return "已手动取消"
        case .badStatus(let code): return "HTTP 状态码 \(code)"
        case .notMediaPlaylist: return "不是有效的 m3u8 媒体播放列表"
        case .emptySegments: return "播放列表中没有切片"
        case .missingKey: return "解密密钥下载失败"
        case .decryptFailed(let status): return "AES 解密失败 (CCCrypt=\(status))"
        case .shortSegment(let expected, let got):
            return "切片下载不完整 (期望 \(expected) 字节, 实得 \(got))"
        case .network(let detail): return "网络错误：\(detail)"
        case .invalidURL: return "无效的 URL"
        case .invalidOutputPath: return "文件名称或保存目录不有效"
        }
    }
}

/// 下载任务入参：地址 + 标题 + 可选剧名/集号（选集下载时由调用方在出生点钉住）
public struct SDDownloadTask: Sendable {
    public let url: String
    public let title: String
    public let seriesName: String?
    public let episodeSort: Int?

    public init(url: String, title: String, seriesName: String? = nil, episodeSort: Int? = nil) {
        self.url = url
        self.title = title
        self.seriesName = seriesName
        self.episodeSort = episodeSort
    }
}
