import SwiftUI
import SwiftDownloadCore

struct BrowserCommand: Equatable {
    enum Kind: Equatable {
        case back
        case forward
        case reload
        case go(String)
    }
    let kind: Kind
    let id = UUID()
}

/// 原生外壳：窗口顶栏（后退/前进/刷新/地址栏/下载状态）+ WKWebView。
/// 视觉与 iOS 浏览页一致：纸底、墨字、朱砂动作、1pt 线稿图标、22pt 左右边距。
struct BrowserView: View {
    @Binding var address: String
    @Binding var command: BrowserCommand?
    @Binding var canGoBack: Bool
    @Binding var canGoForward: Bool
    @Binding var statusText: String
    var downloads: DownloadService
    /// 「已下载」按钮 → 跳到侧边栏「下载」页（2026-12-11 侧边栏上线后，
    /// 旧的已下载浮层面板被下载页取代，不再两套并排）。
    var onShowDownloads: () -> Void = {}
    var onOpenDrama: (SDDramaTarget) -> Void = { _ in }
    /// 剧集链接被路由拦截 → 推原生剧集页（架构评审 ④：一个路由策略）
    var onRouteDrama: (SDDramaTarget) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { command = BrowserCommand(kind: .back) } label: {
                    PaperChevronShape(pointsLeft: true)
                        .stroke(canGoBack ? PaperColor.paperIcon : PaperColor.paperFaint, lineWidth: 1.2)
                        .frame(width: 6.5, height: 13)
                        .offset(x: -0.75)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(!canGoBack)
                .help("后退")

                Button { command = BrowserCommand(kind: .forward) } label: {
                    PaperChevronShape(pointsLeft: false)
                        .stroke(canGoForward ? PaperColor.paperIcon : PaperColor.paperFaint, lineWidth: 1.2)
                        .frame(width: 6.5, height: 13)
                        .offset(x: 0.75)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .disabled(!canGoForward)
                .help("前进")

                Button { command = BrowserCommand(kind: .reload) } label: {
                    PaperReloadShape()
                        .fill(PaperColor.paperIcon)
                        .frame(width: 20, height: 20)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("刷新")

                TextField("输入网址", text: $address)
                    .textFieldStyle(.plain)
                    .font(PaperFont.cn(13))
                    .foregroundStyle(PaperColor.paperInk)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(PaperColor.paperField)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(PaperColor.paperFieldLine.opacity(0.8), lineWidth: 1)
                            )
                    )
                    .onSubmit { send(.go(address)) }

                if !statusText.isEmpty {
                    Text(statusText)
                        .font(PaperFont.cn(11))
                        .foregroundStyle(PaperColor.paperCinnabar)
                        .lineLimit(1)
                        .frame(maxWidth: 220, alignment: .trailing)
                }

                Button(action: onShowDownloads) {
                    Text("已下载")
                        .font(PaperFont.cn(12))
                        .foregroundStyle(PaperColor.paperInk)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(PaperColor.paperField)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(PaperColor.paperFieldLine.opacity(0.8), lineWidth: 1)
                                )
                        )
                }
                .buttonStyle(.plain)
                .help("已下载列表")

                if SDDramaTarget.parse(address) != nil {
                    Button {
                        if let target = SDDramaTarget.parse(address) {
                            onOpenDrama(target)
                        }
                    } label: {
                        Text("剧集页")
                            .font(PaperFont.cn(12))
                            .foregroundStyle(PaperColor.paperCinnabar)
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("打开原生剧集详情页")
                }
            }
            .padding(.horizontal, 22)
            .frame(height: 52)
            .background(PaperColor.paper)

            Rectangle()
                .fill(PaperColor.paperHairline)
                .frame(height: 0.5)

            BrowserWebView(
                address: $address,
                command: $command,
                canGoBack: $canGoBack,
                canGoForward: $canGoForward,
                statusText: $statusText,
                downloads: downloads,
                onRouteDrama: onRouteDrama
            )
            .background(PaperColor.paperCanvas)
        }
        .background(PaperColor.paper)
    }

    private func send(_ kind: BrowserCommand.Kind) {
        command = BrowserCommand(kind: kind)
    }
}
