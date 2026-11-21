import SwiftUI

/// 纸本进度条（2pt）：轨道 `paperTrack` + 已完成段 `paperTrackFill`。
/// 2026-11-21 从 DownloadsView 提到全局组件：下载页行、剧集页管理面板共用同一套，
/// 避免 Drama 依赖 Downloads 域的私有视图。
struct PaperProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(DWColor.paperTrack)
                Rectangle()
                    .fill(DWColor.paperTrackFill)
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 2)
    }
}
