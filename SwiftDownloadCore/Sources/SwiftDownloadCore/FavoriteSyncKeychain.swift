import Foundation
import Security

protocol SDFavoriteSessionStore {
    func load() throws -> SDFavoriteSession?
    func save(_ session: SDFavoriteSession) throws
    func remove() throws
}

struct SDFavoriteKeychain: SDFavoriteSessionStore {
    private struct Failure: Error { let status: OSStatus }
    private let service: String

    init(service: String) { self.service = service }

    private var identity: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "favorites-session"]
    }

    func load() throws -> SDFavoriteSession? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(SDFavoriteSession.self, from: data)
    }

    func save(_ session: SDFavoriteSession) throws {
        let data = try JSONEncoder().encode(session)
        let values = [kSecValueData as String: data]
        let updated = SecItemUpdate(identity as CFDictionary, values as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw Failure(status: updated) }
        var item = identity
        item[kSecValueData as String] = data
        #if os(iOS)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove() throws {
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
