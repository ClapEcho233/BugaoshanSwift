#if DEBUG
import Foundation

/// 调试场景：启动参数 `-ZyscMock expired|rejected|weak|valid`。
/// 登录（auth/login）与校验（user/userMessage）换成内存桩、凭据只在内存（不读写钥匙串，
/// 预置一组假证件号），用来在模拟器上看预检、加载覆盖层、失败提示与「登录信息」sheet；
/// 网页本身仍加载真实站点。expired 写进网页的是假 token，H5 自己的接口随后会报 401，
/// 桥脚本触发一次浏览中重登（60 秒冷却内不再触发），属预期
enum ZyscMock {
    static var scenario: String? {
        UserDefaults.standard.string(forKey: "ZyscMock")
    }

    static func dependencies() -> (ZyscApi, ZyscCredentialStore)? {
        guard let scenario else { return nil }
        let credentials = ZyscCredentials(cardNum: "510100200001011234", password: "mock-password")
        let raw = (try? JSONEncoder().encode(credentials)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return (
            ZyscApi(transport: Transport(scenario: scenario)),
            ZyscCredentialStore(secure: MemorySecureStore(initial: [StorageKeys.zyscCredentials: raw]))
        )
    }

    private struct Transport: HTTPTransport {
        let scenario: String

        func request(_ request: HTTPRequest) async throws -> HTTPResponse {
            let path = request.url.path
            let body: String
            if path.hasSuffix("user/userMessage") {
                body = scenario == "valid"
                    ? #"{"code":200,"data":{"id":1},"message":"成功"}"#
                    : #"{"code":401,"data":null,"message":"请先登录"}"#
            } else if path.hasSuffix("auth/login") {
                try? await Task.sleep(for: .milliseconds(900))
                switch scenario {
                case "rejected":
                    body = #"{"code":500,"data":null,"message":"账号或密码错误（模拟）"}"#
                case "weak":
                    body = #"{"code":200,"data":{"token":"mock","isWeakPassword":1}}"#
                default:
                    body = #"{"code":200,"message":"登录成功","data":{"token":"bugaoshan-mock-token","id":1,"entryMobile":"138****0000","mobile":"13800000000","isInsertSchool":0,"skillStatus":0,"isWeakPassword":0,"forcePasswordChange":0}}"#
                }
            } else {
                body = #"{"code":404}"#
            }
            return HTTPResponse(statusCode: 200, headers: [:], body: Data(body.utf8), finalURL: request.url)
        }
    }

    /// 预置内容的内存存储；字典由锁保护，故 @unchecked Sendable
    private final class MemorySecureStore: SecureStore, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: String]

        init(initial: [String: String]) {
            storage = initial
        }

        func read(_ key: String) async -> String? { lock.withLock { storage[key] } }
        func write(_ key: String, _ value: String) async { lock.withLock { storage[key] = value } }
        func delete(_ key: String) async { lock.withLock { _ = storage.removeValue(forKey: key) } }
    }
}
#endif
