import SwiftUI

// MARK: - 纸本选集格（剧集页主屏 / 剧集管理网格共用）
//
// 2026-11-21 从 DramaDetailEpisodeGrid 抽出：管理选集改为 grid 后，两处必须同一套
// 数字/底色/进度环/状态角标，避免各写一份又漂移。
// 选择样式分两种：
//   - .fill：单选当前集（剧集页主屏）——朱砂底 + 纸白数字
//   - .check：多选管理——保留状态底色，叠朱砂描边 + 右上角勾，已下载/失败状态不丢

enum PaperEpisodeSelection {
    case none
    case fill
    case check
}

struct PaperEpisodeCell: View {
    let sort: Int
    let phase: EpisodeDownloadPhase
    let playable: Bool
    let selection: PaperEpisodeSelection
    var showsUpdate: Bool = false
    var size: CGSize = CGSize(width: 50, height: 44)

    private var isFilled: Bool { selection == .fill }
    private var isChecked: Bool { selection == .check }
    private var isDownloaded: Bool {
        if case .done = phase { return true }
        return false
    }
    private var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                Text("\(sort)")
                if case .active(let progress) = phase {
                    Text("\(Int(progress * 100))/100")
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        // 选中格是朱砂底：数字必须转纸白，朱砂压朱砂就没了
                        .foregroundStyle(isFilled ? DWColor.paper : DWColor.paperCinnabar)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .font(DWFont.en(13, .medium))
            .frame(width: size.width, height: size.height, alignment: .center)

            // 失败角标在选中态也要保留；fill 选择下其他角标让位给选中态。
            if selection != .fill || isFailed || isDownloaded {
                statusBadge
                    .frame(width: 18, height: 18)
                    .position(x: size.width - 14, y: size.height - 12)
            }

            if isChecked {
                checkMark
                    .frame(width: 12, height: 12)
                    .position(x: size.width - 9, y: 9)
            }

            if showsUpdate {
                updateBadge
                    .frame(width: 12, height: 12)
                    .position(x: 8, y: 8)
            }
        }
        .frame(width: size.width, height: size.height)
        .foregroundStyle(foreground)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay { progressRing }
        .overlay {
            if isChecked {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(DWColor.paperCinnabar, lineWidth: 1.5)
            }
        }
    }

    private var background: Color {
        if isFilled { return DWColor.paperCinnabar }
        if isDownloaded { return DWColor.paperCinnabar.opacity(0.10) }
        return playable ? DWColor.paperChipIdle : .clear
    }

    private var foreground: Color {
        if isFilled { return DWColor.paper }
        if isDownloaded { return DWColor.paperCinnabar }
        return playable ? DWColor.paperInk : DWColor.paperFaint
    }

    /// 有更新集提示：左上角金底「新」；与失败叹号/多选勾错开位置。
    private var updateBadge: some View {
        ZStack {
            Circle().fill(DWColor.paperGold)
            Text("新")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(DWColor.paper)
        }
    }

    @ViewBuilder
    private var checkMark: some View {
        ZStack {
            Circle().fill(DWColor.paperCinnabar)
            PaperCheckShape()
                .stroke(DWColor.paper,
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: 7, height: 4.9)
        }
    }

    /// 右下角状态角标：已下载 = 墨实心三角，待下载 = 最弱灰箭头，失败 = 朱砂叹号。
    /// 排队 / 下载中不叠加（边缘进度环已经表达）。
    @ViewBuilder
    private var statusBadge: some View {
        switch phase {
        case .idle:
            if playable {
                VStack(spacing: 1) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10, weight: .semibold))
                    Rectangle()
                        .frame(width: 10, height: 1)
                }
                .foregroundStyle(DWColor.paperInkSub)
            }
        case .done:
            Path { p in
                p.move(to: CGPoint(x: 3, y: 2))
                p.addLine(to: CGPoint(x: 10, y: 6))
                p.addLine(to: CGPoint(x: 3, y: 10))
                p.closeSubpath()
            }
            .fill(isFilled ? DWColor.paper : DWColor.paperCinnabar)
            .frame(width: 13, height: 13)
        case .failed:
            ZStack {
                Circle()
                    .fill(isFilled ? DWColor.paper : DWColor.paperCinnabar)
                Text("!")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(isFilled ? DWColor.paperCinnabar : DWColor.paper)
            }
            .frame(width: 14, height: 14)
        default:
            EmptyView()
        }
    }

    /// 边缘进度环：排队淡环 / 下载中朱砂或纸白弧 / 完成半档墨闭环。
    /// 失败不再画整圈红边（2026-11-21 用户反馈「边缘红色很奇怪」），交给角标。
    @ViewBuilder
    private var progressRing: some View {
        let track = isFilled ? DWColor.paper.opacity(0.45) : DWColor.paperTrack.opacity(0.55)
        let bar = isFilled ? DWColor.paper : DWColor.paperTrackFill
        let done = isFilled ? DWColor.paper.opacity(0.9) : DWColor.paperInkSub
        switch phase {
        case .idle, .failed:
            EmptyView()
        case .queued:
            RoundedRectangle(cornerRadius: 10)
                .stroke(track, lineWidth: 2)
                .padding(1)
        case .active(let progress):
            RoundedRectangle(cornerRadius: 10)
                .trim(from: 0, to: progress)
                .stroke(bar, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .padding(1)
        case .done:
            RoundedRectangle(cornerRadius: 10)
                .stroke(done, lineWidth: 1.5)
                .padding(1)
        }
    }
}
