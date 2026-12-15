import Foundation

// MARK: - 浏览页快捷站点（Mac；与 iOS QuickLink / QuickLinkStore 同口径）

struct MacQuickLink: Identifiable, Codable, Equatable, Hashable {
    var id = UUID()
    var name: String
    var url: String

    init(name: String, url: String, id: UUID = UUID()) {
        self.id = id
        self.name = name
        self.url = url
    }
}

struct MacQuickLinkStore {
    private let defaults: UserDefaults
    private static let storageKey = "Settings.quickLinks"
    private static let defaultIDKey = "Settings.defaultQuickLinkID"
    /// 与 iOS 同一份内置默认（🍎 apple.com）
    static let defaultLinks: [MacQuickLink] = [MacQuickLink(name: "🍎", url: "https://www.apple.com/")]

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> [MacQuickLink] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let links = try? JSONDecoder().decode([MacQuickLink].self, from: data) else {
            return Self.defaultLinks
        }
        return links
    }

    func save(_ links: [MacQuickLink]) {
        guard let data = try? JSONEncoder().encode(links) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    var hasConfiguredDefault: Bool { defaults.object(forKey: Self.defaultIDKey) != nil }

    var defaultID: UUID? {
        get {
            guard let raw = defaults.string(forKey: Self.defaultIDKey) else { return nil }
            return raw.isEmpty ? nil : UUID(uuidString: raw)
        }
        nonmutating set {
            defaults.set(newValue?.uuidString ?? "", forKey: Self.defaultIDKey)
        }
    }

    var isDefaultConfigured: Bool { hasConfiguredDefault }

    /// 当前生效默认：没点过→第一项；显式取消→nil；选中但条目已删→nil
    func resolvedDefaultID(in links: [MacQuickLink]) -> UUID? {
        if !hasConfiguredDefault { return links.first?.id }
        guard let id = defaultID else { return nil }
        return links.contains(where: { $0.id == id }) ? id : nil
    }

    func resetDefaults() {
        save(Self.defaultLinks)
        defaults.removeObject(forKey: Self.defaultIDKey)
    }
}
