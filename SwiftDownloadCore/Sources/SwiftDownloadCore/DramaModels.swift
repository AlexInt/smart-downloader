import Foundation

// MARK: - 剧集域纯数据（C1，与 iOS Shared/DramaModels.swift 同口径的子集）

/// 一条可播放资源的「行为数据归属」。能对上服务端集 id 就走主表，
/// 否则退化为相对下载根目录的资源路径（散装 HLS / 普通文件）。
public enum SDMediaIdentity: Hashable, Sendable {
    case episode(site: String, dramaID: String, episodeID: Int)
    case localPath(String)

    public var label: String {
        switch self {
        case .episode(let site, let dramaID, let episodeID):
            return "ep@\(site)#\(dramaID)/\(episodeID)"
        case .localPath(let path):
            return "local\(path)"
        }
    }
}

/// 剧集缓存中的一集。`playable` 来自下载接口，`canPlay` 来自详情接口。
public struct SDCachedEpisode: Equatable, Sendable {
    public let id: Int
    public let sort: Int
    public let playable: Bool
    public var canPlay: Bool?
    public var downloaded: Bool
    public var folder: String?
    /// 接口 `is_new`：站点标记的新集（剧集页选集格的金/品红「新」角标用它）
    public var isNew: Bool

    public init(id: Int, sort: Int, playable: Bool, canPlay: Bool? = nil,
                downloaded: Bool = false, folder: String? = nil, isNew: Bool = false) {
        self.id = id
        self.sort = sort
        self.playable = playable
        self.canPlay = canPlay
        self.downloaded = downloaded
        self.folder = folder
        self.isNew = isNew
    }
}

/// 剧集缓存行：基础字段 + 接口整包 JSON（详情响应不挑字段，原样存 apiDetail）。
public struct SDCachedDrama: Equatable, Sendable {
    public var name: String?
    public var updateStatus: String?
    public var cover: String?
    public var intro: String?
    public var tags: String?
    public var episodeCount: Int?
    public var apiDetail: String?
    public var detailFetchedAt: String?
    public var fetchedAt: String?
    public var pageMeta: String?
    public var episodes: [SDCachedEpisode]

    public init(name: String? = nil, updateStatus: String? = nil, cover: String? = nil,
                intro: String? = nil, tags: String? = nil, episodeCount: Int? = nil,
                apiDetail: String? = nil, detailFetchedAt: String? = nil,
                fetchedAt: String? = nil, pageMeta: String? = nil,
                episodes: [SDCachedEpisode] = []) {
        self.name = name
        self.updateStatus = updateStatus
        self.cover = cover
        self.intro = intro
        self.tags = tags
        self.episodeCount = episodeCount
        self.apiDetail = apiDetail
        self.detailFetchedAt = detailFetchedAt
        self.fetchedAt = fetchedAt
        self.pageMeta = pageMeta
        self.episodes = episodes
    }
}

/// 一集的行为数据快照（点赞 / 收藏 / 续播进度）。
public struct SDActions: Equatable, Sendable {
    public var liked = false
    public var saved = false
    public var positionSeconds = 0.0
    public var positionTotal = 0.0

    public init(liked: Bool = false, saved: Bool = false,
                positionSeconds: Double = 0, positionTotal: Double = 0) {
        self.liked = liked
        self.saved = saved
        self.positionSeconds = positionSeconds
        self.positionTotal = positionTotal
    }
}

/// 剧级收藏/更新状态。hasUpdate 现算，绝不落列。
public struct SDUpdateState: Equatable, Sendable {
    public let baselineSort: Int
    public let latestSort: Int?

    public var hasUpdate: Bool { (latestSort ?? 0) > baselineSort }

    public init(baselineSort: Int, latestSort: Int?) {
        self.baselineSort = baselineSort
        self.latestSort = latestSort
    }
}

/// 本机剧身份：集号 → 服务端集 id 的映射，用于行为数据归属。
public struct SDSeriesIdentity: Sendable {
    public let site: String
    public let dramaID: String
    public let episodeIDsBySort: [Int: Int]

    public init(site: String, dramaID: String, episodeIDsBySort: [Int: Int]) {
        self.site = site
        self.dramaID = dramaID
        self.episodeIDsBySort = episodeIDsBySort
    }
}

/// 站点剧集页 URL 解析结果（纯数据，站点地址来自输入 URL）。
public struct SDDramaTarget: Equatable, Sendable {
    public let site: String
    public let dramaID: String
    public let episodeNumber: Int

    public init(site: String, dramaID: String, episodeNumber: Int) {
        self.site = site
        self.dramaID = dramaID
        self.episodeNumber = episodeNumber
    }

    /// 形如 `https://<站点>/drama/{video|detail}/<ID>[/ep-N]/`。
    public static func parse(_ raw: String) -> SDDramaTarget? {
        guard let components = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "drama",
              parts[1] == "video" || parts[1] == "detail",
              Int(parts[2]) != nil else { return nil }
        var site = "\(scheme)://\(host)"
        if let port = components.port { site += ":\(port)" }
        var episodeNumber = 1
        if parts.count >= 4, parts[3].hasPrefix("ep-"), let number = Int(parts[3].dropFirst(3)) {
            episodeNumber = number
        }
        return SDDramaTarget(site: site, dramaID: parts[2], episodeNumber: episodeNumber)
    }
}

/// C2 接口失败的统一错误，必须把响应证据爆出来（AGENTS 第 21 条）。
public enum SDDramaAPIError: LocalizedError, Equatable, Sendable {
    case configMissing
    case badRequest
    case badResponse
    case emptyEpisodes
    case apiError(String)
    case episodeMissing
    case noVideoURL
    case decryptFailed
    case badBody(status: Int, contentType: String?, bytes: Int, snippet: String)

    public var errorDescription: String? {
        switch self {
        case .configMissing: return "站点配置缺失（未找到 video_auto.py）"
        case .badRequest: return "接口地址无效"
        case .badResponse: return "接口响应缺少字段"
        case .emptyEpisodes: return "接口返回的剧集列表为空，已保留本地数据"
        case .apiError(let snippet): return "接口错误: \(snippet)"
        case .episodeMissing: return "接口未返回该集信息"
        case .noVideoURL: return "接口未返回播放地址"
        case .decryptFailed: return "响应解密失败"
        case .badBody(let status, let contentType, _, _):
            return "站点返回的不是接口数据（HTTP \(status)，\(contentType ?? "无 Content-Type")）"
        }
    }

    public var diagnostic: String {
        switch self {
        case .badBody(let status, let contentType, let bytes, let snippet):
            return [
                "HTTP 状态：\(status)",
                "Content-Type：\(contentType ?? "无")",
                "响应长度：\(bytes) 字节",
                "响应片段：\(snippet)",
            ].joined(separator: "\n")
        case .apiError(let snippet):
            return "接口返回：\(snippet)"
        default:
            return errorDescription ?? ""
        }
    }
}

/// 站点接口返回的一集（未包含时效直链，直链必须下载前现取）。
public struct SDAPIErrorEpisode: Equatable, Sendable {
    public let id: Int
    public let sort: Int
    public let playable: Bool
    public let isNew: Bool
    public let title: String?

    public init(id: Int, sort: Int, playable: Bool, isNew: Bool = false, title: String? = nil) {
        self.id = id
        self.sort = sort
        self.playable = playable
        self.isNew = isNew
        self.title = title
    }
}

/// 站点保留集元数据（C2 提升列，整包原文仍存 api_detail）。
public struct SDDetailEpisode: Equatable, Sendable {
    public let id: Int
    public let sort: Int
    public let title: String?
    public let duration: Int?
    public let resolution: String?
    public let isNew: Bool
    public let accessState: String?
    public let canPlay: Bool?
    public let contentType: String?
    public let isTrial: Bool

    public init(id: Int, sort: Int, title: String?, duration: Int?, resolution: String?,
                isNew: Bool, accessState: String?, canPlay: Bool?, contentType: String?, isTrial: Bool) {
        self.id = id
        self.sort = sort
        self.title = title
        self.duration = duration
        self.resolution = resolution
        self.isNew = isNew
        self.accessState = accessState
        self.canPlay = canPlay
        self.contentType = contentType
        self.isTrial = isTrial
    }
}

public struct SDRecommendation: Equatable, Sendable {
    public let videoID: Int?
    public let title: String?
    public let cover: String?
    public let tags: String?
    public let playCount: Int?
    public let playCountText: String?
    public let serializeStatusText: String?
    public let contentAccessType: String?

    public init(videoID: Int?, title: String?, cover: String?, tags: String?,
                playCount: Int?, playCountText: String?, serializeStatusText: String?,
                contentAccessType: String?) {
        self.videoID = videoID
        self.title = title
        self.cover = cover
        self.tags = tags
        self.playCount = playCount
        self.playCountText = playCountText
        self.serializeStatusText = serializeStatusText
        self.contentAccessType = contentAccessType
    }
}

/// C2 拉取到的剧集信息（与 iOS DramaInfo 同口径）。
public struct SDAPIDramaInfo: Equatable, Sendable {
    public let site: String
    public let dramaID: String
    public let name: String
    public let updateStatus: String?
    public let episodes: [SDAPIErrorEpisode]
    /// 解密后的完整响应 JSON 原文（整包落库用，不丢字段）
    public let rawJSON: String
    /// 接口元数据（iOS 不落库、由页面自己合并时要用；Mac 落库后也会拿到）
    public let cover: String?
    public let intro: String?
    public let tags: String?
    public let episodeCount: Int?

    public init(site: String, dramaID: String, name: String, updateStatus: String?,
                episodes: [SDAPIErrorEpisode], rawJSON: String,
                cover: String? = nil, intro: String? = nil,
                tags: String? = nil, episodeCount: Int? = nil) {
        self.site = site
        self.dramaID = dramaID
        self.name = name
        self.updateStatus = updateStatus
        self.episodes = episodes
        self.rawJSON = rawJSON
        self.cover = cover
        self.intro = intro
        self.tags = tags
        self.episodeCount = episodeCount
    }
}
