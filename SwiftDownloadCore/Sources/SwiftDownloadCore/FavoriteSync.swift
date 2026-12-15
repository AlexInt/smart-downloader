import Foundation

/// 每个 App 持有一个实例。认证、网络结果与 SQLite 同步写入在同一串行队列上排序。
public final class SDFavoriteSyncService {
    public struct State: Equatable {
        public enum Phase { case starting, signedOut, authenticating, idle, syncing }

        public let phase: Phase
        public let message: String?
        public var isSignedIn: Bool { phase == .idle || phase == .syncing }

        public init(phase: Phase = .starting, message: String? = nil) {
            self.phase = phase
            self.message = message
        }
    }

    public enum Trigger: String { case launch, foreground, manual }
    public enum AccountAction: String { case signIn = "signin", signUp = "signup" }

    private let dbURL: URL
    private let http: SDFavoriteHTTP
    private let store: SDFavoriteSessionStore
    private let prepareLocalStore: () -> Void
    private let now: () -> Date
    private let debounceDelay: TimeInterval
    private let onStateChange: (State) -> Void
    private let queue = DispatchQueue(label: "smartdownloader.favorite-sync", qos: .utility)
    private var mutationObserver: NSObjectProtocol?

    private var session: SDFavoriteSession?
    private var state = State()
    private var hasRestoredSession = false
    private var didLaunch = false
    private var generation = 0
    private var pending = false
    private var debounce: DispatchWorkItem?
    private var cancelRequest: (() -> Void)?

    public convenience init(prepareLocalStore: @escaping () -> Void = {}, onStateChange: @escaping (State) -> Void) {
        let service = Bundle.main.bundleIdentifier ?? "com.firefish.smartdownloader"
        self.init(dbURL: SDDramaDatabase.dbURL(),
                  http: SDFavoriteHTTP(baseURL: URL(string: "https://smart-downloader-jimmylws-projects.vercel.app")!),
                  store: SDFavoriteKeychain(service: "\(service).favorite-sync"),
                  prepareLocalStore: prepareLocalStore, onStateChange: onStateChange)
    }

    init(dbURL: URL, http: SDFavoriteHTTP, store: SDFavoriteSessionStore,
         prepareLocalStore: @escaping () -> Void = {}, now: @escaping () -> Date = Date.init,
         debounceDelay: TimeInterval = 1, onStateChange: @escaping (State) -> Void) {
        self.dbURL = dbURL
        self.http = http
        self.store = store
        self.prepareLocalStore = prepareLocalStore
        self.now = now
        self.debounceDelay = debounceDelay
        self.onStateChange = onStateChange
        mutationObserver = NotificationCenter.default.addObserver(forName: SDDramaFavorites.didMutate, object: nil,
                                                                  queue: nil) { [weak self] notice in
            guard let self, notice.object as? URL == self.dbURL else { return }
            self.queue.async { self.scheduleMutationSync() }
        }
    }

    deinit {
        if let mutationObserver { NotificationCenter.default.removeObserver(mutationObserver) }
        debounce?.cancel()
        cancelRequest?()
    }

    public func requestSync(_ trigger: Trigger) {
        queue.async {
            if trigger == .launch {
                guard !self.didLaunch else { return }
                self.didLaunch = true
            }
            self.restoreSessionIfNeeded()
            self.debounce?.cancel()
            self.debounce = nil
            self.enqueueSync(reason: trigger.rawValue)
        }
    }

    public func authenticate(_ action: AccountAction, email: String, password: String) {
        let credentials = SDFavoriteHTTP.Credentials(email: email, password: password)
        queue.async {
            self.restoreSessionIfNeeded()
            self.invalidateRequests()
            guard let credentials else {
                self.publishAccountState("请输入有效的邮箱地址和长度为 6 至 72 的密码")
                return
            }
            self.publish(.authenticating, "正在\(action.title)…")
            self.post("api/auth/\(action.rawValue)", credentials) {
                (result: Result<SDFavoriteSession, SDFavoriteHTTP.Failure>) in
                switch result {
                case .success(let session) where session.isValid:
                    self.prepareLocalStore()
                    guard SDDramaFavorites.prepareForSync(at: SDFavoriteTime.milliseconds(self.now()),
                                                         seedActive: true, dbURL: self.dbURL) else {
                        self.publishAccountState("无法读取本地收藏，请重试")
                        return
                    }
                    guard self.save(session) else {
                        self.publishAccountState("无法保存登录状态，请重试")
                        return
                    }
                    self.beginSync(session)
                case .success:
                    self.publishAccountState("\(action.title)收到无效响应，请重试")
                case .failure(let failure):
                    self.publishAccountState(failure.accountMessage(for: action))
                }
            }
        }
    }

    public func signOut() {
        queue.async {
            self.invalidateRequests()
            do {
                try self.store.remove()
                self.hasRestoredSession = true
                self.session = nil
                print("FAVORITE_SYNC signed out")
                self.publish(.signedOut)
            } catch {
                print("FAVORITE_SYNC Keychain remove failed")
                self.publishAccountState("退出登录失败，请重试")
            }
        }
    }

    private func restoreSessionIfNeeded() {
        guard !hasRestoredSession else { return }
        do {
            let saved = try store.load()
            hasRestoredSession = true
            session = saved.flatMap { $0.isValid ? $0 : nil }
            print("FAVORITE_SYNC restored signedIn=\(session != nil)")
            publishAccountState(nil)
        } catch {
            print("FAVORITE_SYNC Keychain read failed")
            publish(.signedOut, "无法读取登录状态，请重新登录")
        }
    }

    private func scheduleMutationSync() {
        guard session != nil else { return }
        debounce?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.debounce = nil
            self?.enqueueSync(reason: "mutation")
        }
        debounce = item
        queue.asyncAfter(deadline: .now() + debounceDelay, execute: item)
    }

    private func enqueueSync(reason: String) {
        guard let session, state.phase != .authenticating else {
            print("FAVORITE_SYNC trigger=\(reason) skipped phase=\(state.phase)")
            return
        }
        if state.phase == .syncing {
            pending = true
            print("FAVORITE_SYNC trigger=\(reason) pending")
            return
        }
        print("FAVORITE_SYNC trigger=\(reason) start")
        beginSync(session)
    }

    private func beginSync(_ session: SDFavoriteSession) {
        publish(.syncing)
        if Double(session.expiresAt) - now().timeIntervalSince1970 < 60 {
            print("FAVORITE_SYNC refresh before sync")
            refresh(session) { self.readAndSend($0) }
        } else {
            readAndSend(session)
        }
    }

    private func readAndSend(_ session: SDFavoriteSession) {
        prepareLocalStore()
        guard SDDramaFavorites.prepareForSync(at: SDFavoriteTime.milliseconds(now()), seedActive: false, dbURL: dbURL),
              let changes = SDDramaFavorites.pendingChanges(dbURL: dbURL) else {
            finish("无法读取本地收藏，请重试")
            return
        }
        send(changes[...], session: session, canRetryUnauthorized: true)
    }

    private func send(_ changes: ArraySlice<SDFavoriteSyncItem>, session: SDFavoriteSession, canRetryUnauthorized: Bool) {
        // 后端限制 1000 行及 2 MiB。350 条在字段达到长度上限且 JSON 转义时也低于字节限制。
        let batch = Array(changes.prefix(350))
        print("FAVORITE_SYNC push count=\(batch.count)")
        post("api/favorites/sync", SDFavoriteHTTP.SyncRequest(changes: batch), bearer: session.accessToken) {
            (result: Result<SDFavoriteHTTP.SyncResponse, SDFavoriteHTTP.Failure>) in
            switch result {
            case .success(let response):
                guard let changed = SDDramaFavorites.applyServerItems(response.items, sent: batch, dbURL: self.dbURL) else {
                    self.finish("无法保存同步结果，请重试")
                    return
                }
                if changed {
                    let dbURL = self.dbURL
                    DispatchQueue.main.async { NotificationCenter.default.post(name: SDDramaFavorites.didApplySync, object: dbURL) }
                }
                let remainder = changes.dropFirst(batch.count)
                if remainder.isEmpty { self.finish("收藏已同步") }
                else { self.send(remainder, session: session, canRetryUnauthorized: canRetryUnauthorized) }
            case .failure(.http(401, _)) where canRetryUnauthorized:
                print("FAVORITE_SYNC sync unauthorized → refresh and retry")
                self.refresh(session) { self.send(changes, session: $0, canRetryUnauthorized: false) }
            case .failure(.http(401, _)):
                self.expireSession()
            case .failure(let failure):
                self.finish(failure.userMessage(action: "收藏同步"))
            }
        }
    }

    private func refresh(_ previous: SDFavoriteSession, resume: @escaping (SDFavoriteSession) -> Void) {
        post("api/auth/refresh", SDFavoriteHTTP.Refresh(refreshToken: previous.refreshToken)) {
            (result: Result<SDFavoriteSession, SDFavoriteHTTP.Failure>) in
            switch result {
            case .success(let refreshed) where refreshed.isValid && refreshed.userID == previous.userID:
                guard self.save(refreshed) else {
                    // Refresh token 可能已轮换。保留本进程收到的新 token，让下次触发能够重存或继续刷新。
                    self.session = refreshed
                    self.finish("无法保存续期后的登录状态，请重新登录")
                    return
                }
                resume(refreshed)
            case .success, .failure(.http(401, _)):
                self.expireSession()
            case .failure(let failure):
                self.finish(failure.userMessage(action: "登录续期"))
            }
        }
    }

    private func post<Body: Encodable, Response: Decodable>(
        _ path: String, _ body: Body, bearer: String? = nil,
        completion: @escaping (Result<Response, SDFavoriteHTTP.Failure>) -> Void
    ) {
        let generation = self.generation
        cancelRequest = http.post(path, body, bearer: bearer) { result in
            self.queue.async {
                guard self.generation == generation else {
                    print("FAVORITE_SYNC ignored response from previous account lifecycle")
                    return
                }
                self.cancelRequest = nil
                completion(result)
            }
        }
    }

    private func invalidateRequests() {
        generation += 1
        cancelRequest?()
        cancelRequest = nil
        debounce?.cancel()
        debounce = nil
        pending = false
    }

    private func expireSession() {
        invalidateRequests()
        do {
            try store.remove()
            session = nil
            publish(.signedOut, "登录已失效，请重新登录")
        } catch {
            print("FAVORITE_SYNC Keychain remove expired session failed")
            publishAccountState("登录已失效，请退出后重新登录")
        }
    }

    private func save(_ session: SDFavoriteSession) -> Bool {
        do {
            try store.save(session)
            self.session = session
            hasRestoredSession = true
            return true
        } catch {
            print("FAVORITE_SYNC Keychain save failed")
            return false
        }
    }

    private func finish(_ message: String) {
        publishAccountState(message)
        if pending {
            pending = false
            enqueueSync(reason: "pending")
        }
    }

    private func publishAccountState(_ message: String?) {
        publish(session == nil ? .signedOut : .idle, message)
    }

    private func publish(_ phase: State.Phase, _ message: String? = nil) {
        state = State(phase: phase, message: message)
        let snapshot = state
        let onStateChange = self.onStateChange
        DispatchQueue.main.async { onStateChange(snapshot) }
    }
}

private extension SDFavoriteSyncService.AccountAction {
    var title: String { self == .signIn ? "登录" : "注册" }
}

private extension SDFavoriteHTTP.Failure {
    func accountMessage(for action: SDFavoriteSyncService.AccountAction) -> String {
        guard case .http(let status, let response) = self else { return userMessage(action: action.title) }
        if let detail = response?.detail, !detail.isEmpty { return detail }
        switch (status, response?.error) {
        case (403, "email_confirmation_required"):
            return "请先确认邮箱，再回来登录"
        case (409, "email_taken"):
            return "此邮箱已注册，请直接登录"
        case (401, "sign_in_failed"):
            return "邮箱或密码不正确"
        case (400, "bad_request"):
            return "请输入有效的邮箱地址和长度为 6 至 72 的密码"
        case (400, "signup_failed"):
            return "注册失败，请检查邮箱和密码后重试"
        default:
            return userMessage(action: action.title)
        }
    }

    func userMessage(action: String) -> String {
        switch self {
        case .network: return "\(action)失败，请检查网络后重试"
        case .http(let status, _): return "\(action)失败（HTTP \(status)），请重试"
        case .invalidResponse: return "\(action)收到无效响应，请重试"
        }
    }
}
