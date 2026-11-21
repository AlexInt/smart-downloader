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
    @State private var showFailureReasons = false

    private var episodes: [ApiDramaEpisode] { vm.info?.episodes ?? [] }

    var body: some View {
        HalfSheet(title: "管理选集",
                  theme: .paper,
                  onClose: {
                      vm.closeManager()
                      dismiss()
                  }) {
            VStack(spacing: 0) {
                summaryRow
                separator
                episodeGrid
                footer
            }
        }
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
        .alert("下载失败原因", isPresented: $showFailureReasons) {
            Button("关闭", role: .cancel) {}
        } message: {
            Text(failureReasonText)
        }
        .onDisappear { vm.closeManager() }
    }

    // MARK: 摘要

    private var summaryRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(vm.hintText)
                    .font(DWFont.cn(11))
                    .foregroundStyle(DWColor.paperInkSub)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !vm.downloadedSorts.isEmpty {
                    Button { confirmDeleteAll = true } label: {
                        Text("删除已下载 \(vm.downloadedSorts.count) 集")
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
            .padding(.horizontal, DWLayout.edge)
            .padding(.bottom, vm.failedEpisodes.isEmpty ? 10 : 6)

            if !vm.failedEpisodes.isEmpty {
                Button { showFailureReasons = true } label: {
                    Text("失败 \(vm.failedEpisodes.count) 集 · 查看原因")
                        .font(DWFont.cn(11, .medium))
                        .foregroundStyle(DWColor.paperCinnabar)
                        .frame(height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, DWLayout.edge)
                .padding(.bottom, 8)
            }
        }
    }

    private var failureReasonText: String {
        let items = vm.failedEpisodes
        let text = items.prefix(6)
            .map { "第\($0.sort)集：\($0.message)" }
            .joined(separator: "\n")
        return items.count > 6 ? text + "\n…共 \(items.count) 集失败" : text
    }

    // MARK: 网格

    private var episodeGrid: some View {
        GeometryReader { geo in
            let side = max(44, (geo.size.width - DWLayout.edge * 2 - 9 * 5) / 6)
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 9),
                                         count: 6),
                          alignment: .leading,
                          spacing: 9) {
                    ForEach(episodes) { ep in
                        Button { vm.toggleManaged(ep) } label: {
                            PaperEpisodeCell(
                                sort: ep.sort,
                                phase: vm.downloadPhase(for: ep.sort),
                                playable: ep.playable,
                                selection: vm.isManagedSelected(ep) ? .check : .none,
                                showsUpdate: vm.hasEpisodeUpdate(sort: ep.sort),
                                size: CGSize(width: side, height: side))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("第 \(ep.sort) 集，\(vm.episodeStatusText(for: ep.sort))，\(vm.episodeDetailText(for: ep.sort))"
                                            + (vm.hasEpisodeUpdate(sort: ep.sort) ? "，有更新" : ""))
                        .accessibilityAddTraits(vm.isManagedSelected(ep) ? [.isSelected] : [])
                    }
                }
                .padding(.horizontal, DWLayout.edge)
                .padding(.vertical, 12)
            }
        }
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
