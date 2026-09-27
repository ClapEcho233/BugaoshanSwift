import XCTest
@testable import BugaoshanSwift

/// 教室查询：模型解析 / 占用状态映射 / index HTML 解析 / 节次时间计算
/// （对应 Flutter lib/pages/campus/models/classroom_model.dart 与 zhjw_api_service.dart）
final class ClassroomTests: XCTestCase {

    // MARK: - 嵌套 id 模型解析

    func testCampusFromJson() {
        let campus = ClassroomCampus.fromJson([
            "campusName": "江安",
            "campusNumber": "1",
        ])
        XCTAssertEqual(campus.campusName, "江安")
        XCTAssertEqual(campus.campusNumber, "1")
        XCTAssertEqual(campus.id, "1")
    }

    func testBuildingFromJsonWithNumericId() {
        // teachingBuildingNumber 在嵌套 id 内且可能为数值（Dart toString 语义）
        let building = ClassroomBuilding.fromJson([
            "teachingBuildingName": "第一教学楼（B座）",
            "id": [
                "campusNumber": "1",
                "teachingBuildingNumber": NSNumber(value: 12),
            ] as [String: Any],
        ])
        XCTAssertEqual(building.campusNumber, "1")
        XCTAssertEqual(building.teachingBuildingNumber, "12")
        XCTAssertEqual(building.teachingBuildingName, "第一教学楼（B座）")
        XCTAssertEqual(building.id, "1-12")
    }

    func testRoomFromJsonDefaultsAndNumericPlaceNum() {
        let room = ClassroomInfo.fromJson([
            "classroomName": "一教A101",
            "placeNum": NSNumber(value: 120),
            "remark": NSNull(),   // 显式 JSON null（Dart 侧 null ?? '' 回退）
        ] as [String: Any])
        XCTAssertEqual(room.classroomName, "一教A101")
        XCTAssertEqual(room.placeNum, 120)
        // 可选字段缺失回退空串
        XCTAssertEqual(room.remark, "")
        XCTAssertEqual(room.sfkjy, "")
        XCTAssertEqual(room.classroomStatusCode, "")

        // placeNum 为数字字符串也要能解析（Dart int.tryParse）
        let stringRoom = ClassroomInfo.fromJson([
            "classroomName": "B202",
            "placeNum": "88",
            "id": ["classroomNumber": "B202"],
        ] as [String: Any])
        XCTAssertEqual(stringRoom.placeNum, 88)
        XCTAssertEqual(stringRoom.classroomNumber, "B202")
        XCTAssertEqual(stringRoom.id, "B202")
    }

    func testTimeSlotFromJson() {
        let slot = ClassroomTimeSlot.fromJson([
            "id": [
                "campusNumber": "1",
                "teachingBuildingNumber": "12",
                "classroomNumber": "A101",
                "xq": NSNumber(value: 1),
                "sessionstart": NSNumber(value: 3),
            ] as [String: Any],
            "continuingsession": NSNumber(value: 2),
            "occupancymoduleId": "06",
        ])
        XCTAssertEqual(slot.xq, 1)
        XCTAssertEqual(slot.sessionstart, 3)
        XCTAssertEqual(slot.continuingsession, 2)
        XCTAssertEqual(slot.occupancymoduleId, "06")
        XCTAssertEqual(slot.status, .inClass)
    }

    func testTimeSlotContinuingSessionDefaultsToOne() {
        // 缺失 / 0 / 负数 → 至少占 1 节
        for raw in [nil, NSNumber(value: 0), NSNumber(value: -2)] {
            var json: [String: Any] = [
                "id": ["sessionstart": 8],
            ]
            if let raw { json["continuingsession"] = raw }
            let slot = ClassroomTimeSlot.fromJson(json)
            XCTAssertEqual(slot.continuingsession, 1, "raw=\(String(describing: raw))")
        }
    }

    // MARK: - occupancymoduleId → 状态映射

    func testStatusByOccupancyModule() {
        XCTAssertEqual(ClassroomPeriodStatus(occupancymoduleId: "06"), .inClass)
        XCTAssertEqual(ClassroomPeriodStatus(occupancymoduleId: "07"), .exam)
        XCTAssertEqual(ClassroomPeriodStatus(occupancymoduleId: "14"), .experiment)
        XCTAssertEqual(ClassroomPeriodStatus(occupancymoduleId: "room"), .borrowed)
        // 其余（含空串、未知码）→ 空闲
        XCTAssertEqual(ClassroomPeriodStatus(occupancymoduleId: ""), .free)
        XCTAssertEqual(ClassroomPeriodStatus(occupancymoduleId: "99"), .free)
    }

    func testPeriodStatusMapSpansContinuingSessions() {
        let slots = [
            ClassroomTimeSlot(
                campusNumber: "1", teachingBuildingNumber: "12", classroomNumber: "A101",
                xq: 1, sessionstart: 3, continuingsession: 2,
                timestatenumber: "", occupancymoduleId: "06"),
            ClassroomTimeSlot(
                campusNumber: "1", teachingBuildingNumber: "12", classroomNumber: "A101",
                xq: 1, sessionstart: 8, continuingsession: 1,
                timestatenumber: "", occupancymoduleId: "room"),
        ]
        let map = classroomPeriodStatusMap(slots)
        XCTAssertEqual(map[3], .inClass)
        XCTAssertEqual(map[4], .inClass)   // 连续 2 节
        XCTAssertNil(map[5])
        XCTAssertEqual(map[8], .borrowed)
    }

    // MARK: - 查询结果（端到端 JSON → 模型）

    /// 真实 jasInfo 响应结构样本（字段值虚构，结构与抓包一致）
    private static let availabilityBody = #"{"classrooms":[{"classroomName":"一教A101","classroomStatusCode":"03","classroomTypeCode":"1","id":{"campusNumber":"1","classroomNumber":"A101","teachingBuildingNumber":"12"},"placeNum":"120","remark":"多媒体教室","sfkjy":"是"},{"classroomName":"一教A102","classroomStatusCode":"03","classroomTypeCode":"1","id":{"campusNumber":"1","classroomNumber":"A102","teachingBuildingNumber":"12"},"placeNum":150,"remark":"","sfkjy":"否"}],"classroomTime":[{"id":{"campusNumber":"1","classroomNumber":"A101","teachingBuildingNumber":"12","xq":1,"sessionstart":1},"continuingsession":2,"timestatenumber":"","occupancymoduleId":"06"},{"id":{"campusNumber":"1","classroomNumber":"A102","teachingBuildingNumber":"12","xq":1,"sessionstart":1},"continuingsession":1,"timestatenumber":"","occupancymoduleId":"07"}],"date":"2026-03-02","jxzc":1}"#

    private func parseAvailability() throws -> ClassroomQueryResult {
        let json = try SafeJSON.parseObject(Self.availabilityBody, api: "classroomUseStatus/jasInfo")
        return ClassroomQueryResult.fromJson(json)
    }

    func testQueryResultFromJson() throws {
        let result = try parseAvailability()
        XCTAssertEqual(result.date, "2026-03-02")
        XCTAssertEqual(result.jxzc, 1)
        XCTAssertEqual(result.classrooms.count, 2)

        let a101 = result.classrooms[0]
        XCTAssertEqual(a101.classroomNumber, "A101")
        XCTAssertEqual(a101.placeNum, 120)     // 数字字符串
        XCTAssertEqual(a101.remark, "多媒体教室")
        XCTAssertEqual(a101.sfkjy, "是")
        XCTAssertEqual(result.classrooms[1].placeNum, 150)   // 数值型
    }

    func testSlotsForAndPeriodStatusMap() throws {
        let result = try parseAvailability()
        let slots = result.slotsFor("A101")
        XCTAssertEqual(slots.count, 1)
        XCTAssertEqual(slots[0].sessionstart, 1)

        let map = result.periodStatusMap("A101")
        XCTAssertEqual(map[1], .inClass)
        XCTAssertEqual(map[2], .inClass)
        XCTAssertNil(map[3])

        XCTAssertEqual(result.periodStatusMap("A102")[1], .exam)
        XCTAssertTrue(result.periodStatusMap("A999").isEmpty)   // 未知教室 → 空表
    }

    func testRoomsFreeFilter() throws {
        let result = try parseAvailability()
        // A101 第 1-2 节上课；A102 第 1 节考试 → 第 1-2 节区间全空闲者：无
        XCTAssertTrue(result.rooms(freeBetween: 1, 2).isEmpty)
        // 第 3 节起都空闲
        XCTAssertEqual(result.rooms(freeBetween: 3, 12).map(\.classroomNumber), ["A101", "A102"])
        // 第 2 节只有 A102 空闲（A101 连上两节）
        XCTAssertEqual(result.rooms(freeBetween: 2, 2).map(\.classroomNumber), ["A102"])
    }

    // MARK: - index 页 HTML 解析

    /// index 页隐藏 input 结构样本（zhjw 模板单引号包裹 JSON）
    private static let indexHtml = """
    <!DOCTYPE html><html><head><title>教室使用情况</title></head><body>
    <input type="hidden" id="xqList" value='[{"campusName":"江安","campusNumber":"1"},{"campusName":"望江","campusNumber":"2"},{"campusName":"华西","campusNumber":"3"}]'>
    <input type="hidden" id="jxlList" value='[{"teachingBuildingName":"第一教学楼（B座）","id":{"campusNumber":"1","teachingBuildingNumber":12}},{"teachingBuildingName":"东区综合楼","id":{"campusNumber":"2","teachingBuildingNumber":"31"}}]'>
    <input type="hidden" id="classroomTypes" value='[]'>
    </body></html>
    """

    func testParseClassroomIndex() throws {
        let index = try ZhjwApiService.parseClassroomIndex(html: Self.indexHtml)
        XCTAssertEqual(index.campuses.map(\.campusName), ["江安", "望江", "华西"])
        XCTAssertEqual(index.campuses.map(\.campusNumber), ["1", "2", "3"])
        XCTAssertEqual(index.buildings.count, 2)
        XCTAssertEqual(index.buildings[0].teachingBuildingName, "第一教学楼（B座）")
        XCTAssertEqual(index.buildings[0].teachingBuildingNumber, "12")   // 数值 → 字符串
        XCTAssertEqual(index.buildings[0].campusNumber, "1")
        XCTAssertEqual(index.buildings[1].teachingBuildingNumber, "31")
    }

    func testParseClassroomIndexValueWithInnerDoubleQuotes() throws {
        // 单引号包裹的 value 内部含双引号（JSON 本体），必须完整提取
        let html = #"<input type='hidden' id="xqList" value='[{"campusName":"江安","campusNumber":"1"}]'><input id="jxlList" type="hidden" value='[{"teachingBuildingName":"一教","id":{"campusNumber":"1","teachingBuildingNumber":1}}]'>"#
        let index = try ZhjwApiService.parseClassroomIndex(html: html)
        XCTAssertEqual(index.campuses.count, 1)
        XCTAssertEqual(index.campuses[0].campusName, "江安")
        XCTAssertEqual(index.buildings.count, 1)
    }

    func testParseClassroomIndexThrowsWhenInputsMissing() {
        // 页面无 xqList / jxlList（如错误页）→ 明确异常
        XCTAssertThrowsError(try ZhjwApiService.parseClassroomIndex(html: "<html>error</html>"))
        // 只有 xqList 没有 jxlList → 仍抛
        let partial = #"<input id="xqList" value='[{"campusName":"江安","campusNumber":"1"}]'>"#
        XCTAssertThrowsError(try ZhjwApiService.parseClassroomIndex(html: partial))
        // value 为空串（[^']+ 语义）→ 视为缺失
        let empty = #"<input id="xqList" value=''>"#
        XCTAssertThrowsError(try ZhjwApiService.parseClassroomIndex(html: empty))
    }

    // MARK: - 当前节次计算（对应 _currentPeriod）

    private var slots: [TimeSlot] {
        [
            TimeSlot(startHour: 8, startMinute: 0, endHour: 8, endMinute: 45),
            TimeSlot(startHour: 8, startMinute: 55, endHour: 9, endMinute: 40),
        ]
    }

    func testCurrentPeriodInClassAndBreak() {
        // 08:20 第 1 节内
        XCTAssertEqual(ClassroomTimeMath.currentPeriod(timeSlots: slots, minuteOfDay: 8 * 60 + 20), 1)
        // 09:10 第 2 节内
        XCTAssertEqual(ClassroomTimeMath.currentPeriod(timeSlots: slots, minuteOfDay: 9 * 60 + 10), 2)
        // 08:50 课间（第 1 节结束 ~ 第 2 节开始）→ 下一节
        XCTAssertEqual(ClassroomTimeMath.currentPeriod(timeSlots: slots, minuteOfDay: 8 * 60 + 50), 2)
    }

    func testCurrentPeriodPreClassLead() {
        // 07:55（第一节前 15 分钟预备期内）→ 第 1 节
        XCTAssertEqual(ClassroomTimeMath.currentPeriod(timeSlots: slots, minuteOfDay: 7 * 60 + 55), 1)
        // 07:44（早于 15 分钟预备期）→ nil
        XCTAssertNil(ClassroomTimeMath.currentPeriod(timeSlots: slots, minuteOfDay: 7 * 60 + 44))
    }

    func testCurrentPeriodOutsideSchedule() {
        // 晚于最后一节结束 → nil
        XCTAssertNil(ClassroomTimeMath.currentPeriod(timeSlots: slots, minuteOfDay: 10 * 60))
        // 空时间表 → nil
        XCTAssertNil(ClassroomTimeMath.currentPeriod(timeSlots: [], minuteOfDay: 500))
    }
}
