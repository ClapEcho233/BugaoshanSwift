import Foundation

/// 独立临时会话，不共享统一认证 cookie；登录/签到不跟随重定向、不自动重放。
struct ZhidaoHTTPTransport: HTTPTransport {
    private static let delegate = NoRedirectDelegate()
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }()

    func request(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        urlRequest.allHTTPHeaderFields = request.headers
        do {
            let (data, response) = try await Self.session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else { throw ZhidaoError.invalidResponse }
            return HTTPResponse(statusCode: http.statusCode, headers: [:], body: data,
                                finalURL: http.url ?? request.url)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as ZhidaoError {
            throw error
        } catch {
            throw ZhidaoError.network
        }
    }
}

/// 仅登录、本人课程、课堂签到。协议来源与 VM 地址见 docs/notes/zhidao-integration.md。
struct ZhidaoAPI: Sendable {
    static let loginURL = URL(string: "https://appcomm-user-api.zhihuishu.com/app-commserv-user/gateway/f/newLogin/byAccountV5")!
    static let coursesURL = URL(string: "https://appstudent-api.zhihuishu.com/appstudent/gateway/t/v1/student/tutorialV2/getStudyingCourseListV6")!
    /// WTLearnMainDataManager +interestCourseListWithPage:pageSize:（`0x100884a10`）→ WTLearnMainPath
    /// +queryStudingListURLPath：student2cUrlForApp + /app_2c/studyv2/queryStudingListV3
    static let studyListURL = URL(string: "https://appstudent2c.zhihuishu.com/app_2c/studyv2/queryStudingListV3")!
    static let captchaURL = URL(string: "https://base2.zhihuishu.com/ableCaptcha/case/ableCaptchaAppv2.html?width=360&enableClose=0&popType=2")!
    /// 扫码解析：WTQrCodeManager +getVideoQrCode: → WTConfiguration.student2cUrlForApp（WTCHostKey 未设时的正式环境）
    /// + "/app_2c/scanQRCode/" + findVideoQrcodeMapDtoByQRCode，与签到接口同走 WTTNetworking postWithUrl:
    static let qrCodeURL = URL(string: "https://appstudent2c.zhihuishu.com/app_2c/scanQRCode/findVideoQrcodeMapDtoByQRCode")!
    private static let classroomBase = "https://ctapp.zhihuishu.com/app-commonserv-classroomtools/commonChat/"
    var transport: any HTTPTransport = ZhidaoHTTPTransport()

    func login(_ input: ZhidaoLoginInput, deviceID: String) async throws -> ZhidaoSession {
        guard input.isValid, !deviceID.isEmpty else {
            throw ZhidaoError.invalidInput
        }
        var inner = [
            "appType": "ZD_I", "account": input.normalizedAccount, "password": input.password,
            "clientType": "3", "appVersion": "8.0.1", "version": "2",
            "imei": deviceID, "deviceId": deviceID, "newDeviceId": deviceID, "zhsDeviceId": deviceID,
        ]
        if !input.normalizedAccount.contains("@") { inner["areaCode"] = input.areaCode }
        if let validate = input.validate, !validate.isEmpty { inner["validate"] = validate }
        let plaintext = try Self.prettyJSON(inner)
        let request = Self.formRequest(url: Self.loginURL, fields: [
            "secretStr": try ZhidaoCrypto.encrypt(plaintext), "osVersion": "1", "timeNote": "1515340800",
        ])
        return try Self.parseLogin(await send(request))
    }

    func courses(session: ZhidaoSession) async throws -> [ZhidaoCourse] {
        // 与登录不同：先写 osVersion，再 buildStringToSign；签名原文 = jsonStr + "1"。
        // 原生保留 jsonStr，不可照搬登录的移除逻辑，也不是 queryStudingListV3。
        let json = try Self.prettyJSON(["userId": session.userID, "page": "1", "pageSize": "500", "isAll": "0"])
        let request = Self.formRequest(url: Self.coursesURL, fields: [
            "jsonStr": json, "osVersion": "1", "secretStr": try ZhidaoCrypto.encrypt(json + "1"),
        ], session: session)
        return try Self.parseCourses(await send(request))
    }

    /// 表单同在学课程：jsonStr + osVersion + secretStr（签名原文 jsonStr + "1"），jsonStr 是 {uuid, page, pageSize}。
    /// 2026-11-16 用户真实账号核对过请求与回包（rt 直接是数组）
    func studyList(session: ZhidaoSession) async throws -> [ZhidaoStudyCourse] {
        let json = try Self.prettyJSON(["uuid": session.uuid, "page": "1", "pageSize": "100"])
        let request = Self.formRequest(url: Self.studyListURL, fields: [
            "jsonStr": json, "osVersion": "1", "secretStr": try ZhidaoCrypto.encrypt(json + "1"),
        ], session: session)
        return try Self.parseStudyList(await send(request))
    }

    static func parseStudyList(_ data: Data) throws -> [ZhidaoStudyCourse] {
        let root = try envelope(data)
        if root["rt"] == nil || root["rt"] is NSNull { return [] }
        guard let items = root["rt"] as? [[String: Any]] else { throw ZhidaoError.invalidResponse }
        return try items.compactMap { item in
            if SafeJSON.bool(item["isdelete"]) { return nil }
            return ZhidaoStudyCourse(id: try ZhidaoPayload.required(item["id"]),
                                     name: ZhidaoPayload.string(item["name"]) ?? "",
                                     type: ZhidaoPayload.integer(item["type"]),
                                     imageURL: ZhidaoPayload.string(item["img"]).flatMap(URL.init(string:)),
                                     teacherName: ZhidaoPayload.string(item["teacherName"]),
                                     className: ZhidaoPayload.string(item["className"]))
        }
    }

    func groupID(recruitID: String, session: ZhidaoSession) async throws -> String {
        try Self.checkInput(recruitID)
        let data = try await classroom("group/findStudentGroupId", fields: ["recruitId": recruitID], session: session)
        return try ZhidaoPayload.required(Self.classroomResult(data)["groupId"])
    }

    /// WTTChatGroupManager +chatGroupListForUuid:role:complete:（`0x100221d38`）：学生端 role 传 0，
    /// 表单只有 uuid（role 为 5 时才加 "1,4"）；回包看根 status，取 rt.groups，不看 resultStatus
    func chatGroups(session: ZhidaoSession) async throws -> [ZhidaoChatGroup] {
        try Self.parseChatGroups(await classroom("group/chatGroupList", fields: [:], session: session))
    }

    static func parseChatGroups(_ data: Data) throws -> [ZhidaoChatGroup] {
        let root = try envelope(data)
        if root["rt"] == nil || root["rt"] is NSNull { return [] }
        guard let result = root["rt"] as? [String: Any] else { throw ZhidaoError.invalidResponse }
        if result["groups"] == nil || result["groups"] is NSNull { return [] }
        guard let items = result["groups"] as? [[String: Any]] else { throw ZhidaoError.invalidResponse }
        return try items.compactMap { item in
            // 已解散的群不再展示（原生 isDismssed，拼写照原样）
            if SafeJSON.bool(item["isDismssed"]) { return nil }
            let image = (ZhidaoPayload.string(item["groupPortraitUri"]) ?? ZhidaoPayload.string(item["groupAvatar"]))
                .flatMap(URL.init(string:))
            return ZhidaoChatGroup(id: try ZhidaoPayload.required(item["groupId"]),
                                   name: ZhidaoPayload.string(item["groupName"]) ?? "",
                                   creatorName: ZhidaoPayload.string(item["groupCreatorName"]),
                                   termName: ZhidaoPayload.string(item["termName"]),
                                   courseID: ZhidaoPayload.string(item["courseId"]),
                                   recruitID: ZhidaoPayload.string(item["recruitId"]),
                                   classID: ZhidaoPayload.string(item["classId"]),
                                   isClassGroup: SafeJSON.bool(item["isClassGroup"]),
                                   isCourseGroup: SafeJSON.bool(item["isCourseGroup"]),
                                   imageURL: image)
        }
    }

    func pendingSignIns(groupID: String, session: ZhidaoSession) async throws -> [ZhidaoSignIn] {
        try Self.checkInput(groupID)
        let data = try await classroom("sign/checkSigninList", fields: ["groupId": groupID], session: session)
        let root = try Self.envelope(data)
        let result = try Self.classroomResult(data)
        guard let items = result["signinList"] as? [[String: Any]] else { throw ZhidaoError.invalidResponse }
        return try items.map { try Self.signIn($0, serverTime: ZhidaoPayload.date(root["currentTime"])) }
    }

    func signInDetail(checkID: String, session: ZhidaoSession) async throws -> ZhidaoSignIn {
        try Self.checkInput(checkID)
        let data = try await classroom("sign/chatCheckInfo", fields: ["checkId": checkID], session: session)
        let root = try Self.envelope(data)
        return try Self.signIn(Self.classroomResult(data), serverTime: ZhidaoPayload.date(root["currentTime"]))
    }

    func signInHistory(groupID: String, session: ZhidaoSession) async throws -> ZhidaoSignInHistory {
        try Self.checkInput(groupID)
        let data = try await classroom("sign/chatCheckStudentHistory", fields: [
            "groupId": groupID, "sUuid": session.uuid, "isAddMeetingCourseSign": "1",
        ], session: session)
        let result = try Self.classroomResult(data)
        guard let items = result["checkStudentHistory"] as? [[String: Any]] else { throw ZhidaoError.invalidResponse }
        return ZhidaoSignInHistory(
            checkedTimes: ZhidaoPayload.integer(result["checkedTimes"]),
            uncheckedTimes: ZhidaoPayload.integer(result["unCheckedTimes"]),
            checkedRate: ZhidaoPayload.string(result["checkedRate"]),
            records: try items.map {
                ZhidaoSignInRecord(id: try ZhidaoPayload.required($0["checkId"]),
                                  status: ZhidaoPayload.integer($0["checkStatus"]),
                                  type: ZhidaoPayload.integer($0["checkType"]),
                                  checkedAt: ZhidaoPayload.date($0["checkTime"]),
                                  reason: ZhidaoPayload.string($0["checkReason"]),
                                  remark: ZhidaoPayload.string($0["signRemark"]))
            })
    }

    /// 一次显式提交只发一个 POST；网络失败后由前端刷新详情确认结果，再决定是否重新提交。
    func submitSignIn(checkID: String, evidence: ZhidaoSignInEvidence,
                      session: ZhidaoSession) async throws -> ZhidaoSignInReceipt {
        try Self.checkInput(checkID)
        var fields = ["checkId": checkID, "longitude": "", "latitude": "", "checkGesture": "", "expireTime": "0"]
        switch evidence {
        case .location(let location):
            guard location.bd09Latitude.isFinite, location.bd09Longitude.isFinite,
                  (-90...90).contains(location.bd09Latitude), (-180...180).contains(location.bd09Longitude) else {
                throw ZhidaoError.invalidInput
            }
            fields["checkType"] = "1"
            fields["longitude"] = String(format: "%f", locale: Locale(identifier: "en_US_POSIX"), location.bd09Longitude)
            fields["latitude"] = String(format: "%f", locale: Locale(identifier: "en_US_POSIX"), location.bd09Latitude)
        case .gesture(let gesture):
            try Self.checkInput(gesture)
            fields["checkType"] = "2"
            fields["checkGesture"] = gesture
        case .qrCode(let ticket):
            // WTQrcodeSignDetailVC.checkSignRequest:：经纬度 nil、手势空串，expireTime 取扫码解析值
            guard ticket.checkID == checkID else { throw ZhidaoError.qrCodeMismatch }
            try Self.checkInput(ticket.expireTime)
            fields["checkType"] = "3"
            fields["expireTime"] = ticket.expireTime
        }
        let data = try await classroom("sign/chatStudentCheck", fields: fields, session: session)
        let root = try Self.envelope(data)
        let result = try Self.classroomResult(data)
        return ZhidaoSignInReceipt(checkID: checkID, message: ZhidaoPayload.string(result["resultMessage"]),
                                  serverTime: ZhidaoPayload.date(root["currentTime"]))
    }

    /// 把扫到的二维码原文交给服务端解析，只认签到码（rt.codeType == "QR_SIGN"）。
    /// 原生 MyQrViewController.scanResult：以 `event-` 开头或含 `zhs.hk` 的码走 cloudapi.polymas.com，
    /// 只有 H5 跳转、加课、加群三种，与签到无关，这里不发请求直接拒绝
    func resolveQRCode(_ content: String, session: ZhidaoSession) async throws -> ZhidaoQRSignTicket {
        let content = content.trimmingCharacters(in: .whitespacesAndNewlines)
        try Self.checkInput(content)
        if content.hasPrefix("event-") || content.contains("zhs.hk") { throw ZhidaoError.qrCodeUnsupported }
        let data = try await send(Self.formRequest(url: Self.qrCodeURL, fields: ["url": content], session: session))
        return try Self.parseQRCode(data)
    }

    static func parseQRCode(_ data: Data) throws -> ZhidaoQRSignTicket {
        let root = try envelope(data)
        // 原生：rt 为空时走失败回调，扫码页提示「二维码已过期」
        guard let result = root["rt"] as? [String: Any] else {
            if root["rt"] == nil || root["rt"] is NSNull { throw ZhidaoError.qrCodeExpired }
            throw ZhidaoError.invalidResponse
        }
        guard ZhidaoPayload.string(result["codeType"]) == "QR_SIGN" else { throw ZhidaoError.qrCodeUnsupported }
        guard let info = result["signInfo"] as? [String: Any] else { throw ZhidaoError.qrCodeExpired }
        return ZhidaoQRSignTicket(checkID: try ZhidaoPayload.required(info["signId"]),
                                  expireTime: try ZhidaoPayload.required(info["expireTime"]))
    }

    private func classroom(_ action: String, fields: [String: String], session: ZhidaoSession) async throws -> Data {
        var fields = fields
        fields["uuid"] = session.uuid
        return try await send(Self.formRequest(url: URL(string: Self.classroomBase + action)!, fields: fields, session: session))
    }

    private func send(_ request: HTTPRequest) async throws -> Data {
        try Task.checkCancellation()
        let response = try await transport.request(request)
        try Task.checkCancellation()
        if response.statusCode == 401 { throw ZhidaoError.loginRequired }
        guard response.statusCode == 200 else { throw ZhidaoError.http(response.statusCode) }
        return response.body
    }

    static func prettyJSON(_ object: [String: String]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    static func formRequest(url: URL, fields: [String: String], session: ZhidaoSession? = nil) -> HTTPRequest {
        // URLQueryItem 不会转义字面 +，会破坏 Base64；仅保留 RFC3986 unreserved 字符。
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let body = fields.keys.sorted().map { key in
            let value = fields[key] ?? ""
            return "\(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&")
        var headers = ["Content-Type": "application/x-www-form-urlencoded", "z-version": "i_801"]
        if let session {
            headers["Authorization"] = session.authorization
            if let grayTag = session.grayTag { headers["grayTag"] = grayTag }
        }
        return HTTPRequest(method: "POST", url: url, headers: headers, body: Data(body.utf8))
    }

    static func envelope(_ data: Data) throws -> [String: Any] {
        let root = try ZhidaoPayload.object(data)
        guard let status = ZhidaoPayload.integer(root["status"]) else { throw ZhidaoError.invalidResponse }
        guard status == 200 else {
            throw ZhidaoError.rejected(code: status, message: ZhidaoPayload.message(
                root["msg"], fallback: String(localized: "知到拒绝了本次请求")))
        }
        return root
    }

    static func parseLogin(_ data: Data) throws -> ZhidaoSession {
        let root = try envelope(data)
        guard let result = root["rt"] as? [String: Any], let status = ZhidaoPayload.integer(result["status"]) else {
            throw ZhidaoError.invalidResponse
        }
        if status == -4 { throw ZhidaoError.captchaRequired }
        guard status == 1 else {
            throw ZhidaoError.rejected(code: status, message: ZhidaoPayload.message(
                result["msg"], fallback: String(localized: "知到登录失败")))
        }
        let jinfo = try ZhidaoPayload.object(ZhidaoCrypto.decrypt(ZhidaoPayload.required(result["jinfo"])))
        // 仅 jinfo.jwt 是网关 Authorization；不混用个推 token、authInfo 或 refreshToken。
        return ZhidaoSession(userID: try ZhidaoPayload.required(result["userId"]),
                             uuid: try ZhidaoPayload.required(result["userUUID"]),
                             authorization: try ZhidaoPayload.required(jinfo["jwt"]),
                             displayName: nil, grayTag: ZhidaoPayload.string(jinfo["grayTag"]))
    }

    static func parseCourses(_ data: Data) throws -> [ZhidaoCourse] {
        let root = try envelope(data)
        if root["rt"] == nil || root["rt"] is NSNull { return [] }
        guard let items = root["rt"] as? [[String: Any]] else { throw ZhidaoError.invalidResponse }
        return try items.map { item in
            let imageURL = ZhidaoPayload.string(item["courseImg"]).flatMap(URL.init(string:))
            return ZhidaoCourse(courseID: try ZhidaoPayload.required(item["courseId"]),
                                recruitID: try ZhidaoPayload.required(item["recruitId"]),
                                classID: ZhidaoPayload.string(item["classId"]),
                                name: try ZhidaoPayload.required(item["courseName"]),
                                imageURL: imageURL, schoolName: ZhidaoPayload.string(item["schoolName"]),
                                teacherName: ZhidaoPayload.string(item["teacherName"]),
                                courseType: ZhidaoPayload.integer(item["courseType"]),
                                startDate: ZhidaoPayload.courseDate(item["startTime"]),
                                endDate: ZhidaoPayload.courseDate(item["endTime"]))
        }
    }

    static func classroomResult(_ data: Data) throws -> [String: Any] {
        let root = try envelope(data)
        guard let result = root["rt"] as? [String: Any] else { throw ZhidaoError.invalidResponse }
        let status = result["resultStatus"]
        guard status is String || status is NSNumber else { throw ZhidaoError.invalidResponse }
        guard SafeJSON.bool(status) else {
            throw ZhidaoError.rejected(code: nil, message: ZhidaoPayload.message(
                result["resultMessage"], fallback: String(localized: "知到拒绝了本次请求")))
        }
        return result
    }

    private static func signIn(_ item: [String: Any], serverTime: Date?) throws -> ZhidaoSignIn {
        guard let type = ZhidaoPayload.integer(item["checkType"]) else { throw ZhidaoError.invalidResponse }
        return ZhidaoSignIn(id: try ZhidaoPayload.required(item["checkId"]), type: type,
                            status: ZhidaoPayload.integer(item["checkStatus"]),
                            locationName: ZhidaoPayload.string(item["locationName"]),
                            createdAt: ZhidaoPayload.date(item["createTime"]),
                            checkedAt: ZhidaoPayload.date(item["checkTime"]),
                            durationMilliseconds: ZhidaoPayload.number(item["checkDurationTime"]),
                            rangeMetres: ZhidaoPayload.number(item["checkRangeMetre"]), serverTime: serverTime)
    }

    private static func checkInput(_ value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ZhidaoError.invalidInput }
    }
}
