import SwiftUI
import UIKit

// 加载 / 错误态——从 DramaDetailView.swift 逐字搬出（纯搬移，逻辑零改动）：
// 依赖只有 vm，以入参传入；loadingState / errorState 仍由主文件 body 调用（名字与签名不变）。

struct DramaDetailStates {
    let vm: DramaPageViewModel

    // MARK: - 加载 / 错误态

    /// 首次加载：骨架屏（2026-11-21 用户要求）。转圈只说明「在等」，骨架先给出页面形状，
    /// 数据回来时是「填字」而不是「换页」。只在 `vm.loading`（首载/切剧）出现，
    /// 静默刷新不置 loading，不受影响。
    var loadingState: some View {
        DramaDetailSkeleton()
    }

    func errorState(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(DWColor.paperCinnabar)
            Text(message)
                .font(DWFont.cn(13))
                .foregroundStyle(DWColor.paperInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            // 错误详情（用户要求 2026-11-15「把错误信息爆出来」）：
            // 系统那句「未能读取数据，因为它的格式不正确」只说现象，
            // 这里把 HTTP 状态 / Content-Type / 响应片段 / 站点身份原样摊开，
            // 并且可整段复制（真机排障时直接粘出来）
            if let detail = vm.loadErrorDetail {
                ScrollView {
                    Text(detail)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(DWColor.paperInkSub)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 132)
                .background(DWColor.paperChipIdle,
                            in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 24)
            }
            HStack(spacing: 10) {
                if let detail = vm.loadErrorDetail {
                    Button {
                        UIPasteboard.general.string = detail
                        print("PLAYER_DBG [Entry] errorDetail copied chars=\(detail.count)")
                        vm.showToast("错误信息已复制")
                    } label: {
                        Text("复制错误信息")
                            .font(DWFont.cn(12, .medium))
                            .foregroundStyle(DWColor.paperInk)
                            .padding(.horizontal, 18)
                            .frame(height: 32)
                            .background(Capsule().fill(DWColor.paperChipSel))
                    }
                    .buttonStyle(.plain)
                }
                // 系统 borderedProminent 会有自己的强调色底，纸本轨用自己的胶囊（同下载页删除所选）
                Button {
                    vm.reload()
                } label: {
                    Text("重试")
                        .font(DWFont.cn(12, .medium))
                        .foregroundStyle(DWColor.paper)
                        .padding(.horizontal, 22)
                        .frame(height: 32)
                        .background(Capsule().fill(DWColor.paperCinnabar))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
        }
    }
}

// MARK: - 首次加载骨架屏

/// 按详情页的区块顺序摆纸灰块 + 呼吸（1.0 ↔ 0.55，0.9s 往复）：
/// 海报 → 剧名 → 副标 → 标签 → 两行简介 → 分节线 → 选集标题 → 6 列选集格 → 底部主按钮。
/// 颜色只用纸本 token（`paperChipIdle` / `paperRule`），不引入新色。
private struct DramaDetailSkeleton: View {
    @State private var lit = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // 海报（画布 390×376）
                    RoundedRectangle(cornerRadius: 0)
                        .fill(DWColor.paperChipSel)
                        .frame(height: w * 376 / 390)

                    VStack(alignment: .leading, spacing: 0) {
                        block(width: 220, height: 26)
                            .padding(.top, 22)
                        block(width: 120, height: 13)
                            .padding(.top, 12)
                        HStack(spacing: 8) {
                            ForEach(0..<3, id: \.self) { _ in
                                block(width: 56, height: 20)
                            }
                        }
                        .padding(.top, 14)
                        block(height: 12)
                            .padding(.top, 18)
                        block(height: 12)
                            .frame(maxWidth: w * 0.62, alignment: .leading)
                            .padding(.top, 8)

                        Rectangle()
                            .fill(DWColor.paperRule)
                            .frame(height: 1)
                            .padding(.top, 24)

                        HStack(spacing: 0) {
                            block(width: 64, height: 16)
                            Spacer(minLength: 0)
                            block(width: 76, height: 16)
                        }
                        .padding(.top, 20)

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                                 count: 6),
                                  spacing: 10) {
                            ForEach(0..<12, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(DWColor.paperChipSel)
                                    .aspectRatio(1, contentMode: .fit)
                            }
                        }
                        .padding(.top, 14)

                        block(height: 44, radius: 22)
                            .padding(.top, 28)
                    }
                    .padding(.horizontal, DWLayout.pageEdge)
                }
            }
            .scrollDisabled(true)
        }
        .opacity(lit ? 1 : 0.72)
        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: lit)
        .onAppear {
            lit = true
            print("PLAYER_DBG [Entry] skeleton appear")
        }
        .accessibilityLabel("正在获取剧集列表")
    }

    private func block(width: CGFloat? = nil, height: CGFloat, radius: CGFloat = 6) -> some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(DWColor.paperChipSel)
            .frame(width: width, height: height)
    }
}
