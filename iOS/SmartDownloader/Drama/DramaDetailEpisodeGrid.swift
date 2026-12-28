import SwiftUI

// 内容组 / 选集区——从 DramaDetailView.swift 逐字搬出（纯搬移，逻辑零改动）：
// vm / motion / descShift 以入参传入；格子视觉统一走 Components/PaperEpisodeCell。

struct DramaDetailEpisodeGrid {
    let vm: DramaPageViewModel
    /// 设计稿 .32s cubic-bezier(.2,.8,.2,1)（reduced-motion 时为 nil），主文件同名只读属性传入
    let motion: Animation?
    /// 简介展开位移：设计稿 --desc-shift，唯一驱动内容组 translateY（主文件同名只读属性传入）
    let descShift: CGFloat

    // MARK: ④ 内容组（唯一位移 translateY(--desc-shift)）

    func contentGroup(_ info: DramaInfo) -> some View {
        ZStack(alignment: .topLeading) {
            Text("选集")
                .font(DWFont.serif(16, .medium))
                .foregroundStyle(DWColor.paperInk)
                .designFrame(20, 490, 64, 24, alignment: .leading)

            // 「共 N 集」已按用户要求移除（2026-11-14）：集数在下方格子里一眼可数，
            // 这行小字只是噪音。原来空出的位置就留给行尾动作按钮（2026-11-15 右移）。

            // 「管理」= 本剧下载管理面板（2026-11-21）：全剧集统一勾选，支持批量下载/删除/重试。
            // 放在「下载全部」左侧的空位，避免挤掉行尾两个既有动作。
            Button { vm.openManager() } label: {
                Text("管理")
                    .font(DWFont.cn(12, .medium))
                    .foregroundStyle(DWColor.paperInk)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(width: 56, height: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("管理本剧下载")
            .accessibilityHint("批量下载、删除或重试本剧剧集")
            .designFrame(164, 481, 56, 44, alignment: .trailing)

            // 「下载全部」紧挨「查看全部」排在行尾（用户 2026-11-15 要求右移）。
            // 可播集全部落盘后置灰禁用（同用户要求）：再点也只会得到「没有可下载的剧集」，
            // 按钮状态应该先说话。排队中的集不算已下载，按钮仍可点（downloadAll 会如实提示）。
            Button { vm.downloadAll() } label: {
                Text("下载全部")
                    .font(DWFont.cn(12, .medium))
                    .foregroundStyle(vm.allPlayableDownloaded
                                     ? DWColor.paperFaint : DWColor.paperCinnabar)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(width: 64, height: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(vm.allPlayableDownloaded)
            .accessibilityLabel("下载全部")
            .accessibilityHint(vm.allPlayableDownloaded
                               ? "所有可下载剧集均已下载"
                               : "把全部可下载剧集加入下载队列")
            .designFrame(228, 481, 64, 44, alignment: .trailing)

            // 「查看全部 ›」= 内联展开（设计稿 all-open），不再是 sheet。
            // ≤12 集没有额外集可展开：保留版面、置灰禁用，文案如实说明。
            Button {
                withAnimation(motion) { vm.showAllEpisodesInline.toggle() }
            } label: {
                Text(vm.hasExtraEpisodes
                     ? (vm.showAllEpisodesInline ? "收起 ›" : "查看全部 ›")
                     : "已显示全部")
                    .font(DWFont.cn(12, .medium))
                    .foregroundStyle(vm.hasExtraEpisodes
                                     ? DWColor.paperCinnabar : DWColor.paperFaint)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(width: 70, height: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!vm.hasExtraEpisodes)
            .designFrame(300, 481, 70, 44, alignment: .trailing)

            episodeGrid(info)

            let hintY: CGFloat = vm.showAllEpisodesInline && vm.extraEpisodeRows > 0
                ? 702 + CGFloat(vm.extraEpisodeRows) * DetailLayout.inlineRowStep
                : 650
            if let failure = vm.failureLineText {
                // 失败常驻可见（2026-11-21）：不再只画红环。单集给「原因 + 重试」，
                // 多集给「N 集失败 + 查看」，完整原因进管理面板逐行展开。
                HStack(spacing: 6) {
                    Text(failure)
                        .font(DWFont.cn(12))
                        .foregroundStyle(DWColor.paperCinnabar)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Button { vm.handleFailureBannerTap() } label: {
                        Text(vm.failureActionTitle)
                            .font(DWFont.cn(12, .medium))
                            .foregroundStyle(DWColor.paperCinnabar)
                            .frame(width: 40, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(vm.failureActionTitle == "重试" ? "重试失败下载" : "查看失败下载")
                }
                .designFrame(20, hintY, 350, 18, alignment: .leading)
            } else {
                HStack(spacing: 6) {
                    Text(vm.hintText)
                        .font(DWFont.cn(12))
                        .foregroundStyle(DWColor.paperFaint)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if !vm.downloadedSorts.isEmpty {
                        Button {
                            vm.requestDelete(sorts: vm.downloadedSorts)
                        } label: {
                            Text("删除")
                                .font(DWFont.cn(12, .medium))
                                .foregroundStyle(DWColor.paperCinnabar)
                                .frame(width: 32, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("删除本剧已下载 \(vm.downloadedSorts.count) 集")
                    }
                }
                .designFrame(20, hintY, 350, 18, alignment: .leading)
            }
        }
        .frame(width: 390, height: vm.showAllEpisodesInline
               ? max(840, 720 + CGFloat(vm.extraEpisodeRows) * DetailLayout.inlineRowStep + 40)
               : 840)
        // 整体上移收紧「简介 → 选集」空白 + 展开态的 54pt 位移，两者叠加
        .offset(y: descShift - DetailLayout.sectionLift)
        .animation(motion, value: vm.isDescriptionExpanded)
    }

    /// 选集区：前 12 集固定 6×2（直点）；「查看全部」内联展开 13 集以后的集
    /// （6 列 × 56pt 步进，设计稿 all-open 语义），底部接一条批量工具条，
    /// 推荐区 / 档案区由 pageLayout 按 extraEpisodeRows 一起下推。
    /// 展开集用 `vm.tapEpisode`（多选勾选 / 已下载直接播），主屏 12 格用 `tapEpisodeDirect`。
    @ViewBuilder
    private func episodeGrid(_ info: DramaInfo) -> some View {
        ForEach(Array(info.episodes.prefix(12).enumerated()), id: \.element.id) { index, ep in
            let col = CGFloat(index % 6)
            let row = CGFloat(index / 6)
            episodeCellButton(ep, multiSelect: false)
                .designFrame(20 + col * 60, 530 + row * 56, 50, 44)
        }

        if vm.showAllEpisodesInline && vm.hasExtraEpisodes {
            ForEach(Array(info.episodes.dropFirst(12).enumerated()), id: \.element.id) { index, ep in
                let slot = index + 12
                let col = CGFloat(slot % 6)
                let row = CGFloat(slot / 6)
                episodeCellButton(ep, multiSelect: true)
                    .designFrame(20 + col * 60, 530 + row * 56, 50, 44)
            }
            inlineBatchToolbar
                .designFrame(20, 650 + CGFloat(vm.extraEpisodeRows) * DetailLayout.inlineRowStep,
                             350, DetailLayout.inlineToolbarHeight)
        }
    }

    /// 内联展开区的批量工具条：原 sheet 的「全选 / 清空 / 下载所选」搬到这里，
    /// 刷新已改为页面下拉刷新，所以 sheet 可以整块删掉，功能不丢。
    private var inlineBatchToolbar: some View {
        HStack(spacing: 8) {
            // 纸本轨的次级按钮 = 纸块胶囊 + 墨字（下载页编辑工具条 34:84 同一做法），
            // 主操作 = 朱砂胶囊 + 纸白字。深色轨的「深底 + 金字」在宣纸上没有对应物。
            Button { vm.selectAll() } label: {
                Text("全选")
                    .font(DWFont.cn(11, .medium))
                    .foregroundStyle(DWColor.paperInkSub)
                    .frame(width: 52, height: 32)
                    .background(Capsule().fill(DWColor.paperChipIdle))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(vm.selectableEpisodes.isEmpty)

            Button { vm.clearSelection() } label: {
                Text("清空")
                    .font(DWFont.cn(11, .medium))
                    .foregroundStyle(DWColor.paperInkSub)
                    .frame(width: 52, height: 32)
                    .background(Capsule().fill(DWColor.paperChipIdle))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(vm.selected.isEmpty)

            Button { vm.startDownload() } label: {
                Text("下载所选 (\(vm.selected.count))")
                    .font(DWFont.cn(11, .semibold))
                    .foregroundStyle(DWColor.paper)
                    .frame(height: 32)
                    .padding(.horizontal, 12)
                    .background(Capsule().fill(vm.selected.isEmpty
                                               ? DWColor.paperLineIdle
                                               : DWColor.paperCinnabar))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(vm.selected.isEmpty)

            Spacer(minLength: 0)
        }
        .frame(width: 350, height: DetailLayout.inlineToolbarHeight, alignment: .leading)
    }

    /// 单个集格子：视觉统一走 `Components/PaperEpisodeCell`（剧集管理 grid 同一套）。
    private func episodeCellButton(_ ep: ApiDramaEpisode, multiSelect: Bool) -> some View {
        let isSelected = multiSelect ? vm.selected.contains(ep.id) : (vm.selectedSort == ep.sort)
        let phase = vm.downloadPhase(for: ep.sort)
        return Button {
            // 2026-11-26 用户实报：13 集以后带下载图标的格子，点它却是「选中」，不合理。
            // 统一直点语义：已下载 → 播；排队中 → 提示；失败 → 重试；可下 → 入队。
            // 批量仍走工具条的「全选 / 下载所选」。
            vm.tapEpisodeDirect(ep)
        } label: {
            PaperEpisodeCell(
                sort: ep.sort,
                phase: phase,
                playable: ep.playable,
                selection: isSelected ? .fill : .none,
                showsUpdate: vm.hasEpisodeUpdate(sort: ep.sort))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            switch phase {
            case .queued, .active:
                Button(role: .destructive) {
                    vm.requestCancel(sort: ep.sort)
                } label: {
                    Label("取消下载", systemImage: "xmark")
                }
            case .failed:
                Button {
                    vm.retryFailed(sort: ep.sort)
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                }
            case .done:
                Button(role: .destructive) {
                    vm.requestDelete(sorts: [ep.sort])
                } label: {
                    Label("删除本集", systemImage: "trash")
                }
            case .idle:
                EmptyView()
            }
            Button {
                vm.openManager()
            } label: {
                Label("管理本剧下载", systemImage: "checklist")
            }
        }
        .accessibilityLabel("第 \(ep.sort) 集")
        .accessibilityValue(vm.episodeStatusText(for: ep.sort)
                            + (vm.hasEpisodeUpdate(sort: ep.sort) ? "，有更新" : ""))
        .accessibilityHint(phase == .done ? "点击播放本集" : "点击下载或重试本集")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
