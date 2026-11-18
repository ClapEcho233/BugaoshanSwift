import Foundation
import XCTest
@testable import BugaoshanSwift

/// 知到课程群聊列表（commonChat/group/chatGroupList）。回包按原生 WTTCustomChatGroupModel 属性名构造
///（YYModel 无自定义映射），未抓到真实回包。全部网络打桩
final class ZhidaoGroupTests: XCTestCase {
    private static let session = ZhidaoSession(userID: "123", uuid: "student-uuid", authorization: "test-jwt",
                                              displayName: nil, grayTag: nil)

    func testRequestSendsOnlyUUID() async throws {
        let transport = StubTransport()
        transport.addJson(url: "chatGroupList", body: #"{"status":200,"rt":{"groups":[]}}"#)
        let groups = try await ZhidaoAPI(transport: transport).chatGroups(session: Self.session)
        XCTAssertEqual(groups, [])
        let request = try XCTUnwrap(transport.recordedRequests.first)
        XCTAssertEqual(request.url.absoluteString,
                       "https://ctapp.zhihuishu.com/app-commonserv-classroomtools/commonChat/group/chatGroupList")
        XCTAssertEqual(request.headers["Authorization"], "test-jwt")
        XCTAssertEqual(String(decoding: try XCTUnwrap(request.body), as: UTF8.self), "uuid=student-uuid")
    }

    func testParsesGroupsAndDropsDismissed() throws {
        let body = #"""
        {"status":"200","rt":{"groups":[
          {"groupId":1001,"groupName":"大学物理（下）","groupCreatorName":"王老师","termName":"2026-2027 第一学期",
           "courseId":5,"recruitId":"","classId":"77","isClassGroup":1,"isCourseGroup":false,
           "groupPortraitUri":"https://image.zhihuishu.com/a.png"},
          {"groupId":"1002","groupName":"已解散的群","isDismssed":true},
          {"groupId":1003,"isCourseGroup":"true"}
        ]}}
        """#
        let groups = try ZhidaoAPI.parseChatGroups(Data(body.utf8))
        XCTAssertEqual(groups.map(\.id), ["1001", "1003"])
        let physics = try XCTUnwrap(groups.first)
        XCTAssertEqual(physics.name, "大学物理（下）")
        XCTAssertEqual(physics.creatorName, "王老师")
        XCTAssertEqual(physics.termName, "2026-2027 第一学期")
        XCTAssertEqual(physics.courseID, "5")
        XCTAssertNil(physics.recruitID)
        XCTAssertEqual(physics.classID, "77")
        XCTAssertTrue(physics.isClassGroup)
        XCTAssertFalse(physics.isCourseGroup)
        XCTAssertEqual(physics.imageURL?.host, "image.zhihuishu.com")
        XCTAssertTrue(groups[1].isCourseGroup)
        XCTAssertEqual(groups[1].name, "")
    }

    func testEmptyAndMalformed() throws {
        XCTAssertEqual(try ZhidaoAPI.parseChatGroups(Data(#"{"status":200}"#.utf8)), [])
        XCTAssertEqual(try ZhidaoAPI.parseChatGroups(Data(#"{"status":200,"rt":{"groups":null}}"#.utf8)), [])
        XCTAssertThrowsError(try ZhidaoAPI.parseChatGroups(Data(#"{"status":200,"rt":{"groups":{}}}"#.utf8)))
        XCTAssertThrowsError(try ZhidaoAPI.parseChatGroups(Data(#"{"status":200,"rt":{"groups":[{"groupName":"缺 id"}]}}"#.utf8)))
        XCTAssertThrowsError(try ZhidaoAPI.parseChatGroups(Data(#"{"status":500,"msg":"失败"}"#.utf8))) {
            XCTAssertEqual($0 as? ZhidaoError, .rejected(code: 500, message: "失败"))
        }
    }

    func testHTTP401ClearsSession() async throws {
        let secure = InMemorySecureStore()
        await secure.write(ZhidaoClient.sessionStorageKey, String(decoding: try JSONEncoder().encode(Self.session), as: UTF8.self))
        let transport = StubTransport()
        transport.addJson(url: "chatGroupList", status: 401, body: "{}")
        let client = ZhidaoClient(secure: secure, api: ZhidaoAPI(transport: transport))
        do { _ = try await client.chatGroups(); XCTFail("应要求重新登录") }
        catch { XCTAssertEqual(error as? ZhidaoError, .loginRequired) }
        let restored = await client.restoreSession()
        XCTAssertNil(restored)
    }
}

/// 原生「学习」页课程列表（app_2c/studyv2/queryStudingListV3）。回包形态按 2026-11-16 用户真实账号核对过的
/// 字段构造（ID 与名称是编的）
final class ZhidaoStudyListTests: XCTestCase {
    private static let session = ZhidaoSession(userID: "123", uuid: "student-uuid", authorization: "test-jwt",
                                              displayName: nil, grayTag: nil)

    func testRequestUsesSignedJSONForm() async throws {
        let transport = StubTransport()
        transport.addJson(url: "queryStudingListV3", body: #"{"status":"200","msg":"请求成功","rt":[]}"#)
        let courses = try await ZhidaoAPI(transport: transport).studyList(session: Self.session)
        XCTAssertEqual(courses, [])
        let request = try XCTUnwrap(transport.recordedRequests.first)
        XCTAssertEqual(request.url, ZhidaoAPI.studyListURL)
        XCTAssertEqual(request.headers["Authorization"], "test-jwt")
        var fields: [String: String] = [:]
        for pair in String(decoding: try XCTUnwrap(request.body), as: UTF8.self).split(separator: "&") {
            let pieces = pair.split(separator: "=", maxSplits: 1)
            fields[String(pieces[0])] = String(pieces[1]).removingPercentEncoding
        }
        XCTAssertEqual(Set(fields.keys), ["jsonStr", "osVersion", "secretStr"])
        let json = try XCTUnwrap(fields["jsonStr"])
        XCTAssertEqual(String(decoding: try ZhidaoCrypto.decrypt(XCTUnwrap(fields["secretStr"])), as: UTF8.self), json + "1")
        let inner = try ZhidaoPayload.object(Data(json.utf8))
        XCTAssertEqual(inner["uuid"] as? String, "student-uuid")
        XCTAssertEqual(inner["page"] as? String, "1")
    }

    func testParsesMapAndAICoursesAndDropsDeleted() throws {
        let body = #"""
        {"status":"200","msg":"请求成功","rt":[
          {"id":1000000000000000001,"name":"大学物理（理工）测试","type":7,"img":"https://image.zhihuishu.com/p.png",
           "mapUid":"2000000000000000002","scMapUid":"1000000000000000001","mastery":0,"schedule":0,"isShare":1,"isdelete":0},
          {"id":"3","name":"已删除的课","type":7,"isdelete":1},
          {"id":4,"name":"虚拟仿真实验（测试）","aiCourse":1,"courseId":11,"classId":22,"className":"虚拟仿真实验班",
           "teacherName":"王老师","isdelete":0}
        ]}
        """#
        let courses = try ZhidaoAPI.parseStudyList(Data(body.utf8))
        XCTAssertEqual(courses.map(\.id), ["1000000000000000001", "4"])
        XCTAssertEqual(courses[0].name, "大学物理（理工）测试")
        XCTAssertEqual(courses[0].type, 7)
        XCTAssertEqual(courses[0].imageURL?.host, "image.zhihuishu.com")
        XCTAssertNil(courses[0].teacherName)
        XCTAssertNil(courses[1].type)
        XCTAssertEqual(courses[1].teacherName, "王老师")
        XCTAssertEqual(courses[1].className, "虚拟仿真实验班")
    }

    func testEmptyAndMalformed() throws {
        XCTAssertEqual(try ZhidaoAPI.parseStudyList(Data(#"{"status":200,"rt":null}"#.utf8)), [])
        XCTAssertThrowsError(try ZhidaoAPI.parseStudyList(Data(#"{"status":200,"rt":{}}"#.utf8)))
        XCTAssertThrowsError(try ZhidaoAPI.parseStudyList(Data(#"{"status":200,"rt":[{"name":"缺 id"}]}"#.utf8)))
    }
}
