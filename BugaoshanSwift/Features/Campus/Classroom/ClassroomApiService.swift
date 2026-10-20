import Foundation

// MARK: - 教室查询 API（zhjw classroomUseStatus；对应 Dart fetchClassroomIndex / fetchClassroomAvailability）

/// 教室查询索引（index 页隐藏 input 内嵌的校区 + 教学楼列表）
struct ClassroomIndex: Sendable {
    let campuses: [ClassroomCampus]
    let buildings: [ClassroomBuilding]
}

extension ZhjwApiService {

    /// GET /student/teachingResources/classroomUseStatus/index
    /// → 页面隐藏 input（xqList / jxlList）中内嵌的 JSON
    func fetchClassroomIndex() async throws -> ClassroomIndex {
        try await withAuthRetry({ try await self.auth.getClient() }) {
            let url = self.base
                .appendingPathComponent("student/teachingResources/classroomUseStatus/index")
            let resp = try await $0.send(HTTPRequest(method: "GET", url: url, headers: self.htmlHeaders))
            let body = resp.bodyString
            try Self.checkSessionExpiry(body: body, statusCode: resp.statusCode)
            try Self.checkRateLimit(body)
            return try Self.parseClassroomIndex(html: body)
        }
    }

    /// POST /student/teachingResources/classroomUseStatus/jasInfo（AJAX form）
    /// → 指定楼栋当日教室占用（classrooms + classroomTime + jxzc）
    func fetchClassroomAvailability(
        campusNumber: String,
        buildingNumber: String,
        searchDate: String
    ) async throws -> ClassroomQueryResult {
        try await withAuthRetry({ try await self.auth.getClient() }) {
            let url = self.base
                .appendingPathComponent("student/teachingResources/classroomUseStatus/jasInfo")
            // 与 Dart 版一致的 7 字段表单（jslx/jasm/zwFrom/zwTo 为可选筛选，默认空）
            let form = [
                "xqh=\(FormEncoding.encode(campusNumber))",
                "jxlh=\(FormEncoding.encode(buildingNumber))",
                "jslx=",
                "jasm=",
                "zwFrom=",
                "zwTo=",
                "searchDate=\(FormEncoding.encode(searchDate))",
            ].joined(separator: "&")
            let resp = try await $0.send(HTTPRequest(
                method: "POST",
                url: url,
                headers: [
                    "Accept": "application/json, text/javascript, */*; q=0.01",
                    "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
                    "Referer": "\(Constants.zhjwBase)/student/teachingResources/classroomUseStatus/index",
                    "User-Agent": Constants.userAgent,
                    "X-Requested-With": "XMLHttpRequest",
                ],
                body: Data(form.utf8)
            ))
            let body = resp.bodyString
            try Self.checkSessionExpiry(body: body, statusCode: resp.statusCode)
            try Self.checkRateLimit(body)
            return ClassroomQueryResult.fromJson(
                try SafeJSON.parseObject(body, api: "classroomUseStatus/jasInfo")
            )
        }
    }

    // MARK: - 解析（静态可测）

    /// index 页 HTML → 校区/教学楼列表
    static func parseClassroomIndex(html: String) throws -> ClassroomIndex {
        guard let campuses = hiddenInputJSONArray(html, id: "xqList") else {
            throw SCUError.service(String(localized: "无法解析校区列表"))
        }
        guard let buildings = hiddenInputJSONArray(html, id: "jxlList") else {
            throw SCUError.service(String(localized: "无法解析教学楼列表"))
        }
        return ClassroomIndex(
            campuses: campuses.map(ClassroomCampus.fromJson),
            buildings: buildings.map(ClassroomBuilding.fromJson)
        )
    }

    /// 提取 `<input id="ID" value='...'>` 隐藏域中的 JSON 数组。
    /// zhjw 模板用单引号包裹 value；兼容双引号；空值视为缺失（与 Dart `[^']+` 一致）。
    static func hiddenInputJSONArray(_ html: String, id: String) -> [[String: Any]]? {
        guard let raw = hiddenInputValue(html, id: id),
              let data = raw.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        return list
    }

    private static func hiddenInputValue(_ html: String, id: String) -> String? {
        let pattern = #"<input[^>]+id="\#(id)"[^>]+value=(?:'([^']+)'|"([^"]+)")"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(html.startIndex..., in: html)
        guard let match = regex.firstMatch(in: html, range: range) else { return nil }
        for group in 1...2 {
            let groupRange = match.range(at: group)
            if groupRange.location != NSNotFound,
               let r = Range(groupRange, in: html) {
                return String(html[r])
            }
        }
        return nil
    }
}
