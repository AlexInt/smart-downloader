#if DEBUG
import SwiftUI

// MARK: - 播放器样张入口（仅 Debug）
//
// 存在的理由：模拟器点不了、滑不了、也转不了屏（合成 CGEvent 被系统丢弃，终端无辅助键授权），
// 而横屏全屏态又必须 `videoIsLandscape && isReady` 才允许进入——手工操作根本到不了
// 画布 22:1 / 22:72 / 22:73 那三张横屏稿。这里用启动参数把播放器直接推到目标态，
// 让「改一版、截一张、逐项比对」成为可能。Release 不编译。
//
// 用法（模拟器）：
//   simctl launch booted <bundle> -playerPreview                     竖屏完整态（画布 2:11）
//   simctl launch booted <bundle> -playerPreview -playerClean       竖屏清屏态（2:74）
//   simctl launch booted <bundle> -playerPreview -playerPanel rate   竖屏倍速浮层
//   simctl launch booted <bundle> -playerPreview -playerPanel episode 竖屏选集弹层
//   simctl launch booted <bundle> -playerPreview -playerFullscreen   横屏控件层（22:1）
//   ... 追加 -playerDrawer rate | episodes                            横屏抽屉态（22:72 / 22:73）
//   ... 追加 -playerPinControls                                      钉住控件不自动收起（截图用）
enum PlayerPreviewFlags {
    private static let args = ProcessInfo.processInfo.arguments

    /// `-playerPreview` 总开关
    static var enabled: Bool { args.contains("-playerPreview") }

    /// `-playerClean`：直接进清屏态（不落盘，仅本次进程生效）
    static var cleanScreen: Bool { args.contains("-playerClean") }

    /// `-playerPanel rate|episode`：竖屏浮层定帧
    static var verticalPanel: String? { value(after: "-playerPanel") }

    /// `-playerMoreMenu`：竖屏/全屏直接打开「更多」自定义 popup（模拟器点不了三点点）
    static var moreMenu: Bool { args.contains("-playerMoreMenu") }

    /// `-playerFastForward`：直接进 2x 长按态，验收横屏/竖屏提示
    static var fastForward: Bool { args.contains("-playerFastForward") }

    /// `-playerIntroPreview`：注入一段长简介，验收竖屏剧名下的展开/收起
    static var introPreview: Bool { args.contains("-playerIntroPreview") }

    /// `-playerScrubPreview 0.42`：把拖动预览钉在 42%（验缩略图 + 气泡；模拟器滑不了）
    static var scrubPreview: Double? { value(after: "-playerScrubPreview").flatMap(Double.init) }

    /// `-playerRate 1.5`：启动 2s 后切到该倍速。模拟器点不了倍速面板，
    /// 用它验收「顶栏倍速文案是否随倍速更新」（2026-11-21 用户实报竖屏不刷新）
    static var rate: Double? { value(after: "-playerRate").flatMap(Double.init) }

    /// `-playerFullscreen`：进页后自动转横进全屏
    static var fullscreen: Bool { args.contains("-playerFullscreen") }

    /// `-playerDrawer rate|episodes`：全屏后自动展开右侧抽屉
    static var drawer: String? { value(after: "-playerDrawer") }

    /// `-playerPinControls`：每 2s 重置一次控件显隐计时（否则 5s 后自动收起，截到空屏）
    static var pinControls: Bool { args.contains("-playerPinControls") }

    /// `-playerLocked`：全屏后直接置锁定态（只剩解锁钮），用于截锁定态视觉
    static var locked: Bool { args.contains("-playerLocked") }

    /// `-playerPaused`：全屏后立刻暂停，用于截「播放三角」那一态（默认片源在播 = 双竖条）
    static var paused: Bool { args.contains("-playerPaused") }

    /// `-playerFreezePreview`：全屏后 10s 手动挂一次切集冻帧（6s 后看门狗自动放掉），
    /// 用于验收「冻帧层在全屏容器里铺得对不对」。模拟器切不了集，只能这样定点验证
    static var freezePreview: Bool { args.contains("-playerFreezePreview") }

    /// 样张剧名（默认用装进模拟器的「横屏样张」，三集 1280×720 真片源）
    static var seriesName: String { value(after: "-playerSeries") ?? "横屏样张" }

    /// `-playerNoKnown`：请求里**不带** knownSorts（模拟下载页入口：只有剧名 + 磁盘）
    static var noKnownSorts: Bool { args.contains("-playerNoKnown") }

    /// `-playerDownloadState available|retry|downloading`：把占位页下载入口钉在某一态
    /// （模拟器点不了按钮，只能这样截「下载中 42%」与「重新下载」）
    static var downloadState: PortraitDownloadState? {
        switch value(after: "-playerDownloadState") {
        case "available": return .available
        case "retry": return .retry
        case "downloading": return .downloading(progress: 0.42)
        case "unavailable": return .unavailable
        default: return nil
        }
    }

    /// `-playerStart <n>`：样张从第 n 集起播（默认 1）
    static var startSort: Int { value(after: "-playerStart").flatMap(Int.init) ?? 1 }

    private static func value(after key: String) -> String? {
        guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
        let next = args[i + 1]
        return next.hasPrefix("-") ? nil : next
    }
}

/// 样张拉起的播放请求：三集真片源，从第 1 集起播
func makePreviewPlaybackRequest() -> ImmersivePlaybackRequest {
    ImmersivePlaybackRequest(seriesName: PlayerPreviewFlags.seriesName,
                             intro: PlayerPreviewFlags.introPreview
                                ? "一场突如其来的海难，把所有人困在荒岛。资源有限、规则失效，被排挤的人反而成了唯一看清局势的人。他带着三个人离开人群，走了一条谁都不敢走的路。"
                                : nil,
                             startSort: PlayerPreviewFlags.startSort,
                             knownSorts: PlayerPreviewFlags.noKnownSorts ? [] : [1, 2, 3])
}

/// 样张宿：与正式入口同一套 DramaPlayerContainer，不复制任何播放逻辑
struct PlayerPreviewHost: View {
    var manager: DownloadManager
    var body: some View {
        DramaPlayerContainer(request: makePreviewPlaybackRequest(), manager: manager, onClose: {})
    }
}
#endif
