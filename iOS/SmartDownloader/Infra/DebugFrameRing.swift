//
//  DebugFrameRing.swift
//  SmartDownloader
//
//  排障用：横屏全屏播放时每 0.5s 抓一帧「界面层」缩略图，滚动保留最近 12 帧，
//  并对「屏幕中央只剩两条竖线、其他 UI 全无」这一形态做启发式检测，命中即打日志。
//
//  为什么需要它：用户实报（2026-12-02）横屏播放时**偶尔**出现「中央两条竖线、
//  其他 UI 元素消失」，属于偶发、无法用手点稳定复现的画面异常。截图靠人赶不上，
//  所以把最近几秒的现场留在沙盒里，事后翻帧判读。
//
//  关键设计：用 `layer.render(in:)` 离屏渲染 —— AVPlayerLayer 的内容**不会**被
//  抓到，所以帧里出现的任何亮东西都只可能来自 UI 层（按钮/文字/进度条/覆盖层），
//  正好是「到底是哪个控件留在画面中央」这个问题的判据；视频内容不参与，不会误判。
//
//  取帧：`xcrun devicectl device info files …` 之外，Documents/frame-ring/ 下
//  ring_00.jpg … ring_11.jpg 即为最近 12 帧（时间戳见日志 `[CHECK] frameRing save`）。
//  **默认关闭**（2026-12-02 用户要求：「不喜欢 App 在后台一直截图」）：只有显式带
//  `-frameRing` 启动才抓帧，`-frameRingProbe` 也会顺带开启；`-noFrameRing` 强制关。
//  仅 DEBUG 编译，Release 里这个类型不存在。

#if DEBUG
import UIKit

enum DebugFrameRing {
    /// 环形缓冲目录（沙盒 Documents 下）
    static let dirName = "frame-ring"
    /// 保留帧数（0.5s 一帧 → 约 6 秒现场）
    static let capacity = 12
    /// 抓帧间隔
    static let interval: TimeInterval = 0.5
    /// 缩略图缩放（1/3 屏宽，JPEG 质量 0.55，单帧约 20–60KB）
    static let downscale: CGFloat = 3

    private static var timer: Timer?
    private static var slot = 0
    private static var dirReady = false
    private static var lastAnomaly = ""
    private static var started = false
    /// 「默认关」只解释一次：start 在 layoutSubviews 里被频繁调用，不去重会刷日志
    private static var loggedDefaultOff = false
    /// 命中时附加的现场上下文（由播放控件层注入：chrome 显隐/scrub/覆盖层 alpha）
    static var context: () -> String = { "" }
    /// 命中时附加的视频层几何（由全屏容器层注入：视频矩形/容器尺寸/旋转角）。
    /// 用来区分「两条竖线是 UI 残留」还是「视频层被挤成细条」——后者 UI 层是空的。
    static var videoContext: () -> String = { "" }

    static var directoryURL: URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory,
                                                 in: .userDomainMask).first else { return nil }
        return docs.appendingPathComponent(dirName, isDirectory: true)
    }

    /// 进全屏时调用（`layoutSubviews` 几何就绪后）。同一时刻只跑一个定时器。
    ///
    /// **默认关闭**（2026-12-02 用户要求：不接受 App 在后台一直截图）——
    /// 只在显式带 `-frameRing`（或 `-frameRingProbe`）时抓帧；`-noFrameRing` 优先级最高。
    static func start(host: String) {
        guard !started else { return }
        let args = ProcessInfo.processInfo.arguments
        let probe = args.contains("-frameRingProbe")
        if args.contains("-noFrameRing") {
            print("PLAYER_DBG [CHECK] frameRing SKIP reason=disabledByFlag")
            return
        }
        guard probe || args.contains("-frameRing") else {
            if !loggedDefaultOff {
                loggedDefaultOff = true
                print("PLAYER_DBG [CHECK] frameRing SKIP reason=defaultOff (需要抓帧请带 -frameRing)")
                // 老版本默认开会留下 Documents/frame-ring/ 里的帧，默认关之后顺手清掉，
                // 不让用户的沙盒里躺着排障残留（只做一次）。
                if let dir = directoryURL, FileManager.default.fileExists(atPath: dir.path) {
                    let n = (try? FileManager.default.contentsOfDirectory(atPath: dir.path).count) ?? 0
                    try? FileManager.default.removeItem(at: dir)
                    print("PLAYER_DBG [CHECK] frameRing cleanup staleFrames=\(n) dir=\(dir.lastPathComponent)")
                }
            }
            return
        }
        started = true
        slot = 0
        lastAnomaly = ""
        prepareDirectory()
        let t = Timer(timeInterval: interval, repeats: true) { _ in capture() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        print("PLAYER_DBG [CHECK] frameRing start host=\(host) interval=\(interval) capacity=\(capacity)")
        // -frameRingProbe：进全屏 2s 后强制打一条现场行（验证上下文闭包接得对不对，
        // 不用等真的出异常才看得到）
        if probe {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                print("PLAYER_DBG [CHECK] frameRing probe ctx=[\(context())] video=[\(videoContext())]")
                capture()
            }
        }
    }

    static func stop(reason: String) {
        guard let t = timer else { return }
        t.invalidate()
        timer = nil
        started = false
        print("PLAYER_DBG [CHECK] frameRing stop reason=\(reason) lastAnomaly=\(lastAnomaly.isEmpty ? "none" : lastAnomaly)")
        lastAnomaly = ""
        context = { "" }
        videoContext = { "" }
    }

    private static func prepareDirectory() {
        guard !dirReady, let dir = directoryURL else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirReady = true
        print("PLAYER_DBG [CHECK] frameRing dir=\(dir.path)")
    }

    private static func capture() {
        guard let dir = directoryURL,
              let window = keyWindow(),
              window.bounds.width > 1 else { return }
        let target = CGSize(width: window.bounds.width / downscale,
                            height: window.bounds.height / downscale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let image = renderer.image { ctx in
            ctx.cgContext.scaleBy(x: 1 / downscale, y: 1 / downscale)
            window.layer.render(in: ctx.cgContext)
        }
        guard let data = image.jpegData(compressionQuality: 0.55) else { return }
        let index = slot % capacity
        slot += 1
        let url = dir.appendingPathComponent(String(format: "ring_%02d.jpg", index))
        try? data.write(to: url)
        let verdict = inspect(image)
        print("PLAYER_DBG [CHECK] frameRing save slot=\(index) bytes=\(data.count) "
              + "verdict=\(verdict.text) bright=\(String(format: "%.4f", verdict.brightRatio))")
        if verdict.suspicious {
            // 同一形态只报一次，避免 0.5s 刷屏；内容一变就会重新报
            if verdict.text != lastAnomaly {
                lastAnomaly = verdict.text
                // 命中帧另存一份（不会被环形覆写），事后按日志里的文件名直接翻
                let stamp = Int(Date().timeIntervalSince1970)
                let hitURL = dir.appendingPathComponent("anomaly_\(stamp).jpg")
                try? data.write(to: hitURL)
                print("PLAYER_DBG [CHECK] frameRing ANOMALY \(verdict.text) slot=\(index) "
                      + "file=\(hitURL.lastPathComponent) ctx=[\(context())] video=[\(videoContext())]")
            }
        } else {
            lastAnomaly = ""
        }
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow && !$0.isHidden }
    }

    struct Verdict {
        let text: String
        let brightRatio: Double
        let suspicious: Bool
    }

    /// 启发式：亮像素极少（<0.4%）、且集中在画面中央的窄竖条里 → 「中央残留两条竖线」形态。
    /// 判据只用「亮像素的包围盒 + 列投影峰个数」，不依赖具体控件，避免把正常封面/文字算进来。
    private static func inspect(_ image: UIImage) -> Verdict {
        guard let cg = image.cgImage else { return Verdict(text: "noCG", brightRatio: 0, suspicious: false) }
        let w = cg.width, h = cg.height
        guard w > 4, h > 4 else { return Verdict(text: "tiny", brightRatio: 0, suspicious: false) }
        var pixels = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return Verdict(text: "noCtx", brightRatio: 0, suspicious: false)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        // 背景是黑的（视频层离屏渲染取不到），UI 文字/线条是亮的
        let threshold: UInt8 = 90
        var bright = 0
        var minX = w, maxX = 0, minY = h, maxY = 0
        var columnHits = [Int](repeating: 0, count: w)
        for y in 0..<h {
            let rowBase = y * w
            for x in 0..<w where pixels[rowBase + x] > threshold {
                bright += 1
                columnHits[x] += 1
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        let ratio = Double(bright) / Double(w * h)
        guard bright > 20 else { return Verdict(text: "empty", brightRatio: ratio, suspicious: false) }
        // 中央判定：亮区必须落在画面中央 60% 框内
        let centerX = Double(w) / 2, centerY = Double(h) / 2
        let inCenter = Double(minX) > centerX - Double(w) * 0.30
            && Double(maxX) < centerX + Double(w) * 0.30
            && Double(minY) > centerY - Double(h) * 0.30
            && Double(maxY) < centerY + Double(h) * 0.30
        // 列投影峰个数（≥ 该列亮像素 30% 且相邻列不亮算一个峰）
        let colThreshold = max(2, (maxY - minY + 1) / 3)
        var peaks = 0
        var inPeak = false
        for x in 0..<w {
            let hit = columnHits[x] >= colThreshold
            if hit && !inPeak { peaks += 1 }
            inPeak = hit
        }
        let narrow = Double(maxX - minX + 1) < Double(w) * 0.25
        let text = "bright=\(bright) box=(\(minX),\(minY),\(maxX - minX + 1)x\(maxY - minY + 1)) "
            + "peaks=\(peaks) inCenter=\(inCenter) narrow=\(narrow)"
        // 亮像素占比只做「不至于占满屏」的粗筛：实测满屏控件时占比约 0.8%，
        // 中心一个 48pt 播放/暂停字形约 2.4%，两者区分不了，真正的判据是
        // 「亮区包围盒落在中央窄条内 + 列投影 2–4 个峰」。
        let suspicious = inCenter && narrow && (2...4).contains(peaks) && ratio < 0.06
        return Verdict(text: text, brightRatio: ratio, suspicious: suspicious)
    }
}
#endif
