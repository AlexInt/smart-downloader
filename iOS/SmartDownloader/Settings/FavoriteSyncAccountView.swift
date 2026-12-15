import SwiftDownloadCore
import SwiftUI

/// iOS 和 macOS 各在 App 根持有一个模型，设置页只绑定状态和转发意图。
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

struct FavoriteSyncAccountView: View {
    @EnvironmentObject private var model: FavoriteSyncAccountViewModel
    @State private var email = ""
    @State private var password = ""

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
            } else if model.state.phase == .signedOut || model.state.phase == .authenticating {
                credentialsForm
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { print("FAVORITE_SYNC account settings appeared") }
        .onDisappear { password = "" }
    }

    private var credentialsForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("邮箱", text: $email)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                #endif
            SecureField("密码", text: $password)
            HStack(spacing: 16) {
                Button("登录") { submit(.signIn) }
                Button("注册") { submit(.signUp) }
            }
            .buttonStyle(.borderless)
            .disabled(email.isEmpty || password.isEmpty)
        }
        .textFieldStyle(.roundedBorder)
        .disabled(model.state.phase == .authenticating)
    }

    private func submit(_ action: SDFavoriteSyncService.AccountAction) {
        let submittedPassword = password
        password = ""
        model.authenticate(action, email: email, password: submittedPassword)
    }
}
