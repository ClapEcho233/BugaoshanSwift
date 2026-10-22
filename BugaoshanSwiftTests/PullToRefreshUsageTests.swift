import Testing
import Foundation

/// 回归检查：下拉刷新的两条约定（原因见 App/ListPageSupport.swift 文件头）。
///
/// - R1: 页面不直接用系统 `.refreshable`——它的任务会被页面重绘取消：请求随之失败，
///   刷新控件提前收起，内容弹回原位时转圈还没消失、叠在内容上。一律用
///   `pageRefreshable` / `listRefreshable`
/// - R2: 状态覆盖层（`ListStateOverlay` / `PullRefreshReader`）挂在刷新修饰符之前（内侧），
///   否则读不到下拉刷新状态，刷新时整页「加载中…」与刷新控件两个转圈叠在一起
///
/// 已知局限（接受）：R2 只认同一条修饰符链上紧随其后的 `.overlay`；覆盖层写成页面计算属性
/// （`.overlay { stateOverlay }`）时看不到里面用了什么，需靠 code review 把关
struct PullToRefreshUsageTests {

    /// 参与扫描的源码目录（相对仓库根）
    private static let sourceDirs = ["BugaoshanSwift/Features", "BugaoshanSwift/App"]
    /// 封装实现所在文件：唯一允许直接调用 `.refreshable` 的地方
    private static let wrapperFile = "ListPageSupport.swift"

    @Test("R1: 页面不直接用系统 .refreshable")
    func noRawRefreshable() throws {
        var violations: [String] = []
        for file in try swiftFiles() where file.lastPathComponent != Self.wrapperFile {
            for (index, line) in try lines(of: file).enumerated()
            where code(line).range(of: #"\.refreshable\b"#, options: .regularExpression) != nil {
                violations.append("\(file.lastPathComponent):\(index + 1)")
            }
        }
        #expect(violations.isEmpty, "改用 pageRefreshable / listRefreshable：\(violations.joined(separator: "，"))")
    }

    @Test("R2: 状态覆盖层挂在刷新修饰符之前")
    func stateOverlayPrecedesRefresh() throws {
        var violations: [String] = []
        for file in try swiftFiles() {
            let lines = try lines(of: file)
            for (index, line) in lines.enumerated()
            where code(line).range(of: #"^\s*\.(pageRefreshable|listRefreshable)\b"#, options: .regularExpression) != nil {
                let indent = indentation(of: line)
                var cursor = blockEnd(in: lines, from: index) + 1
                // 沿同一缩进的后续修饰符往下看，直到修饰符链结束
                while cursor < lines.count {
                    let trimmed = lines[cursor].trimmingCharacters(in: .whitespaces)
                    if trimmed.isEmpty || trimmed.hasPrefix("//") {
                        cursor += 1
                        continue
                    }
                    guard indentation(of: lines[cursor]) == indent, trimmed.hasPrefix(".") else { break }
                    let end = blockEnd(in: lines, from: cursor)
                    let modifier = lines[cursor...end].joined(separator: "\n")
                    if trimmed.hasPrefix(".overlay"),
                       modifier.contains("ListStateOverlay(") || modifier.contains("PullRefreshReader") {
                        violations.append("\(file.lastPathComponent):\(cursor + 1)")
                    }
                    cursor = end + 1
                }
            }
        }
        #expect(violations.isEmpty, "把 .overlay 移到刷新修饰符之前：\(violations.joined(separator: "，"))")
    }

    // MARK: - 扫描工具

    private static func repoRoot() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("BugaoshanSwift").path) else {
            throw CocoaError(.fileNoSuchFile,
                             userInfo: [NSLocalizedDescriptionKey: "未定位到仓库根：\(root.path)"])
        }
        return root
    }

    private func swiftFiles() throws -> [URL] {
        let root = try Self.repoRoot()
        var urls: [URL] = []
        for dir in Self.sourceDirs {
            let base = root.appendingPathComponent(dir)
            guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
                throw CocoaError(.fileNoSuchFile,
                                 userInfo: [NSLocalizedDescriptionKey: "缺少源码目录：\(dir)"])
            }
            for case let url as URL in en where url.pathExtension == "swift" {
                urls.append(url)
            }
        }
        return urls.sorted { $0.path < $1.path }
    }

    private func lines(of file: URL) throws -> [String] {
        try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
    }

    /// 去掉行尾注释（字符串里含 `//` 的行会被截短，只影响括号计数，可接受）
    private func code(_ line: String) -> String {
        line.components(separatedBy: "//")[0]
    }

    private func indentation(of line: String) -> Int {
        line.prefix { $0 == " " }.count
    }

    /// 从 start 行起按圆括号与花括号配对，返回该修饰符结束的行号（单行修饰符即 start）
    private func blockEnd(in lines: [String], from start: Int) -> Int {
        var depth = 0
        for index in start..<lines.count {
            for char in code(lines[index]) {
                switch char {
                case "(", "{": depth += 1
                case ")", "}": depth -= 1
                default: break
                }
            }
            if depth <= 0 { return index }
        }
        return lines.count - 1
    }
}
