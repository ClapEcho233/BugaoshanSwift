import Foundation
@testable import BugaoshanSwift

// 测试替身：只在测试 target 里编译，不进 App 本体。
// 网络层另有 StubURLProtocol（在 URLSession 层打桩，CookieClient 测试用）

/// HTTPTransport 测试桩：按 (method, url) 匹配脚本化的响应序列
final class StubTransport: HTTPTransport, @unchecked Sendable {
    struct Stub {
        var match: (HTTPRequest) -> Bool
        var response: () throws -> HTTPResponse
    }

    private let lock = NSLock()
    private var stubs: [Stub] = []
    private var requests: [HTTPRequest] = []

    func add(match: @escaping (HTTPRequest) -> Bool, response: @escaping () throws -> HTTPResponse) {
        lock.lock(); defer { lock.unlock() }
        stubs.append(Stub(match: match, response: response))
    }

    func addJson(url contains: String, status: Int = 200, body: String) {
        add(
            match: { $0.url.absoluteString.contains(contains) },
            response: {
                HTTPResponse(
                    statusCode: status,
                    headers: ["content-type": "application/json"],
                    body: Data(body.utf8),
                    finalURL: URL(string: "https://stub.local/\(contains)")!
                )
            }
        )
    }

    var recordedRequests: [HTTPRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }

    func request(_ request: HTTPRequest) async throws -> HTTPResponse {
        let stub: Stub? = lock.withLock {
            requests.append(request)
            guard let index = stubs.firstIndex(where: { $0.match(request) }) else { return nil }
            return stubs.remove(at: index)
        }
        guard let stub else {
            throw SCUError.service("StubTransport: 未匹配的请求 \(request.method) \(request.url)")
        }
        return try stub.response()
    }
}

/// SecureStore（Keychain）的内存实现
final class InMemorySecureStore: SecureStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func read(_ key: String) async -> String? {
        lock.withLock { storage[key] }
    }

    func write(_ key: String, _ value: String) async {
        lock.withLock { storage[key] = value }
    }

    func delete(_ key: String) async {
        lock.withLock { _ = storage.removeValue(forKey: key) }
    }
}

/// DefaultsStore（UserDefaults）的内存实现
final class InMemoryDefaultsStore: DefaultsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var strings: [String: String] = [:]
    private var ints: [String: Int] = [:]

    func string(_ key: String) async -> String? {
        lock.withLock { strings[key] }
    }

    func setString(_ key: String, _ value: String?) async {
        lock.withLock { strings[key] = value }
    }

    func int(_ key: String) async -> Int? {
        lock.withLock { ints[key] }
    }

    func setInt(_ key: String, _ value: Int?) async {
        lock.withLock { ints[key] = value }
    }

    func remove(_ key: String) async {
        lock.withLock {
            strings.removeValue(forKey: key)
            ints.removeValue(forKey: key)
        }
    }
}
