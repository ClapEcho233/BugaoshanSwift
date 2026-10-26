import Foundation
import Combine
import OSLog

/// 认证日志器（对应 lib/utils/auth_logger.dart）：
/// 1000 条环形缓冲 + 写前脱敏，供开发者页查看与导出。
final class AuthLogger: @unchecked Sendable, ObservableObject {

    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let timestamp: Date
        let level: String   // D / I / W / E
        let tag: String
        let message: String
    }

    static let shared = AuthLogger()

    private let lock = NSLock()
    private var ring: [Entry] = []
    private let capacity = 1000
    private let logger = Logger(subsystem: "io.github.ClapEcho233.BugaoshanSwift", category: "auth")

    /// 测试可注入轻量行为
    var consoleEnabled = true

    // MARK: - 写入

    func d(_ tag: String, _ message: String) { append(level: "D", tag: tag, message: message) }
    func i(_ tag: String, _ message: String) { append(level: "I", tag: tag, message: message) }
    func w(_ tag: String, _ message: String) { append(level: "W", tag: tag, message: message) }
    func e(_ tag: String, _ message: String) { append(level: "E", tag: tag, message: message) }

    private func append(level: String, tag: String, message raw: String) {
        let message = AuthLogRedactor.apply(raw)
        let entry = Entry(timestamp: Date(), level: level, tag: tag, message: message)
        lock.lock()
        ring.append(entry)
        if ring.count > capacity {
            ring.removeFirst(ring.count - capacity)
        }
        lock.unlock()
        if consoleEnabled {
            switch level {
            case "E": logger.error("\(tag, privacy: .public) \(message, privacy: .public)")
            case "W": logger.warning("\(tag, privacy: .public) \(message, privacy: .public)")
            case "I": logger.info("\(tag, privacy: .public) \(message, privacy: .public)")
            default: logger.debug("\(tag, privacy: .public) \(message, privacy: .public)")
            }
        }
        Task { @MainActor in
            self.objectWillChange.send()
        }
    }

    // MARK: - 读取 / 导出

    var entries: [Entry] {
        lock.lock(); defer { lock.unlock() }
        return ring
    }

    func clear() {
        lock.lock(); ring.removeAll(); lock.unlock()
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let exportFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// 行格式与 Dart 版一致：`HH:mm:ss.SSS LEVEL [tag] message`
    func exportText() -> String {
        let f = Self.timeFormatter
        return entries.map { "\(f.string(from: $0.timestamp)) \($0.level.padding(toLength: 5, withPad: " ", startingAt: 0)) [\($0.tag)] \($0.message)" }
            .joined(separator: "\n")
    }
}

/// 写前脱敏（对应 AuthLogRedactor.apply）
enum AuthLogRedactor {
    private static let rules: [(NSRegularExpression, String)] = {
        let candidates: [(String, String)] = [
            // "access_token":"..." / "password":"..." → <redacted>
            ("(\"(?:access_token|id_token|refresh_token|password)\"\\s*:\\s*)\"[^\"]*\"", "$1\"<redacted>\""),
            // Bearer xxx → Bearer <redacted>
            ("Bearer\\s+[A-Za-z0-9._\\-]+", "Bearer <redacted>"),
            // ?ticket=xxx / &code=xxx / #id_token=xxx / ;jsessionid=xxx：兜底没经过 redactURL 的 URL，
            // 值同样换成 ***（与 redactURL 一致，已脱敏的不变）
            ("(?i)([?&#;](?:code|state|session_state|ticket|(?:access_|id_|refresh_)?token|jsessionid)=)[^&#;?\\s\"'<>]+", "$1***"),
            // 裸 JWT（id_token/access_token 的载荷含姓名、手机号、邮箱）
            ("\\beyJ[A-Za-z0-9_\\-]+\\.[A-Za-z0-9_\\-]+\\.[A-Za-z0-9_\\-]*", "<redacted>"),
            // username=xxx / userId=xxx / studentId=xxx …
            ("\\b(user(?:name|id)?|student(?:id|number)?|number)\\s*=\\s*[^\\s,;]+", "<redacted>"),
            // "username":"xxx" 等 JSON 字段
            ("(\"(?:username|userId|studentId|studentNumber|number)\"\\s*:\\s*)\"[^\"]*\"", "$1\"<redacted>\""),
        ]
        // 编译失败时跳过该条（不崩溃；脱敏规则在测试中有覆盖）
        return candidates.compactMap { pattern, template -> (NSRegularExpression, String)? in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return (regex, template)
        }
    }()

    static func apply(_ text: String) -> String {
        var result = text
        for (regex, template) in rules {
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: template
            )
        }
        return result
    }

    // MARK: - URL（对应 server/internal/httpclient 的 RedactURL，改动两侧同步）

    /// 只原样保留形如参数名的键；不像参数名的（如整段 base64 令牌）一律打码
    private static let paramNameCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-[]"
    )

    /// 日志/错误用的 URL：只保留 scheme://host/path，丢弃 userinfo 与路径里的
    /// ;jsessionid 等矩阵参数；query/fragment 只留参数名、值一律换成 ***。
    /// SSO 跳转链的 query/fragment 带 ticket、code、id_token、access_token 等凭据（JWT 里还有姓名、手机号）。
    static func redactURL(_ url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return "***" }
        var result = ""
        if let scheme = components.scheme {
            result += "\(scheme)://"
        }
        result += components.encodedHost ?? ""
        if let port = components.port {
            result += ":\(port)"
        }
        result += pathWithoutParameters(components.percentEncodedPath)
        if let query = components.percentEncodedQuery {
            result += "?" + redactParams(query)
        }
        if let fragment = components.percentEncodedFragment, !fragment.isEmpty {
            result += "#" + redactParams(fragment)
        }
        return result
    }

    /// 去掉 ;jsessionid 等矩阵参数的路径（percent-encoded），供只记 host + path 的日志用
    static func redactedPath(_ url: URL) -> String {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        return pathWithoutParameters(components?.percentEncodedPath ?? "")
    }

    private static func pathWithoutParameters(_ path: String) -> String {
        guard let semicolon = path.firstIndex(of: ";") else { return path }
        return String(path[..<semicolon])
    }

    private static func redactParams(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        return raw.split(separator: "&", omittingEmptySubsequences: false).map { part -> String in
            // 没有「=」的整段（如 ?ST-xxx）可能本身就是令牌，同样打码
            guard let eq = part.firstIndex(of: "=") else { return "***" }
            let name = part[..<eq]
            guard (1...40).contains(name.count),
                  name.unicodeScalars.allSatisfy(paramNameCharacters.contains) else { return "***" }
            return "\(name)=***"
        }.joined(separator: "&")
    }
}
