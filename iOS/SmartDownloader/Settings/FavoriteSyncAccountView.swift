import SwiftDownloadCore
import SwiftUI

/// iOS 和 macOS 各在 App 根持有一个模型，「我的 → 收藏」只绑定状态和转发意图。
final class FavoriteSyncAccountViewModel: ObservableObject {
    @Published private(set) var state = SDFavoriteSyncService.State()

    private let prepareLocalStore: () -> Void
    private lazy var service = SDFavoriteSyncService(prepareLocalStore: prepareLocalStore) { [weak self] state in
        self?.state = state
    }

    init(prepareLocalStore: @escaping () -> Void = {}) {
        self.prepareLocalStore = prepareLocalStore
    }

    var statusText: String {
        if let message = state.message { return message }
        switch state.phase {
        case .starting: return "正在读取同步账号…"
        case .signedOut: return "登录后可在 iPhone 和 Mac 之间同步收藏"
        case .authenticating: return "正在验证账号…"
        case .idle: return "已登录"
        case .syncing: return "正在同步收藏…"
        }
    }

    func sync(_ trigger: SDFavoriteSyncService.Trigger) { service.requestSync(trigger) }
    func signOut() { service.signOut() }

    func authenticate(_ action: SDFavoriteSyncService.AccountAction, email: String, password: String) {
        service.authenticate(action, email: email, password: password)
    }
}

#if os(macOS)
private typealias FavoriteSyncColor = PaperColor
private typealias FavoriteSyncFont = PaperFont
#else
private typealias FavoriteSyncColor = DWColor
private typealias FavoriteSyncFont = DWFont
#endif

struct FavoriteSyncAccountView: View {
    @EnvironmentObject private var model: FavoriteSyncAccountViewModel
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("收藏云同步")
                        .font(FavoriteSyncFont.serif(15, .semibold))
                        .foregroundStyle(FavoriteSyncColor.paperInk)
                    Text(model.statusText)
                        .font(FavoriteSyncFont.cn(12))
                        .foregroundStyle(FavoriteSyncColor.paperInkSub)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if model.state.isSignedIn {
                    actionButton("立即同步", prominent: true) { model.sync(.manual) }
                        .disabled(model.state.phase == .syncing)
                        .opacity(model.state.phase == .syncing ? 0.45 : 1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            if !model.state.isSignedIn,
               (model.state.phase == .signedOut || model.state.phase == .authenticating) {
                credentialsForm
            }
        }
        .padding(16)
        .frame(maxWidth: 480, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(FavoriteSyncColor.paperCanvas)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(FavoriteSyncColor.paperRule, lineWidth: 0.5)
        }
        .onAppear { print("FAVORITE_SYNC account favorites appeared") }
        .onDisappear { password = "" }
    }

    private var credentialsForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("", text: $email,
                      prompt: Text("邮箱").foregroundColor(FavoriteSyncColor.paperFaint))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                #endif
                .modifier(FavoriteSyncFieldStyle())
            SecureField("", text: $password,
                        prompt: Text("密码").foregroundColor(FavoriteSyncColor.paperFaint))
                .modifier(FavoriteSyncFieldStyle())
            HStack(spacing: 10) {
                actionButton("登录", prominent: true) { submit(.signIn) }
                actionButton("注册") { submit(.signUp) }
            }
            .disabled(!canSubmit)
            .opacity(canSubmit ? 1 : 0.45)
        }
        .disabled(model.state.phase == .authenticating)
    }

    private var canSubmit: Bool {
        !email.isEmpty && !password.isEmpty && model.state.phase != .authenticating
    }

    private func actionButton(_ title: String, prominent: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(FavoriteSyncFont.cn(12, .medium))
                .foregroundStyle(prominent ? FavoriteSyncColor.paper : FavoriteSyncColor.paperInk)
                .padding(.horizontal, 16)
                .frame(minWidth: 64, minHeight: 36)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(prominent ? FavoriteSyncColor.paperInk : FavoriteSyncColor.paperField)
                )
                .overlay {
                    if !prominent {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(FavoriteSyncColor.paperFieldLine.opacity(0.8), lineWidth: 1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func submit(_ action: SDFavoriteSyncService.AccountAction) {
        let submittedPassword = password
        password = ""
        model.authenticate(action, email: email, password: submittedPassword)
    }
}

private struct FavoriteSyncFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(FavoriteSyncFont.cn(13))
            .foregroundStyle(FavoriteSyncColor.paperInk)
            .tint(FavoriteSyncColor.paperCinnabar)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(FavoriteSyncColor.paperField)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(FavoriteSyncColor.paperFieldLine.opacity(0.8), lineWidth: 1)
            }
    }
}
