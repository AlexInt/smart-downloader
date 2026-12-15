import AuthenticationServices
import SwiftDownloadCore
import SwiftUI

/// iOS 和 macOS 各在 App 根持有一个模型，设置页只绑定状态和转发意图。
final class FavoriteSyncAccountViewModel: ObservableObject {
    @Published private(set) var state = SDFavoriteSyncService.State()
    @Published private(set) var appleMessage: String?

    private let prepareLocalStore: () -> Void
    private lazy var service = SDFavoriteSyncService(prepareLocalStore: prepareLocalStore) { [weak self] state in
        self?.state = state
    }

    init(prepareLocalStore: @escaping () -> Void = {}) {
        self.prepareLocalStore = prepareLocalStore
    }

    var statusText: String {
        if let appleMessage { return appleMessage }
        if let message = state.message { return message }
        switch state.phase {
        case .starting: return "正在读取同步账号…"
        case .signedOut: return "登录后可在 iPhone 和 Mac 之间同步收藏"
        case .signingIn: return "正在验证 Apple 账号…"
        case .idle: return "已使用 Apple 账号登录"
        case .syncing: return "正在同步收藏…"
        }
    }

    func sync(_ trigger: SDFavoriteSyncService.Trigger) { service.requestSync(trigger) }
    func signOut() { service.signOut() }

    func beginAppleAuthorization() { appleMessage = nil }

    func completeAppleAuthorization(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let data = credential.identityToken,
                  let token = String(data: data, encoding: .utf8), !token.isEmpty else {
                print("FAVORITE_SYNC Apple authorization missing identity token")
                appleMessage = "Apple 登录未返回身份凭证，请重试"
                return
            }
            service.signIn(identityToken: token)
        case .failure(let error):
            let code = (error as? ASAuthorizationError)?.code
            print("FAVORITE_SYNC Apple authorization failed code=\(code?.rawValue ?? -1)")
            if code != .canceled { appleMessage = "无法完成 Apple 登录，请重试" }
        }
    }
}

struct FavoriteSyncAccountView: View {
    @EnvironmentObject private var model: FavoriteSyncAccountViewModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(model.statusText)
            if model.state.isSignedIn {
                HStack(spacing: 16) {
                    Button("立即同步") { model.sync(.manual) }
                        .disabled(model.state.phase == .syncing)
                    Button("退出登录") { model.signOut() }
                }
                .buttonStyle(.borderless)
            } else if model.state.phase == .signedOut || model.state.phase == .signingIn {
                SignInWithAppleButton(.signIn) { _ in
                    model.beginAppleAuthorization()
                } onCompletion: { result in
                    DispatchQueue.main.async { model.completeAppleAuthorization(result) }
                }
                .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                .frame(maxWidth: 240)
                .frame(height: 40)
                .disabled(model.state.phase == .signingIn)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { print("FAVORITE_SYNC account settings appeared") }
    }
}
