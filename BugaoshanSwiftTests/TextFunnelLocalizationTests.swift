import Testing
import Foundation

/// 回归检查：界面文案经 String 参数漏斗进入 Text(String)（verbatim 永不本地化）。
///
/// 背景：commit 08b3274 修复了一批此类漏斗（helper 参数改 LocalizedStringKey），
/// 但同类 helper 仍持续出现（statTile / statItem / rowButton / stepDot /
/// scoreItemRow / checkRow …）。本测试静态扫描源码，锁定两类模式：
///
/// - R1: 函数体内 `Text(<String 参数>)`，且**同文件**调用点向该参数传中文
///   （含全角标点）字符串字面量 → 参数应改为 `LocalizedStringKey`
///   （调用点为纯字面量时无需改动；混合数据分支用 `Text(LocalizedStringKey(x))`）
/// - R2: Text(表达式) 内联含中文界面字面量（三元回退、可选回退、拼接、
///   格式串等）→ 纯界面分支改 `cond ? Text("…") : Text("…")`；数据回退改
///   `cond ? Text("…") : Text(verbatim: data)`；格式串改
///   `String(format: String(localized: "…元"), x)`
///
/// 服务端数据字符串（课名/工单字段/错误信息等）与格式化数值经 String 参数
/// verbatim 展示是**合法**的——调用点不传字面量即不会触发本检查。
/// 若确需向数据参数传中文字面量，把函数加入下方 `allowlist` 并注明理由。
///
/// 已知局限（接受）：跨文件调用的 helper 仅扫描定义文件内的调用点；
/// 在独立计算属性里拼接中文再传入 Text 的形态需靠 code review 把关。
struct TextFunnelLocalizationTests {

    /// 确认合法的「中文字面量 → String 参数 → Text」漏斗：[文件名: 函数名集合]。
    /// 新增条目必须注明数据来源（例：`ServiceHallPages: ["infoRow"]`
    /// —— 标签来自服务端表单 schema，非界面文案）。当前为空。
    private static let allowlist: [String: Set<String>] = [:]

    /// 参与扫描的源码目录（相对仓库根）
    private static let sourceDirs = ["BugaoshanSwift/Features", "BugaoshanSwift/App", "CourseWidget"]

    // MARK: - R1

    @Test("R1: 中文界面字面量不得经 String 参数漏斗进入 Text(String)")
    func chineseLiteralMustNotFunnelIntoText() throws {
        var violations: [String] = []

        for file in try swiftFiles() {
            let chars = Array(try String(contentsOf: file.url, encoding: .utf8))
            let allowed = Self.allowlist[file.name] ?? []

            for def in funcDefinitions(in: chars) where !allowed.contains(def.name) {
                let slots = stringParamSlots(of: def.params)
                let funnels = slots.compactMap { $0 }.filter { bodyHasTextFunnel(def.body, param: $0.internalName) }
                guard !funnels.isEmpty else { continue }

                for call in callSites(of: def.name, in: chars) {
                    var positional = 0
                    for rawArg in splitTopLevel(call.args) {
                        let arg = rawArg.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard mapsToFunnelParam(arg, slots: slots, funnels: funnels,
                                                positional: &positional) else { continue }
                        if arg.hasPrefix("\"") && hasCJK(arg) {
                            violations.append(
                                "\(file.name):\(line(of: call.offset, in: chars)) " +
                                "\(def.name)(\(arg)) → Text(String) verbatim，" +
                                "参数应改 LocalizedStringKey"
                            )
                        }
                    }
                }
            }
        }

        #expect(violations.isEmpty, """
        发现界面文案经 String 漏斗 verbatim 渲染（英文环境将显示中文）：
        \(violations.joined(separator: "\n"))
        """)
    }

    // MARK: - R2

    @Test("R2: Text(...) 内不得内联中文界面字面量（含三元、可选回退、格式串）")
    func noChineseLiteralInsideTextExpression() throws {
        var violations: [String] = []

        for file in try swiftFiles() {
            let chars = Array(try String(contentsOf: file.url, encoding: .utf8))
            for call in textCalls(in: chars) {
                let expr = call.args.trimmingCharacters(in: .whitespacesAndNewlines)
                // Text("字面量") 走 LocalizedStringKey 自动本地化；Text(verbatim:) 显式放弃
                guard !expr.hasPrefix("\""), !expr.hasPrefix("verbatim:") else { continue }
                // 已显式本地化的表达式不在本规则管辖：String(localized:) /
                // NSLocalizedString / LocalizedStringKey(...)
                if expr.contains("String(localized:") || expr.contains("NSLocalizedString(")
                    || expr.contains("LocalizedStringKey(") { continue }
                if cjkInsideStringLiteral(expr) {
                    violations.append(
                        "\(file.name):\(line(of: call.offset, in: chars)) " +
                        "Text(\(String(expr.prefix(50)))) 内联中文界面字面量，" +
                        "应改分支 Text(\"…\") / Text(verbatim:) 或 String(localized:)"
                    )
                }
            }
        }

        #expect(violations.isEmpty, """
        发现 Text(...) 内联中文界面字面量（英文环境将显示中文）：
        \(violations.joined(separator: "\n"))
        """)
    }

    // MARK: - 扫描基础设施

    private struct FileRef { let name: String; let url: URL }

    /// 函数定义：参数表原文 + 函数体原文
    private struct FuncDef { let name: String; let params: String; let body: String }

    private struct OffsetArgs { let offset: Int; let args: String }

    /// String / String? 参数：external 为调用点标签（"_" 时按位置消费）
    private struct Param: Equatable { let external: String; let internalName: String }

    /// 仓库根：由本测试文件路径上溯两级（<root>/BugaoshanSwiftTests/本文件）
    private static func repoRoot() throws -> URL {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("BugaoshanSwift").path) else {
            throw CocoaError(.fileNoSuchFile,
                             userInfo: [NSLocalizedDescriptionKey: "未定位到仓库根：\(root.path)"])
        }
        return root
    }

    private func swiftFiles() throws -> [FileRef] {
        let root = try Self.repoRoot()
        var refs: [FileRef] = []
        for dir in Self.sourceDirs {
            let base = root.appendingPathComponent(dir)
            guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
                throw CocoaError(.fileNoSuchFile,
                                 userInfo: [NSLocalizedDescriptionKey: "缺少源码目录：\(dir)"])
            }
            for case let url as URL in en where url.pathExtension == "swift" {
                refs.append(FileRef(name: url.lastPathComponent, url: url))
            }
        }
        return refs.sorted { $0.name < $1.name }
    }

    /// 匹配 chars[open] == '(' 的平衡括号内文（跳过字符串字面量与转义）
    private static func balancedInner(_ chars: [Character], open: Int) -> (inner: String, end: Int)? {
        var depth = 0, i = open, inString = false
        var innerStart = -1
        while i < chars.count {
            let c = chars[i]
            if inString {
                if c == "\\" { i += 2; continue }
                if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
            } else if c == "(" {
                depth += 1
                if depth == 1 { innerStart = i + 1 }
            } else if c == ")" {
                depth -= 1
                if depth == 0 { return (String(chars[innerStart..<i]), i) }
            }
            i += 1
        }
        return nil
    }

    /// 顶层（括号/字符串之外）按逗号切分
    private func splitTopLevel(_ text: String) -> [String] {
        var parts: [String] = [], current = "", inString = false, depth = 0
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inString {
                current.append(c)
                if c == "\\", i + 1 < chars.count {
                    current.append(chars[i + 1]); i += 2; continue
                }
                if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true; current.append(c)
            } else if c == "(" || c == "[" || c == "{" {
                depth += 1; current.append(c)
            } else if c == ")" || c == "]" || c == "}" {
                depth -= 1; current.append(c)
            } else if c == "," && depth == 0 {
                parts.append(current); current = ""
            } else {
                current.append(c)
            }
            i += 1
        }
        if !current.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(current) }
        return parts
    }

    /// 解析函数定义（名称 + 参数表 + 花括号体）
    private func funcDefinitions(in chars: [Character]) -> [FuncDef] {
        var defs: [FuncDef] = []
        let text = String(chars)
        var searchStart = text.startIndex
        while let r = text.range(of: "func ", range: searchStart..<text.endIndex) {
            defer { searchStart = r.upperBound }
            var i = r.upperBound
            while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
            var name = ""
            while i < text.endIndex, text[i].isLetter || text[i].isNumber || text[i] == "_" {
                name.append(text[i]); i = text.index(after: i)
            }
            while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
            // 跳过泛型参数表 `<T>`
            if i < text.endIndex, text[i] == "<" {
                while i < text.endIndex, text[i] != "(" { i = text.index(after: i) }
            }
            guard i < text.endIndex, text[i] == "(", !name.isEmpty else { continue }
            guard let paren = Self.balancedInner(chars, open: text.distance(from: text.startIndex, to: i)) else {
                continue
            }
            // 函数体：签名后第一个 '{' 起的平衡花括号
            var j = paren.end + 1
            while j < chars.count, chars[j] != "{" { j += 1 }
            guard j < chars.count else { continue }
            var depth = 0, inString = false, k = j
            while k < chars.count {
                let c = chars[k]
                if inString {
                    if c == "\\" { k += 2; continue }
                    if c == "\"" { inString = false }
                } else if c == "\"" {
                    inString = true
                } else if c == "{" {
                    depth += 1
                } else if c == "}" {
                    depth -= 1
                    if depth == 0 { break }
                }
                k += 1
            }
            guard k < chars.count else { continue }
            defs.append(FuncDef(name: name, params: paren.inner, body: String(chars[(j + 1)..<k])))
            // 注意：defer 已把 searchStart 推进到 "func " 之后，
            // 函数体内嵌套的 func 会在后续迭代中被继续扫到
        }
        return defs
    }

    /// 参数表按位展开：String/String? 参数 → Param，其余类型 → nil（仅占位）。
    /// 保持全部参数的位置，使位置实参映射不错位。
    private func stringParamSlots(of params: String) -> [Param?] {
        var result: [Param?] = []
        for raw in splitTopLevel(params) {
            var seg = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let eq = firstTopLevel(seg, char: "=") { seg = String(seg[..<eq]) }
            guard let colon = firstTopLevel(seg, char: ":") else {
                result.append(nil)  // 无冒号（如 self 重绑定等罕见形态）
                continue
            }
            let left = seg[..<colon].trimmingCharacters(in: .whitespaces)
            let type = seg[seg.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let tokens = left.split(separator: " ").map(String.init)
            guard let internalName = tokens.last,
                  internalName.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
                result.append(nil)
                continue
            }
            if type == "String" || type == "String?" {
                let external = tokens.count >= 2 ? tokens[0] : internalName
                result.append(Param(external: external, internalName: internalName))
            } else {
                result.append(nil)
            }
        }
        return result
    }

    /// 首个顶层目标字符的位置（字符串/括号之外）
    private func firstTopLevel(_ s: String, char target: Character) -> String.Index? {
        var inString = false, depth = 0
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if inString {
                if c == "\\" {
                    i = s.index(after: i)
                    if i < s.endIndex { i = s.index(after: i) }
                    continue
                }
                if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
            } else if c == "(" || c == "[" || c == "{" {
                depth += 1
            } else if c == ")" || c == "]" || c == "}" {
                depth -= 1
            } else if c == target && depth == 0 {
                return i
            }
            i = s.index(after: i)
        }
        return nil
    }

    /// 函数体是否含 `Text(<param>)`（实参恰好为该参数名）
    private func bodyHasTextFunnel(_ body: String, param: String) -> Bool {
        let chars = Array(body)
        let token = Array("Text(")
        var i = 0
        while i + token.count <= chars.count {
            if Array(chars[i..<i + token.count]) == token {
                var j = i + token.count
                while j < chars.count, chars[j].isWhitespace { j += 1 }
                var name = ""
                while j < chars.count, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" {
                    name.append(chars[j]); j += 1
                }
                while j < chars.count, chars[j].isWhitespace { j += 1 }
                if name == param, j < chars.count, chars[j] == "," || chars[j] == ")" {
                    return true
                }
                i = max(j, i + 1)
            } else {
                i += 1
            }
        }
        return false
    }

    /// 同文件内对 `name(` 的调用点（排除定义行与 `.name(` 成员访问）
    private func callSites(of name: String, in chars: [Character]) -> [OffsetArgs] {
        var sites: [OffsetArgs] = []
        let token = Array(name)
        guard !token.isEmpty else { return sites }
        var i = 0
        while i + token.count < chars.count {
            guard Array(chars[i..<i + token.count]) == token else { i += 1; continue }
            let prevOk = i == 0 || !(chars[i - 1].isLetter || chars[i - 1].isNumber
                                     || chars[i - 1] == "_" || chars[i - 1] == ".")
            var j = i + token.count
            while j < chars.count, chars[j].isWhitespace { j += 1 }
            if prevOk, j < chars.count, chars[j] == "(" {
                // 排除定义：名称前紧邻 "func "（含中间空白）
                let head = String(chars[max(0, i - 12)..<i])
                if !head.contains("func ") {
                    if let paren = Self.balancedInner(chars, open: j) {
                        sites.append(OffsetArgs(offset: i, args: paren.inner))
                    }
                }
                i = j + 1
            } else {
                i += 1
            }
        }
        return sites
    }

    /// `Text(` 调用点
    private func textCalls(in chars: [Character]) -> [OffsetArgs] {
        callSites(of: "Text", in: chars)
    }

    /// 实参是否映射到漏斗参数：具名按标签匹配，位置实参按序消费（未命中也消耗序号）。
    /// slots 含非 String 参数的占位 nil，保证位置映射不错位。
    private func mapsToFunnelParam(
        _ arg: String, slots: [Param?], funnels: [Param], positional: inout Int
    ) -> Bool {
        if let colon = firstTopLevel(arg, char: ":") {
            let label = arg[..<colon].trimmingCharacters(in: .whitespaces)
            if !label.isEmpty,
               label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                guard let matched = slots.compactMap({ $0 }).first(where: { $0.external == label })
                else { return false }
                return funnels.contains(matched)
            }
        }
        defer { if positional < slots.count { positional += 1 } }
        guard positional < slots.count else { return false }
        guard let p = slots[positional] else { return false }
        return funnels.contains(p)
    }

    // MARK: - 文本判定

    private func hasCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            (0x3400...0x4DBF).contains(scalar.value)
                || (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3000...0x303F).contains(scalar.value)
                || (0xFF00...0xFFEF).contains(scalar.value)
        }
    }

    /// 表达式的某个字符串字面量内含中文（仅在引号内检测，避开 CJK 标识符）
    private func cjkInsideStringLiteral(_ expr: String) -> Bool {
        var inString = false
        var iterator = expr.makeIterator()
        while let ch = iterator.next() {
            if inString {
                if ch == "\\" { _ = iterator.next(); continue }
                if ch == "\"" { inString = false }
                else if hasCJK(String(ch)) { return true }
            } else if ch == "\"" {
                inString = true
            }
        }
        return false
    }

    private func line(of offset: Int, in chars: [Character]) -> Int {
        chars[..<offset].reduce(0) { $0 + ($1 == "\n" ? 1 : 0) } + 1
    }
}
