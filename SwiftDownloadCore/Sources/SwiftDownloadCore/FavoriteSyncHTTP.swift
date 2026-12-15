import Foundation

struct SDFavoriteSession: Codable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Int  // Unix 秒，收藏时间戳用毫秒。
    let userID: String

    var isValid: Bool { !accessToken.isEmpty && !refreshToken.isEmpty && !userID.isEmpty && expiresAt > 0 }
}

struct SDFavoriteHTTP {
    struct Credentials: Encodable {
        let email: String
        let password: String

        // Match JavaScript String.trim() and String.length in the auth handlers.
        private static let emailWhitespace = CharacterSet(charactersIn:
            "\u{0009}\u{000A}\u{000B}\u{000C}\u{000D}\u{0020}\u{00A0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}" +
            "\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}\u{202F}\u{205F}\u{3000}\u{FEFF}")

        init?(email: String, password: String) {
            let email = email.trimmingCharacters(in: Self.emailWhitespace)
            let parts = email.unicodeScalars.split(separator: "@", omittingEmptySubsequences: false)
            guard email.utf16.count <= 320, parts.count == 2, parts.allSatisfy({ !$0.isEmpty }),
                  (6...72).contains(password.utf16.count) else { return nil }
            self.email = email
            self.password = password
        }
    }

    struct ErrorResponse: Decodable {
        let error: String
        let detail: String?
    }
    struct Refresh: Encodable { let refreshToken: String }
    struct SyncRequest: Encodable { let changes: [SDFavoriteSyncItem] }
    struct SyncResponse: Decodable { let items: [SDFavoriteSyncItem] }

    enum Failure: Error {
        case network
        case http(Int, ErrorResponse?)
        case invalidResponse
    }

    typealias Transport = (URLRequest, @escaping (Data?, URLResponse?, Error?) -> Void) -> () -> Void

    private let baseURL: URL
    private let transport: Transport

    init(baseURL: URL, transport: @escaping Transport = SDFavoriteHTTP.liveTransport) {
        self.baseURL = baseURL
        self.transport = transport
    }

    private static let session = URLSession(configuration: .ephemeral)

    static func liveTransport(_ request: URLRequest, _ completion: @escaping (Data?, URLResponse?, Error?) -> Void) -> () -> Void {
        let task = session.dataTask(with: request) { data, response, error in
            completion(data, response, error)
        }
        task.resume()
        return { task.cancel() }
    }

    func post<Body: Encodable, Response: Decodable>(_ path: String, _ body: Body, bearer: String? = nil,
                                                    completion: @escaping (Result<Response, Failure>) -> Void) -> () -> Void {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        guard let encoded = try? JSONEncoder().encode(body) else {
            completion(.failure(.invalidResponse))
            return {}
        }
        request.httpBody = encoded
        return transport(request) { data, response, error in
            guard error == nil, let response = response as? HTTPURLResponse else {
                print("FAVORITE_SYNC HTTP \(path) network failure")
                completion(.failure(.network))
                return
            }
            print("FAVORITE_SYNC HTTP \(path) status=\(response.statusCode)")
            guard response.statusCode == 200 else {
                let body = data.flatMap { try? JSONDecoder().decode(ErrorResponse.self, from: $0) }
                completion(.failure(.http(response.statusCode, body)))
                return
            }
            guard let data, let value = try? JSONDecoder().decode(Response.self, from: data) else {
                print("FAVORITE_SYNC HTTP \(path) decode failure")
                completion(.failure(.invalidResponse))
                return
            }
            completion(.success(value))
        }
    }
}
