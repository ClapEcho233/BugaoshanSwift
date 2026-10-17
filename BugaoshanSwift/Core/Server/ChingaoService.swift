import Foundation

/// 创高守护接口（/v1/chingao/*，同一守护服务器与设备连接凭证）。
/// 抽成协议：页面状态机不依赖网络，Debug 构建可换成内存模拟服务截图验证
protocol ChingaoService: Sendable {
    func chingaoStatus() async throws -> ChingaoStatus
    /// 服务端先登录验证再信封加密保存；返回创高账号资料
    func putChingaoCredentials(username: String, password: String) async throws -> ChingaoUserInfo
    func chingaoFields() async throws -> [ChingaoField]
    func chingaoRoutes() async throws -> [ChingaoRoute]
    func uploadChingaoRoute(name: String, coordinateSystem: String, fileName: String, data: Data) async throws -> ChingaoRoute
    func deleteChingaoRoute(id: String) async throws
    func putChingaoConfig(_ config: ChingaoConfig) async throws
    /// 同一次启动的超时重试必须沿用同一幂等键；返回的任务仍需检查 state（准备失败也是 202）
    func startChingaoRun(idempotencyKey: String) async throws -> ChingaoRun
    func chingaoRuns(limit: Int) async throws -> [ChingaoRun]
    func chingaoRun(id: String) async throws -> ChingaoRun
    func cancelChingaoRun(id: String) async throws -> ChingaoRun
    /// 只查询入库结果（必要时补传传感器），不会重新保存成绩
    func reconcileChingaoRun(id: String) async throws -> ChingaoRun
    func chingaoRecords() async throws -> [ChingaoRecord]
    func chingaoTermTotal() async throws -> [ChingaoTermStat]
    /// 清空创高凭据、配置、路线与任务（电费守护数据保留）
    func clearChingao() async throws
}

extension GuardianClient: ChingaoService {

    private struct DataEnvelope<T: Decodable>: Decodable { var data: T }
    private struct InfoEnvelope: Decodable { var info: ChingaoUserInfo }
    private struct RoutesEnvelope: Decodable { var routes: [ChingaoRoute] }
    private struct RunsEnvelope: Decodable { var runs: [ChingaoRun] }
    private struct TotalEnvelope: Decodable { var datas: [ChingaoTermStat]? }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try decode(try await perform(path: path, method: "GET"))
    }

    private func sendJSON<Body: Encodable, T: Decodable>(_ path: String, method: String, body: Body) async throws -> T {
        try decode(try await perform(
            path: path, method: method, body: try JSONEncoder().encode(body),
            contentType: "application/json"))
    }

    func chingaoStatus() async throws -> ChingaoStatus {
        try await get("/v1/chingao/status")
    }

    func putChingaoCredentials(username: String, password: String) async throws -> ChingaoUserInfo {
        let envelope: InfoEnvelope = try await sendJSON(
            "/v1/chingao/credentials", method: "PUT",
            body: ["username": username, "password": password])
        return envelope.info
    }

    func chingaoFields() async throws -> [ChingaoField] {
        let envelope: DataEnvelope<[ChingaoField]> = try await get("/v1/chingao/fields")
        return envelope.data
    }

    func chingaoRoutes() async throws -> [ChingaoRoute] {
        let envelope: RoutesEnvelope = try await get("/v1/chingao/routes")
        return envelope.routes
    }

    /// multipart：name、coordinate_system、file（服务端按文件扩展名判断 KML/GPX，≤8 MiB）
    func uploadChingaoRoute(name: String, coordinateSystem: String, fileName: String, data: Data) async throws -> ChingaoRoute {
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        func append(_ text: String) { body.append(Data(text.utf8)) }
        for (key, value) in [("name", name), ("coordinate_system", coordinateSystem)] {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
        }
        // 文件名只用于服务端取扩展名；去掉引号/换行，避免破坏分段头
        let safeName = fileName.filter { $0 != "\"" && !$0.isNewline }
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n")
        append("Content-Type: application/octet-stream\r\n\r\n")
        body.append(data)
        append("\r\n--\(boundary)--\r\n")
        return try decode(try await perform(
            path: "/v1/chingao/routes", method: "POST", body: body,
            contentType: "multipart/form-data; boundary=\(boundary)"))
    }

    func deleteChingaoRoute(id: String) async throws {
        let _: IgnoredBody = try decode(try await perform(path: "/v1/chingao/routes/\(Self.pathSegment(id))", method: "DELETE"))
    }

    func putChingaoConfig(_ config: ChingaoConfig) async throws {
        let _: IgnoredBody = try await sendJSON("/v1/chingao/config", method: "PUT", body: config)
    }

    func startChingaoRun(idempotencyKey: String) async throws -> ChingaoRun {
        try decode(try await perform(
            path: "/v1/chingao/runs", method: "POST", headers: ["Idempotency-Key": idempotencyKey]))
    }

    func chingaoRuns(limit: Int) async throws -> [ChingaoRun] {
        let envelope: RunsEnvelope = try await get("/v1/chingao/runs?limit=\(min(max(limit, 1), 100))")
        return envelope.runs
    }

    func chingaoRun(id: String) async throws -> ChingaoRun {
        try await get("/v1/chingao/runs/\(Self.pathSegment(id))")
    }

    func cancelChingaoRun(id: String) async throws -> ChingaoRun {
        try decode(try await perform(path: "/v1/chingao/runs/\(Self.pathSegment(id))/cancel", method: "POST"))
    }

    func reconcileChingaoRun(id: String) async throws -> ChingaoRun {
        try decode(try await perform(path: "/v1/chingao/runs/\(Self.pathSegment(id))/reconcile", method: "POST"))
    }

    func chingaoRecords() async throws -> [ChingaoRecord] {
        // 上游无记录时 data 可能是 null
        let envelope: DataEnvelope<[ChingaoRecord]?> = try await get("/v1/chingao/records")
        return envelope.data ?? []
    }

    func chingaoTermTotal() async throws -> [ChingaoTermStat] {
        let envelope: DataEnvelope<TotalEnvelope?> = try await get("/v1/chingao/total")
        return envelope.data?.datas ?? []
    }

    func clearChingao() async throws {
        let _: IgnoredBody = try decode(try await perform(path: "/v1/chingao/account", method: "DELETE"))
    }

    /// 路径参数（UUID）百分号编码，防止意外字符改变路由
    private static func pathSegment(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
    }
}
