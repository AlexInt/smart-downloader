import AVFoundation
import UIKit
import CoreImage

/// 拖动进度缩略图（2026-11-21 用户要求，对齐咪咕 ProgressFloatView 的「时间 + 缩略图」）。
///
/// 为什么不用 `AVAssetImageGenerator`：本项目片源是本地回环的 **MPEG-TS HLS**，
/// 实测 `AVAssetImageGenerator` 对这类资产直接失败（独立进程里连 asset 都 load 不出来，
/// 错误 "The operation could not be completed"；iOS 模拟器内同样拿不到帧）。
/// 改用「静音的第二只 AVPlayer + AVPlayerItemVideoOutput」：与主播放器同一条解码管线，
/// 暂停状态下 seek 到目标时间取一帧，TS 片源可用。
///
/// 线程约定（GCD）：全部在主线程序列上操作（请求来自拖动回调）；seek 回调后轮询
/// 视频输出最多 ~0.5s 取帧，失败静默返回 nil（UI 只显示时间气泡）。缓存按
/// 「片源 + 1 秒桶」LRU 60 张，缩放到 240×135。
final class ScrubThumbnailService {
    static let shared = ScrubThumbnailService()

    private var player: AVPlayer?
    private var output: AVPlayerItemVideoOutput?
    private var identity: String?
    private var ciContext: CIContext?

    /// 代际令牌：连续拖动时只认最后一次请求的目标（旧 seek 的直接取消）
    private var token = 0
    private var currentKey = ""
    /// 同一时刻可能有两个消费方（竖屏卡片 + 全屏控制层）在等同一张图：按 key 广播
    private var pending: [(key: String, completion: (UIImage?) -> Void)] = []

    private var cache: [String: UIImage] = [:]
    private var order: [String] = []
    private let cacheLimit = 60

    private init() {}

    /// 请求某一时刻（秒）的缩略图；命中缓存同步回调。
    func request(identity: String,
                 url: URL,
                 time: Double,
                 completion: @escaping (UIImage?) -> Void) {
        let bucket = max(0, Int(time.rounded()))
        let key = "\(identity)#\(bucket)"
        if let cached = cache[key] {
            completion(cached)
            return
        }

        pending.append((key, completion))
        // 同一个桶已经在生成：等广播即可，不重复 seek
        if currentKey == key { return }
        // 换桶：把旧桶上还没拿到的消费方先放掉（拖动中下一帧会再请求）
        if !currentKey.isEmpty {
            let stale = pending.filter { $0.key != key }
            pending.removeAll { $0.key != key }
            stale.forEach { $0.completion(nil) }
        }
        currentKey = key
        token += 1
        let currentToken = token
        ensurePlayer(identity: identity, url: url)
        guard let player else {
            finish(key: key, token: currentToken, image: nil)
            return
        }
        let target = CMTime(seconds: Double(bucket), preferredTimescale: 600)
        player.seek(to: target,
                    toleranceBefore: CMTime(seconds: 0.5, preferredTimescale: 600),
                    toleranceAfter: CMTime(seconds: 0.5, preferredTimescale: 600)) { [weak self] _ in
            self?.grab(key: key, token: currentToken, attempt: 0)
        }
    }

    /// 拖动结束：丢弃未完成回调（迟到结果仍会进缓存，不浪费）
    func cancelPending() {
        pending.removeAll()
        currentKey = ""
    }

    // MARK: - 取帧

    private func ensurePlayer(identity: String, url: URL) {
        guard self.identity != identity || player == nil else { return }
        self.identity = identity
        let item = AVPlayerItem(url: url)
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        item.add(output)
        let player = self.player ?? AVPlayer()
        player.isMuted = true
        player.replaceCurrentItem(with: item)
        player.pause()
        self.output = output
        self.player = player
        print("PLAYER_DBG [Thumb] prepare identity=\(identity) url=\(url.lastPathComponent)")
    }

    private func grab(key: String, token: Int, attempt: Int) {
        guard token == self.token else { return }
        guard let player, let output else {
            finish(key: key, token: token, image: nil)
            return
        }
        let time = player.currentTime()
        if output.hasNewPixelBuffer(forItemTime: time),
           let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil),
           let image = scaledImage(from: buffer) {
            finish(key: key, token: token, image: image)
            return
        }
        guard attempt < 12 else {
            print("PLAYER_DBG [Thumb] FAIL timeout key=\(key) t=\(CMTimeGetSeconds(time))")
            finish(key: key, token: token, image: nil)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            self?.grab(key: key, token: token, attempt: attempt + 1)
        }
    }

    /// 原生 1080P 帧缩到 240×135 再进缓存（每张约 130KB）
    private func scaledImage(from buffer: CVPixelBuffer) -> UIImage? {
        let ci = CIImage(cvPixelBuffer: buffer)
        let extent = ci.extent
        guard extent.width > 1, extent.height > 1 else { return nil }
        let scale = min(240 / extent.width, 135 / extent.height)
        let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = ciContext ?? CIContext(options: [.useSoftwareRenderer: false])
        ciContext = context
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func finish(key: String, token: Int, image: UIImage?) {
        if let image { store(key, image) }
        // 同一 key 的等待方都拿到（竖屏卡片 + 全屏控制层）；旧 key 的迟到结果也照发
        let matches = pending.filter { $0.key == key }
        pending.removeAll { $0.key == key }
        matches.forEach { $0.completion(image) }
    }

    private func store(_ key: String, _ image: UIImage) {
        cache[key] = image
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > cacheLimit {
            cache.removeValue(forKey: order.removeFirst())
        }
    }
}
