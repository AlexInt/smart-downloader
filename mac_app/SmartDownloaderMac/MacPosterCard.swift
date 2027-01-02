import SwiftUI
import AppKit
import SwiftDownloadCore

/// 所有原生海报墙使用同一个卡片。调用方只传真实展示数据和操作，不复制角标/文字/hover。
struct MacPosterCard: View {
    // Mac 所有原生海报墙尺寸统一；窗口宽度只决定列数。
    static let width: CGFloat = 150
    static let spacing: CGFloat = 16
    static var columns: [GridItem] {
        [GridItem(.adaptive(minimum: width, maximum: width), spacing: spacing, alignment: .top)]
    }

    let title: String
    var image: NSImage? = nil
    var metadata = SDDramaCardMetadata()
    var badge: SDPosterBadge? = nil
    var showsUpdateBorder = false
    var selection: Bool? = nil
    let action: () -> Void

    private var border: Color {
        if showsUpdateBorder { return PaperColor.paperGold }
        return PaperColor.paperRule
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                cover
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(PaperFont.cn(12, .medium)).foregroundStyle(PaperColor.paperInk)
                        .lineLimit(1).frame(height: 17, alignment: .leading)
                    Text(metadata.tags ?? "—")
                        .font(PaperFont.cn(10)).foregroundStyle(PaperColor.paperInkSub)
                        .lineLimit(1).frame(height: 14, alignment: .leading)
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill").font(.system(size: 8)).foregroundStyle(PaperColor.paperInkSub)
                        Text(metadata.displayPlayCount).font(PaperFont.cn(10, .medium))
                            .foregroundStyle(PaperColor.paperCinnabar).lineLimit(1)
                    }.frame(height: 14, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
            }
            .frame(width: Self.width)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(border, lineWidth: showsUpdateBorder ? 1.5 : 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(PosterHoverButtonStyle(enabled: selection == nil))
    }

    private var cover: some View {
        Rectangle()
            .fill(PaperColor.paperChipIdle)
            .aspectRatio(0.75, contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    Group {
                        if let image {
                            Image(nsImage: image).resizable().scaledToFill()
                        } else {
                            Image(systemName: "film").font(.system(size: 18)).foregroundStyle(PaperColor.paperInkSub)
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
                        .foregroundStyle(selection ? PaperColor.paperCinnabar : PaperColor.paperInkSub)
                        .padding(3)
                        .background(PaperColor.paper.opacity(0.9), in: Circle())
                        .padding(6)
                }
            }
    }
}
