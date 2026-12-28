import SwiftUI
import AppKit
import SwiftDownloadCore

/// 所有原生海报墙使用同一个卡片。调用方只传真实展示数据和操作，不复制角标/文字/hover。
struct MacPosterCard: View {
    let title: String
    var image: NSImage? = nil
    var metadata = SDDramaCardMetadata()
    var badge: SDPosterBadge? = nil
    var showsUpdateBorder = false
    var selection: Bool? = nil
    /// 剧集页是独立深色外观；我的和下载使用系统纸本主题。
    var dark = false
    let action: () -> Void

    private var ink: Color { dark ? .white : PaperColor.paperInk }
    private var secondary: Color { dark ? .white.opacity(0.66) : PaperColor.paperInkSub }
    private var statInk: Color { dark ? .white.opacity(0.85) : PaperColor.paperCinnabar }
    private var border: Color {
        if showsUpdateBorder { return PaperColor.paperGold }
        return dark ? .white.opacity(0.13) : PaperColor.paperRule
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                cover
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(PaperFont.cn(12, .medium)).foregroundStyle(ink)
                        .lineLimit(1).frame(height: 17, alignment: .leading)
                    Text(metadata.tags ?? "—")
                        .font(PaperFont.cn(10)).foregroundStyle(secondary)
                        .lineLimit(1).frame(height: 14, alignment: .leading)
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill").font(.system(size: 8)).foregroundStyle(secondary)
                        Text(metadata.displayPlayCount).font(PaperFont.cn(10, .medium))
                            .foregroundStyle(statInk).lineLimit(1)
                    }.frame(height: 14, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(border, lineWidth: showsUpdateBorder ? 1.5 : 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(PosterHoverButtonStyle(enabled: selection == nil,
                                           surface: dark ? .white.opacity(0.12) : PaperColor.posterHover,
                                           outline: dark ? .white.opacity(0.26) : PaperColor.posterHoverLine))
    }

    private var cover: some View {
        Rectangle()
            .fill(dark ? .white.opacity(0.06) : PaperColor.paperChipIdle)
            .aspectRatio(0.75, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    Group {
                        if let image {
                            Image(nsImage: image).resizable().scaledToFill()
                        } else {
                            Image(systemName: "film").font(.system(size: 18)).foregroundStyle(secondary)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                }
            }
            .clipped()
            .overlay(alignment: .topTrailing) {
                if let badge {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(badge.primary).font(PaperFont.cn(11, .semibold))
                        if let secondary = badge.secondary {
                            Text(secondary).font(PaperFont.cn(10))
                        }
                    }
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
                    .padding(6)
                }
            }
            .overlay(alignment: .topLeading) {
                if let selection {
                    Image(systemName: selection ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(selection ? PaperColor.paperCinnabar : secondary)
                        .padding(3)
                        .background(PaperColor.paper.opacity(0.9), in: Circle())
                        .padding(6)
                }
            }
    }
}
