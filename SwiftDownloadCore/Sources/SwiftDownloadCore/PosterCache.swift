import Foundation
import CryptoKit

// MARK: - 海报缓存与标题归一化（iOS / Mac 共用）
//
// 两侧原本各有一份「按 site#dramaID 的 SHA256 命名 + 15 天有效期」的封面缓存
// （iOS `DramaCoverCache`、Mac `MacCoverCache`），以及各一份「卡片文字 → 接口剧名」
// 的归一化规则——同一类错配 bug 因此在两个平台上各修过一次（iOS 2026-11-15、
// Mac 2026-12-12）。这里把**键控、有效期、落盘、占用统计**和**剧名归一化**收成一份，
// 各平台只注入自己的根目录与扩展名（Mac 用 Application Support，iOS 用 Caches）。

/// 海报文件缓存：键 = `site#dramaID` 的 SHA256，有效期 15 天。
public enum SDPosterCache {
    /// 缓存有效期（用户拍板语义：过期即重新收割）
    public static let maxAge: TimeInterval = 15 * 24 * 3600

    /// 一个平台的缓存配置：根目录 + 文件扩展名（决定 `NSImage`/`UIImage` 能不能直接读）
    public struct Config: Sendable {
        public let root: URL
        public let fileExtension: String
        public init(root: URL, fileExtension: String) {
            self.root = root
            self.fileExtension = fileExtension
        }
    }

    /// 根目录（不存在就建）
    public static func directory(_ config: Config) -> URL {
        try? FileManager.default.createDirectory(at: config.root, withIntermediateDirectories: true)
        return config.root
    }

    /// 稳定文件名：基础上站址 + 剧号，站点换图床地址也能命中同一张图
    public static func fileName(site: String, dramaID: String, config: Config) -> String {
        let digest = SHA256.hash(data: Data("\(site)#\(dramaID)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + "." + config.fileExtension
    }

    public static func fileURL(site: String, dramaID: String, config: Config) -> URL {
        directory(config).appendingPathComponent(fileName(site: site, dramaID: dramaID, config: config))
    }

    /// 有效期内的本地海报；过期文件顺手删掉（下次重新收割）
    public static func validURL(site: String, dramaID: String, config: Config) -> URL? {
        let url = fileURL(site: site, dramaID: dramaID, config: config)
        guard let attr = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attr[.modificationDate] as? Date else { return nil }
        if Date().timeIntervalSince(modified) > maxAge {
            try? FileManager.default.removeItem(at: url)
            print("MAC_DBG [Cover] 缓存过期删除 id=\(dramaID) \(url.lastPathComponent)")
            return nil
        }
        return url
    }

    /// 写入（默认覆盖：站点换图后一次收割就能纠正）
    @discardableResult
    public static func store(_ data: Data, site: String, dramaID: String,
                             config: Config, overwrite: Bool = true) -> URL? {
        let url = fileURL(site: site, dramaID: dramaID, config: config)
        if !overwrite, FileManager.default.fileExists(atPath: url.path) { return url }
        do {
            try data.write(to: url, options: .atomic)
            print("MAC_DBG [Cover] STORED id=\(dramaID) bytes=\(data.count) → \(url.lastPathComponent)")
            return url
        } catch {
            print("MAC_DBG [Cover] STORE FAIL id=\(dramaID) error=\(error.localizedDescription)")
            return nil
        }
    }

    public static func modifiedAt(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// 当前占用（张数 + 字节）
    public static func usage(_ config: Config) -> (count: Int, bytes: Int64) {
        let suffix = "." + config.fileExtension
        let files = (try? FileManager.default.contentsOfDirectory(
            at: config.root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var count = 0
        var bytes: Int64 = 0
        for file in files where file.lastPathComponent.hasSuffix(suffix) {
            count += 1
            bytes += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return (count, bytes)
    }

    /// 清空（只删本缓存的文件，不动目录里的其他东西）
    @discardableResult
    public static func clearAll(_ config: Config) -> (count: Int, bytes: Int64) {
        let before = usage(config)
        let suffix = "." + config.fileExtension
        let files = (try? FileManager.default.contentsOfDirectory(at: config.root,
                                                                  includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasSuffix(suffix) {
            try? FileManager.default.removeItem(at: file)
        }
        print("MAC_DBG [Cover] 清空缓存 count=\(before.count) bytes=\(before.bytes)")
        return before
    }
}

/// 剧名归一化 + 卡片文字 ↔ 剧名配对口径（两个平台的推荐/封面绑定共用）。
///
/// 站点同一部剧在两处的写法常有差异（全/半角标点、空格、大小写），
/// 归一化规则一旦各写一份就会漂移——iOS 2026-11-15 与 Mac 2026-12-12 的
/// 「封面/卡片与点开的剧不一致」都是这条规则上的坑。
public enum SDTitleMatch {
    private static let dropped: Set<Unicode.Scalar> = [
        " ", "\n", "\t", "\r", "·", ":", "：", ";", "；", ",", "，", "。", "、",
        "!", "！", "?", "？", "(", "（", ")", "）", "[", "【", "]", "】",
        "《", "》", "<", ">", "\"", "'", "“", "”", "‘", "’", "/", "-", "—", "_", "+", "…",
    ]

    /// 去空白/标点、小写化（「荒岛求生：离队赢家」=「荒岛求生 离队赢家」）
    public static func normalize(_ raw: String?) -> String {
        guard let raw else { return "" }
        return String(String.UnicodeScalarView(raw.unicodeScalars.filter { !dropped.contains($0) })).lowercased()
    }

    /// 在候选里找与目标剧名对应的一下标：长名优先、命中即用、已用过的跳过。
    /// - Parameters:
    ///   - titles: 候选（卡片文字）列表
    ///   - wanted: 目标剧名（接口权威名）
    ///   - used: 已占用的候选下标
    public static func firstMatch(candidates titles: [String], wanted: String,
                                  used: Set<Int> = []) -> Int? {
        let key = normalize(wanted)
        guard key.count >= 2 else { return nil }
        return titles.indices.first { !used.contains($0) && normalize(titles[$0]).contains(key) }
    }
}
