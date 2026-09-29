import Foundation

/// 电费守护服务端 API 客户端（对应 docs/server-design.md 第 5 节 v1 接口）。
/// 无状态：令牌由 GuardianManager 持有，这里只管编解码与传输。
struct GuardianClient {

    /// 服务器地址（默认官方部署，可在设置里改为自建）
    let baseURL: URL
    let token: String?
    let session: URLSession

    init(baseURL: URL, token: String? = nil, session: URLSession? = nil) {
        self.baseURL = baseURL
        self.token = token
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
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

        var errorDescription: String? {
            switch self {
            case .invalidResponse: "守护服务响应异常"
            case .server(let msg): msg
            case .unauthorized: "守护服务登录已失效，请重新登录"
            case .notConfigured: "未配置守护服务器地址"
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

    private func requireToken() throws -> String {
        guard let token else { throw GuardianError.unauthorized }
        return token
    }

    private func requestVoid(path: String, method: String, body: [String: Any]?) async throws {
        let _: IgnoredBody = try await request(path: path, method: method, body: body)
    }

    /// 空对象响应（服务端统一 {"ok":true}）
    private struct IgnoredBody: Codable {}

    private func request<Response: Decodable>(
        path: String, method: String, body: [String: Any]?
    ) async throws -> Response {
        guard var components = URLComponents(url: baseURL.appendingPathComponent(path),
                                             resolvingAgainstBaseURL: false) else {
            throw GuardianError.notConfigured
        }
        // query 已在 path 里拼接，保留原样
        if let q = URL(string: path)?.query {
            components.query = q
        }
        guard let url = components.url else { throw GuardianError.notConfigured }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 15
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await session.data(for: request)
        guard let http = resp as? HTTPURLResponse else { throw GuardianError.invalidResponse }
        if http.statusCode == 401 { throw GuardianError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? JSONDecoder().decode(ErrorResponse.self, from: data).error)
                ?? "守护服务错误 (HTTP \(http.statusCode))"
            throw GuardianError.server(msg)
        }
        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw GuardianError.invalidResponse
        }
    }

}
