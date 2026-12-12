import SwiftUI

// MARK: - 纸本选集格（Mac 剧集浮层，视觉与交互对齐 iOS Components/PaperEpisodeCell）
//
// iOS 版数据源是 EpisodeDownloadPhase（Shared/DramaModels.swift），Mac 侧从
// SDTaskSnapshot.State 派生同一套阶段（DramaDetailViewModel.downloadPhase）。
// 格子视觉逐条对齐 iOS：未下载纸块、已下载 10% 朱砂底、选中朱砂底纸白数字、
// 边缘进度环（排队淡环 / 下载中朱砂弧 / 完成半档墨闭环）、右下角状态角标。
// 徽标全部自绘（用户 2026-12-11 指令：不用系统符号，SVG 风格手画）。

/// 单集下载阶段（与 iOS Shared/DramaModels.swift 同名枚举同口径）
enum EpisodeDownloadPhase: Equatable {
    case idle                   // 未下载：无边缘
    case queued                 // 已入队：淡色轨道
    case active(Double)         // 下载中：0...1 逐渐闭环
    case done                   // 完成：半档墨闭环
    case failed(String)         // 失败：朱砂叹号角标
    /// 记录说下过、但文件在**现在没接上的位置**（外接盘拔了）。2026-12-12 用户拍板：
    /// 这种情况既不假装「已下载」（点开没东西），也不假装「没下载」（重下会多一份）。
    case unavailable(String)
}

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
                        .foregroundStyle(isFilled ? PaperColor.paper : PaperColor.paperCinnabar)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .font(.system(size: 13, weight: .medium))
            .frame(width: size.width, height: size.height, alignment: .center)

            // 失败角标在选中态也要保留；fill 选择下其他角标让位给选中态。
            if selection != .fill || isFailed {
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
                    .strokeBorder(PaperColor.paperCinnabar, lineWidth: 1.5)
            }
        }
    }

    private var background: Color {
        if isFilled { return PaperColor.paperCinnabar }
        if isDownloaded { return PaperColor.paperCinnabar.opacity(0.10) }
        return playable ? PaperColor.paperChipIdle : .clear
    }

    private var foreground: Color {
        if isFilled { return PaperColor.paper }
        if isDownloaded { return PaperColor.paperCinnabar }
        return playable ? PaperColor.paperInk : PaperColor.paperFaint
    }

    /// 有更新集提示：左上角金底「新」；与失败叹号/多选勾错开位置。
    private var updateBadge: some View {
        ZStack {
            Circle().fill(PaperColor.paperGold)
            Text("新")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundStyle(PaperColor.paper)
        }
    }

    @ViewBuilder
    private var checkMark: some View {
        ZStack {
            Circle().fill(PaperColor.paperCinnabar)
            PaperCheckShape()
                .stroke(PaperColor.paper,
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: 7, height: 4.9)
        }
    }

    /// 右下角状态角标：已下载 = 墨实心三角，待下载 = 最弱灰箭头（自绘），失败 = 朱砂叹号。
    /// 排队 / 下载中不叠加（边缘进度环已经表达）。
    @ViewBuilder
    private var statusBadge: some View {
        switch phase {
        case .idle:
            if playable {
                VStack(spacing: 1) {
                    PaperDownGlyph()
                        .stroke(PaperColor.paperFaint,
                                style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                        .frame(width: 8, height: 8)
                    Rectangle()
                        .fill(PaperColor.paperFaint)
                        .frame(width: 10, height: 1)
                }
            }
        case .done:
            Path { p in
                p.move(to: CGPoint(x: 3, y: 2))
                p.addLine(to: CGPoint(x: 10, y: 6))
                p.addLine(to: CGPoint(x: 3, y: 10))
                p.closeSubpath()
            }
            .fill(PaperColor.paperInk)
            .frame(width: 12, height: 12)
        case .failed:
            ZStack {
                Circle()
                    .fill(isFilled ? PaperColor.paper : PaperColor.paperCinnabar)
                Text("!")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(isFilled ? PaperColor.paperCinnabar : PaperColor.paper)
            }
            .frame(width: 14, height: 14)
        default:
            EmptyView()
        }
    }

    /// 边缘进度环：排队淡环 / 下载中朱砂或纸白弧 / 完成半档墨闭环。
    /// 失败不画整圈红边（与 iOS 2026-11-21 口径一致），交给角标。
    @ViewBuilder
    private var progressRing: some View {
        let track = isFilled ? PaperColor.paper.opacity(0.45) : PaperColor.paperTrack.opacity(0.55)
        let bar = isFilled ? PaperColor.paper : PaperColor.paperTrackFill
        let done = isFilled ? PaperColor.paper.opacity(0.9) : PaperColor.paperInkSub
        switch phase {
        case .idle, .failed, .unavailable:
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

/// 待下载徽标（自绘，不用系统符号）：细线下箭头，配底部一条 10×1 横线。
private struct PaperDownGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let midX = rect.midX
        path.move(to: CGPoint(x: midX, y: rect.minY))
        path.addLine(to: CGPoint(x: midX, y: rect.maxY - rect.height * 0.1))
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.18, y: rect.maxY * 0.52))
        path.addLine(to: CGPoint(x: midX, y: rect.maxY - rect.height * 0.1))
        path.addLine(to: CGPoint(x: rect.maxX - rect.width * 0.18, y: rect.maxY * 0.52))
        return path
    }
}
