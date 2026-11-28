import SwiftUI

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
/// 网页里只保留「候选流选择 + 下载按钮」的轻量浮层，导航不再由 JS 画。
struct BrowserView: View {
    @Binding var address: String
    @Binding var command: BrowserCommand?
    @Binding var canGoBack: Bool
    @Binding var canGoForward: Bool
    @Binding var statusText: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { command = BrowserCommand(kind: .back) } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!canGoBack)
                .help("后退")

                Button { command = BrowserCommand(kind: .forward) } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!canGoForward)
                .help("前进")

                Button { command = BrowserCommand(kind: .reload) } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("刷新")

                TextField("输入网址", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { send(.go(address)) }

                if !statusText.isEmpty {
                    Text(statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 220, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()
            BrowserWebView(
                address: $address,
                command: $command,
                canGoBack: $canGoBack,
                canGoForward: $canGoForward,
                statusText: $statusText
            )
        }
    }

    private func send(_ kind: BrowserCommand.Kind) {
        command = BrowserCommand(kind: kind)
    }
}
