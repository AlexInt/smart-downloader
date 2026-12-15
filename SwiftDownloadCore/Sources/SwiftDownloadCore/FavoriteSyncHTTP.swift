import Foundation

struct SDFavoriteSession: Codable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Int  // Unix 秒，收藏时间戳用毫秒。
    let userID: String

    var isValid: Bool { !accessToken.isEmpty && !refreshToken.isEmpty && !userID.isEmpty && expiresAt > 0 }
}

struct SDFavoriteHTTP {
    struct AppleLogin: Encodable { let identityToken: String }
    struct Refresh: Encodable { let refreshToken: String }
    struct SyncRequest: Encodable { let changes: [SDFavoriteSyncItem] }
    struct SyncResponse: Decodable { let items: [SDFavoriteSyncItem] }

    enum Failure: Error {
        case network
        case http(Int)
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
                completion(.failure(.http(response.statusCode)))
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
