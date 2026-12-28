import Foundation
import Combine

public typealias NetworkResponse = (data: Data, code: Int, httpResponse: HTTPURLResponse?, request: URLRequest)

open class NetworkManager: Loggable {
    public var defaultLoggingTag: LogTag { .unnamed }
    private static let requestTimeout: Double = 10
    private let session: URLSession

    init(session: URLSession? = nil) {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = Self.requestTimeout
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["Store-Published": "Apple", "User-Agent": "mobileApp iOS"]
        self.session = session ?? URLSession(configuration: configuration)
    }

    public enum Method: String {
        case OPTIONS, GET, HEAD, POST, PUT, PATCH, DELETE, TRACE, CONNECT
    }

    func request(url: URL, method: Method, body: (any Encodable)? = nil,
                 params: [String: Any]? = nil, headers: [String: String]? = nil) -> AnyPublisher<NetworkResponse, Error> {
        do {
            let request = try createRequest(url: url, method: method, params: params, body: body, headers: headers)
            // Do not write tokens, passwords or request bodies to diagnostics.
            log(.debug, "Request \(method.rawValue) \(url.host ?? "invalid host")\(url.path)")
            return session.dataTaskPublisher(for: request).tryMap { data, response in
                let http = response as? HTTPURLResponse
                let code = http?.statusCode ?? -1
                guard (200..<300).contains(code) else { throw AppError.network(statusCode: code) }
                return NetworkResponse(data, code, http, request)
            }.eraseToAnyPublisher()
        } catch {
            return Fail(error: error).eraseToAnyPublisher()
        }
    }

    func createRequest(url: URL, method: Method, params: [String: Any]?, body: (any Encodable)?,
                       headers: [String: String]?) throws -> URLRequest {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty else { throw URLError(.badURL) }
        var queryItems: [URLQueryItem] = []
        for (key, value) in params ?? [:] {
            if let array = value as? [Any] {
                queryItems.append(contentsOf: array.map { URLQueryItem(name: key + "[]", value: String(describing: $0)) })
            } else if !(value is [String: Any]) {
                queryItems.append(URLQueryItem(name: key, value: String(describing: value)))
            }
        }
        if !queryItems.isEmpty {
            var additions = URLComponents()
            additions.queryItems = queryItems
            // Form-query parsers treat '+' as space; preserve literal plus signs in new values.
            let appended = additions.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") ?? ""
            components.percentEncodedQuery = [components.percentEncodedQuery, appended]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "&")
        }
        guard let requestURL = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: requestURL, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: Self.requestTimeout)
        request.allHTTPHeaderFields = headers
        request.httpMethod = method.rawValue
        request.httpShouldHandleCookies = false
        if let body { request.httpBody = try JSONEncoder().encode(body) }
        return request
    }
}

extension URLRequest {
    public var curl: String {
        // Preserve this diagnostic interface without exposing authentication or bodies.
        "curl -X \(httpMethod ?? "GET") '\(url?.scheme ?? "https")://\(url?.host ?? "")\(url?.path ?? "")'"
    }
}
