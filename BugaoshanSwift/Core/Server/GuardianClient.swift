import Foundation

/// 电费守护服务端 API 客户端（对应 docs/server-design.md 第 5 节 v1 接口）。
/// 无状态：令牌由 GuardianManager 持有，这里只管编解码与传输。
struct GuardianClient: Sendable {

    /// 服务器地址（默认官方部署，可在设置里改为自建）
    let baseURL: URL
    let token: String?
    let session: URLSession

    /// 单次请求超时（秒）：电费接口 15 秒；创高登录/启动要同步走完上游请求，调用方传更长的值
    let timeout: TimeInterval

    init(baseURL: URL, token: String? = nil, session: URLSession? = nil, timeout: TimeInterval = 15) {
        self.baseURL = baseURL
        self.token = token
        self.timeout = timeout
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - 模型

    struct Status: Codable, Equatable {
        var active: Bool
        var watchConfigured: Bool
        var credentialsSet: Bool
        var lastSampleTs: Int64?
        var lastError: String?
        var sessionState: String
        var threshold: Double
        /// 轮询周期（毫秒），客户端据此判定云端新鲜度；缺省按 1h 处理
        var pollIntervalMs: Int64?

        enum CodingKeys: String, CodingKey {
            case active
            case watchConfigured = "watch_configured"
            case credentialsSet = "credentials_set"
            case lastSampleTs = "last_sample_ts"
            case lastError = "last_error"
            case sessionState = "session_state"
            case threshold
            case pollIntervalMs = "poll_interval_ms"
        }
    }

    struct SamplesResponse: Codable {
        var samples: [CloudSample]
        var serverTime: Int64

        enum CodingKeys: String, CodingKey {
            case samples
            case serverTime = "server_time"
        }
    }

    struct CloudSample: Codable, Equatable {
        var roomKey: String
        var type: Int
        var ts: Int64
        var balance: Double
        var price: Double

        enum CodingKeys: String, CodingKey {
            case roomKey = "room_key"
            case type, ts, balance, price
        }
    }

    struct ErrorResponse: Codable {
        var error: String
    }

    // MARK: - 错误

    enum GuardianError: LocalizedError, Equatable {
        case invalidResponse
        case server(String)
        case unauthorized
        case notConfigured
        /// 传输层失败（TLS/DNS/超时）：附诊断提示（常见根因是设备代理拦截自建服务器）
        case transport(String)
        /// 端点不存在（404 且不是服务端 JSON 错误体）：服务器镜像早于该功能
        case unsupported

        var errorDescription: String? {
            switch self {
            case .invalidResponse: "守护服务响应异常"
            case .server(let msg): msg
            case .unauthorized: "守护服务登录已失效，请重新登录"
            case .notConfigured: "未配置守护服务器地址"
            case .transport(let msg): msg
            case .unsupported: "守护服务器版本过旧，不支持该功能，请更新服务器镜像"
            }
        }
    }

    // MARK: - 端点

    /// 上传统一认证凭据（信封加密由服务端完成；TLS 传输）
    func putCredentials(scuUsername: String, scuPassword: String) async throws {
        let body: [String: Any] = ["scu_username": scuUsername, "scu_password": scuPassword]
        try await requestVoid(path: "/v1/watch/credentials", method: "PUT", body: body)
    }

    struct WatchConfig {
        var cusNo: String
        var cusName: String
        var schoolCode: String
        var schoolName: String
        var regCode: String
        var regName: String
        var unitCode: String
        var unitName: String
        var roomNo: String
        var types: [Int]
        var thresholdYuan: Double
    }

    /// 上传守护配置（房间绑定 + 阈值）
    func putWatch(_ config: WatchConfig) async throws {
        let body: [String: Any] = [
            "cus_no": config.cusNo,
            "cus_name": config.cusName,
            "school_code": config.schoolCode,
            "school_name": config.schoolName,
            "reg_code": config.regCode,
            "reg_name": config.regName,
            "unit_code": config.unitCode,
            "unit_name": config.unitName,
            "room_no": config.roomNo,
            "types": config.types,
            "threshold_yuan": config.thresholdYuan,
        ]
        try await requestVoid(path: "/v1/watch", method: "PUT", body: body)
    }

    /// 增量拉取云端样本（since 为该维度已有最大 ts）
    func getSamples(type: Int, since: Int64) async throws -> SamplesResponse {
        try await request(
            path: "/v1/samples?type=\(type)&since=\(since)", method: "GET", body: nil)
    }

    /// 守护状态
    func getStatus() async throws -> Status {
        try await request(path: "/v1/status", method: "GET", body: nil)
    }

    /// 绑定 APNs 设备令牌
    func putApnsToken(_ deviceToken: String) async throws {
        let body: [String: Any] = ["token": deviceToken]
        try await requestVoid(path: "/v1/devices/apns", method: "POST", body: body)
    }

    /// 删除守护服务上的全部数据（凭据/样本/配置）
    func deleteAccount() async throws {
        try await requestVoid(path: "/v1/account", method: "DELETE", body: nil)
    }

    // MARK: - 传输

    /// 传输错误 → 带诊断提示的文案。
    /// TLS 失败最常见根因：设备代理/VPN 拦截与自建服务器的连接，或国内服务器
    /// 域名未备案被运营商/云厂商拦截 80/443（过渡方案：非标端口 8443）。
    static func transportHint(_ error: URLError) -> String {
        let base = "连接守护服务器失败"
        switch error.code {
        case .secureConnectionFailed, .serverCertificateUntrusted, .clientCertificateRejected:
            return base + "（安全连接被拒）。请检查：①设备是否开启代理/VPN（需为该域名配直连）；②域名是否完成 ICP 备案（未备案会被拦截 80/443，可尝试带 8443 端口的地址）；③换蜂窝网络重试"
        case .cannotFindHost:
            return base + "（无法解析域名）。请检查服务器地址拼写与网络"
        case .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet:
            return base + "（无法建立连接）。请检查网络与服务器端口是否可达"
        case .timedOut:
            return base + "（超时）。请检查网络或稍后重试"
        default:
            return base + "：" + error.localizedDescription
        }
    }

    private func requireToken() throws -> String {
        guard let token else { throw GuardianError.unauthorized }
        return token
    }

    private func requestVoid(path: String, method: String, body: [String: Any]?) async throws {
        let _: IgnoredBody = try await request(path: path, method: method, body: body)
    }

    /// 空对象响应（服务端统一 {"ok":true}）
    struct IgnoredBody: Codable {}

    private func request<Response: Decodable>(
        path: String, method: String, body: [String: Any]?
    ) async throws -> Response {
        let data = try await perform(
            path: path, method: method,
            body: try body.map { try JSONSerialization.data(withJSONObject: $0) },
            contentType: body == nil ? nil : "application/json")
        return try decode(data)
    }

    /// 发送请求并校验状态码，返回响应体（创高接口扩展同样走这里）。
    /// headers 为附加请求头（如 Idempotency-Key）
    func perform(
        path: String, method: String, body: Data? = nil, contentType: String? = nil,
        headers: [String: String] = [:]
    ) async throws -> Data {
        // RFC 3986 相对解析（path 可含 query，如 "/v1/samples?type=1&since=0"）。
        // 不能用 appendingPathComponent：它会把 "?" 百分号编码进路径
        guard let url = URL(string: path, relativeTo: baseURL)?.absoluteURL else {
            throw GuardianError.notConfigured
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let contentType {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body
        let data: Data
        let resp: URLResponse
        do {
            (data, resp) = try await session.data(for: request)
        } catch let error as URLError {
            throw GuardianError.transport(Self.transportHint(error))
        }
        guard let http = resp as? HTTPURLResponse else { throw GuardianError.invalidResponse }
        if http.statusCode == 401 { throw GuardianError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            if let msg = try? JSONDecoder().decode(ErrorResponse.self, from: data).error {
                throw GuardianError.server(msg)
            }
            // 路由未注册时 Go ServeMux 回纯文本 404：旧镜像没有该功能
            if http.statusCode == 404 { throw GuardianError.unsupported }
            throw GuardianError.server("守护服务错误 (HTTP \(http.statusCode))")
        }
        return data
    }

    func decode<Response: Decodable>(_ data: Data) throws -> Response {
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw GuardianError.invalidResponse
        }
    }

}
