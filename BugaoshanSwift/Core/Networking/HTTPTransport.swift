import Foundation

/// 直连 HTTP 传输（无 cookie jar；验证码/sm2_key/rest_token 等公开端点用，
/// 对应 Dart 版直接使用 package:http 的场景）。系统默认重定向行为。
protocol HTTPTransport: Sendable {
    func request(_ request: HTTPRequest) async throws -> HTTPResponse
}

struct URLSessionTransport: HTTPTransport {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = Constants.httpTimeout
        config.timeoutIntervalForResource = Constants.httpTimeout * 4
        return URLSession(configuration: config)
    }()

    func request(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = Constants.httpTimeout
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        urlRequest.httpBody = request.body

        let (data, urlResponse): (Data, URLResponse)
        do {
            (data, urlResponse) = try await Self.session.data(for: urlRequest)
        } catch let error as URLError {
            throw SCUError.service(String(localized: "网络请求失败: \(error.localizedDescription)"))
        }
        guard let http = urlResponse as? HTTPURLResponse else {
            throw SCUError.service(String(localized: "非 HTTP 响应: \(request.url.absoluteString)"))
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            headers[String(describing: key).lowercased()] = String(describing: value)
        }
        return HTTPResponse(
            statusCode: http.statusCode,
            headers: headers,
            body: data,
            finalURL: http.url ?? request.url
        )
    }
}
