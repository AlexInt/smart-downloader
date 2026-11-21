import SwiftUI

// MARK: - 本剧下载管理面板（2026-11-21）
//
// 从剧集页选集标题行的「管理」进入。为什么是面板而不是在 50×44 的格子里塞按钮：
// 一集只有 50pt 宽，删除/重试/取消三个动作放不下；30 集的失败原因也需要行式排版。
// 管理范围覆盖全剧集（不受「查看全部」是否展开影响），勾选后统一走：
//   下载所选 / 删除所选 / 重试所选 / 取消所选
// 破坏性操作（删除、取消）都先 alert 确认，避免误触。
//
// 数据与动作全在 DramaPageViewModel（View 只渲染 + 转发意图，AGENTS MVVM 约定）。

struct DramaEpisodeManagerSheet: View {
    @ObservedObject var vm: DramaPageViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var confirmDelete = false
    @State private var confirmCancel = false
    @State private var confirmDeleteAll = false

    private var episodes: [ApiDramaEpisode] { vm.info?.episodes ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            header
            separator
            episodeList
            footer
        }
        .background(DWColor.paper.ignoresSafeArea())
        // 破坏性操作用 alert，确保「取消」与确认按钮同时可见（同剧集页的口径）。
        .alert("删除所选 \(vm.managedDownloadedCount) 集？",
               isPresented: $confirmDelete) {
            Button("删除", role: .destructive) { vm.deleteManagedSelection() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("视频文件会被删除，之后需要重新下载。")
        }
        .alert("取消所选 \(vm.managedActiveCount) 集下载？",
               isPresented: $confirmCancel) {
            Button("取消下载", role: .destructive) { vm.cancelManagedSelection() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已下载的分片会被删除，之后需要重新下载。")
        }
        .alert("删除本剧已下载的 \(vm.downloadedSorts.count) 集？",
               isPresented: $confirmDeleteAll) {
            Button("删除本剧已下载", role: .destructive) { vm.deleteAllDownloaded() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本剧所有已下载的视频文件都会被删除，之后需要重新下载。")
        }
        .onDisappear { vm.closeManager() }
    }

    // MARK: 顶部

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                Text("管理选集")
                    .font(DWFont.serif(20, .medium))
                    .foregroundStyle(DWColor.paperInk)
                Spacer(minLength: 0)
                Button {
                    vm.closeManager()
                    dismiss()
                } label: {
                    PaperXShape()
                        .stroke(DWColor.paperIcon,
                                style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                        .frame(width: 32, height: 32)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(vm.hintText)
                    .font(DWFont.cn(11))
                    .foregroundStyle(DWColor.paperInkSub)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !vm.downloadedSorts.isEmpty {
                    Button { confirmDeleteAll = true } label: {
                        Text("删除本剧已下载 \(vm.downloadedSorts.count) 集")
                            .font(DWFont.cn(11, .medium))
                            .foregroundStyle(DWColor.paperCinnabar)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("删除本剧全部已下载视频文件")
                }
            }
        }
        .padding(.horizontal, DWLayout.edge)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    // MARK: 列表

    private var episodeList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(Array(episodes.enumerated()), id: \.element.id) { index, ep in
                    row(ep)
                    if index < episodes.count - 1 {
                        separator.padding(.leading, DWLayout.edge + 32)
                    }
                }
            }
            .padding(.bottom, 12)
        }
    }

    private func row(_ ep: ApiDramaEpisode) -> some View {
        let selected = vm.isManagedSelected(ep)
        let phase = vm.downloadPhase(for: ep.sort)
        let status = vm.episodeStatusText(for: ep.sort)
        let detail = vm.episodeDetailText(for: ep.sort)
        return Button { vm.toggleManaged(ep) } label: {
            HStack(spacing: 12) {
                selectionMark(selected)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("第 \(ep.sort) 集")
                            .font(DWFont.serif(14, .medium))
                            .foregroundStyle(DWColor.paperInk)
                        Spacer(minLength: 8)
                        statusChip(status, phase: phase, playable: ep.playable)
                    }
                    Text(detail)
                        .font(DWFont.cn(11))
                        .foregroundStyle(detailColor(phase, playable: ep.playable))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .active(let progress) = phase {
                        PaperProgressBar(fraction: progress)
                            .padding(.top, 2)
                    }
                }
            }
            .padding(.horizontal, DWLayout.edge)
            .padding(.vertical, 8)
            .frame(minHeight: 60)
            .background(rowBackground(selected: selected, phase: phase))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第 \(ep.sort) 集，\(status)，\(detail)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// 状态胶囊：各状态用「底色 + 圆点 + 短文案」区分，不再是一行灰字。
    private func statusChip(_ text: String,
                            phase: EpisodeDownloadPhase,
                            playable: Bool) -> some View {
        let fg: Color
        let bg: Color
        let dot: Color?
        switch phase {
        case .done:
            fg = DWColor.paperIcon
            bg = DWColor.paperChipIdle
            dot = DWColor.paperIcon
        case .failed:
            fg = DWColor.paperCinnabar
            bg = DWColor.paperCinnabar.opacity(0.12)
            dot = DWColor.paperCinnabar
        case .active:
            fg = DWColor.paperCinnabar
            bg = DWColor.paperCinnabar.opacity(0.12)
            dot = DWColor.paperCinnabar
        case .queued:
            fg = DWColor.paperInkSub
            bg = DWColor.paperChipIdle.opacity(0.7)
            dot = DWColor.paperInkSub
        case .idle:
            fg = playable ? DWColor.paperInkSub : DWColor.paperFaint
            bg = playable ? DWColor.paperChipIdle.opacity(0.7) : Color.clear
            dot = nil
        }
        return HStack(spacing: 5) {
            if let dot {
                Circle()
                    .fill(dot)
                    .frame(width: 5, height: 5)
            }
            Text(text)
                .font(DWFont.cn(10, .medium))
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(Capsule().fill(bg))
    }

    private func rowBackground(selected: Bool, phase: EpisodeDownloadPhase) -> Color {
        if selected { return DWColor.paperChipSel }
        switch phase {
        case .failed: return DWColor.paperCinnabar.opacity(0.06)
        case .active: return DWColor.paperChipIdle.opacity(0.45)
        default: return .clear
        }
    }

    private func detailColor(_ phase: EpisodeDownloadPhase, playable: Bool) -> Color {
        switch phase {
        case .failed: return DWColor.paperCinnabar
        case .active: return DWColor.paperInk
        case .done, .queued: return DWColor.paperInkSub
        case .idle: return playable ? DWColor.paperInkSub : DWColor.paperFaint
        }
    }

    private func selectionMark(_ selected: Bool) -> some View {
        ZStack {
            Circle()
                .stroke(DWColor.paperInkSub, lineWidth: 1)
                .frame(width: 20, height: 20)
            if selected {
                Circle()
                    .fill(DWColor.paperCinnabar)
                    .frame(width: 20, height: 20)
                PaperCheckShape()
                    .stroke(DWColor.paper,
                            style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 8, height: 5.6)
            }
        }
        .frame(width: 20, height: 20)
    }

    // MARK: 底部工具条

    private var footer: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("已选 \(vm.managedSelectedCount) 集")
                    .font(DWFont.cn(11))
                    .foregroundStyle(DWColor.paperInkSub)
                Spacer(minLength: 0)
                smallButton("全选", enabled: !episodes.isEmpty) { vm.selectAllManaged() }
                smallButton("清空", enabled: vm.managedSelectedCount > 0) { vm.clearManagedSelection() }
            }
            HStack(spacing: 8) {
                actionButton("下载 \(vm.managedDownloadableCount)",
                             enabled: vm.managedDownloadableCount > 0,
                             primary: true) { vm.downloadManagedSelection() }
                actionButton("删除 \(vm.managedDownloadedCount)",
                             enabled: vm.managedDownloadedCount > 0,
                             destructive: true) { confirmDelete = true }
                actionButton("重试 \(vm.managedFailedCount)",
                             enabled: vm.managedFailedCount > 0) { vm.retryManagedSelection() }
                actionButton("取消 \(vm.managedActiveCount)",
                             enabled: vm.managedActiveCount > 0,
                             destructive: true) { confirmCancel = true }
            }
        }
        .padding(.horizontal, DWLayout.edge)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background(DWColor.paper)
        .overlay(alignment: .top) { separator }
    }

    private func smallButton(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DWFont.cn(11, .medium))
                .foregroundStyle(enabled ? DWColor.paperInkSub : DWColor.paperFaint)
                .frame(width: 48, height: 28)
                .background(Capsule().fill(enabled ? DWColor.paperChipIdle : DWColor.paperChipIdle.opacity(0.5)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func actionButton(_ title: String,
                              enabled: Bool,
                              primary: Bool = false,
                              destructive: Bool = false,
                              action: @escaping () -> Void) -> some View {
        let fg: Color = !enabled
            ? DWColor.paperFaint
            : (primary ? DWColor.paper : (destructive ? DWColor.paperCinnabar : DWColor.paperInk))
        let bg: Color = !enabled
            ? DWColor.paperChipIdle.opacity(0.5)
            : (primary ? DWColor.paperCinnabar : DWColor.paperChipIdle)
        return Button(action: action) {
            Text(title)
                .font(DWFont.cn(11, .semibold))
                .foregroundStyle(fg)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(Capsule().fill(bg))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private var separator: some View {
        Rectangle()
            .fill(DWColor.paperHairline)
            .frame(height: 1)
    }
}
