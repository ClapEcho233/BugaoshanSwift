import Foundation
import XCTest
@testable import BugaoshanSwift

/// 课程地点 → 教室查询里的教室、这节课前后的占用（ClassroomCourseLookup）
final class ClassroomCourseLookupTests: XCTestCase {

    // 索引与教室名取自 2026-11-16 模拟器真实数据的格式：楼名「一教A座」「实验室」，
    // 教室名「A411」「二基楼A503」，课程地点是二者直接拼接
    private let campuses = [
        ClassroomCampus(campusName: "望江", campusNumber: "2"),
        ClassroomCampus(campusName: "江安", campusNumber: "1"),
        ClassroomCampus(campusName: "华西", campusNumber: "3"),
    ]

    private let buildings = [
        ClassroomBuilding(campusNumber: "1", teachingBuildingNumber: "1", teachingBuildingName: "一教A座"),
        ClassroomBuilding(campusNumber: "1", teachingBuildingNumber: "2", teachingBuildingName: "一教B座"),
        ClassroomBuilding(campusNumber: "1", teachingBuildingNumber: "3", teachingBuildingName: "实验室"),
        ClassroomBuilding(campusNumber: "1", teachingBuildingNumber: "4", teachingBuildingName: "综合楼C座"),
        // 望江也有一栋「实验室」：课程校区为空时要按江安优先
        ClassroomBuilding(campusNumber: "2", teachingBuildingNumber: "9", teachingBuildingName: "实验室"),
        ClassroomBuilding(campusNumber: "2", teachingBuildingNumber: "8", teachingBuildingName: "基础教学楼A座"),
    ]

    private func room(_ name: String, number: String) -> ClassroomInfo {
        ClassroomInfo(
            classroomName: name, classroomStatusCode: "", classroomTypeCode: "",
            campusNumber: "1", classroomNumber: number, teachingBuildingNumber: "1",
            placeNum: 80, remark: "", sfkjy: "")
    }

    private func target(_ location: String, campus: String = "江安") -> ClassroomLookupTarget? {
        ClassroomCourseLookup.target(location: location, campusName: campus, campuses: campuses, buildings: buildings)
    }

    // MARK: - 入口

    func testLookupCandidate() {
        XCTAssertTrue(ClassroomCourseLookup.isLookupCandidate("一教A座A411"))
        // 没有编号的教室也给入口
        XCTAssertTrue(ClassroomCourseLookup.isLookupCandidate("一教A座水上报告厅"))
        XCTAssertFalse(ClassroomCourseLookup.isLookupCandidate(""))
        XCTAssertFalse(ClassroomCourseLookup.isLookupCandidate("  "))
        // 楼名与教室名相同的场馆
        XCTAssertFalse(ClassroomCourseLookup.isLookupCandidate("未来游泳馆未来游泳馆"))
    }

    // MARK: - 找楼

    func testTargetSplitsBuildingAndRoom() {
        let found = target("一教A座A411")
        XCTAssertEqual(found?.campus.campusNumber, "1")
        XCTAssertEqual(found?.building.teachingBuildingName, "一教A座")
        XCTAssertEqual(found?.roomName, "A411")

        let lab = target("实验室二基楼A503")
        XCTAssertEqual(lab?.building.teachingBuildingNumber, "3")
        XCTAssertEqual(lab?.roomName, "二基楼A503")
    }

    func testTargetUsesCourseCampusThenFallsBack() {
        // 课程在望江：取望江那栋「实验室」
        XCTAssertEqual(target("实验室101", campus: "望江")?.building.teachingBuildingNumber, "9")
        // 校区为空：所有校区里找，同名楼江安优先
        XCTAssertEqual(target("实验室101", campus: "")?.building.teachingBuildingNumber, "3")
        // 写的校区里没有这栋楼：退回所有校区
        XCTAssertEqual(target("基础教学楼A座A101", campus: "江安")?.campus.campusNumber, "2")
    }

    func testTargetPrefersLongestBuildingName() {
        let withShortName = buildings + [
            ClassroomBuilding(campusNumber: "1", teachingBuildingNumber: "5", teachingBuildingName: "一教"),
        ]
        let found = ClassroomCourseLookup.target(
            location: "一教A座A411", campusName: "江安", campuses: campuses, buildings: withShortName)
        XCTAssertEqual(found?.building.teachingBuildingName, "一教A座")
        XCTAssertEqual(found?.roomName, "A411")
    }

    func testTargetNormalizesSpacesAndFullWidth() {
        XCTAssertEqual(target("一教A座 a411")?.roomName, "A411")
        XCTAssertEqual(target("一教Ａ座Ａ４１１")?.building.teachingBuildingNumber, "1")
    }

    func testTargetNotFound() {
        // 手动录入的简写、场馆、只有楼名没有教室
        XCTAssertNil(target("一教A411"))
        XCTAssertNil(target("未来游泳馆"))
        XCTAssertNil(target("一教A座"))
        XCTAssertNil(target(""))
    }

    // MARK: - 找教室

    func testRoomMatchesNameAfterBuilding() throws {
        let result = ClassroomQueryResult(
            classrooms: [room("A410", number: "x1"), room("A411", number: "x2")],
            classroomTime: [], date: "2026-11-17", jxzc: 12)
        let found = try XCTUnwrap(target("一教A座A411"))
        XCTAssertEqual(ClassroomCourseLookup.room(for: found, location: "一教A座A411", in: result)?.classroomNumber, "x2")
        let missing = try XCTUnwrap(target("一教A座A499"))
        XCTAssertNil(ClassroomCourseLookup.room(for: missing, location: "一教A座A499", in: result))
    }

    func testRoomFallsBackToFullLocation() throws {
        // 有的楼教室名自带楼名时，按整个地点也能对上
        let result = ClassroomQueryResult(
            classrooms: [room("一教A座A411", number: "x2")],
            classroomTime: [], date: "2026-11-17", jxzc: 12)
        let found = try XCTUnwrap(target("一教A座A411"))
        XCTAssertEqual(ClassroomCourseLookup.room(for: found, location: "一教A座A411", in: result)?.classroomNumber, "x2")
    }

    // MARK: - 课前课后

    func testNeighborsFreeAndBusy() {
        // 第 1-2 节上课，3-4 节是本课，5 节考试、6 节上课，7-12 空
        let map: [Int: ClassroomPeriodStatus] = [
            1: .inClass, 2: .inClass, 3: .inClass, 4: .inClass, 5: .exam, 6: .inClass,
        ]
        let neighbors = ClassroomCourseLookup.neighbors(of: 3...4, statusMap: map)
        XCTAssertEqual(neighbors.before, .busy(.inClass, from: 1, through: 2))
        // 不同的占用状态连成一段，状态取紧挨着本课的那一节
        XCTAssertEqual(neighbors.after, .busy(.exam, from: 5, through: 6))

        let evening = ClassroomCourseLookup.neighbors(of: 10...11, statusMap: map)
        XCTAssertEqual(evening.before, .free(from: 7, through: 9))
        XCTAssertEqual(evening.after, .free(from: 12, through: 12))
    }

    func testNeighborsAtDayEdges() {
        let firstClass = ClassroomCourseLookup.neighbors(of: 1...2, statusMap: [:])
        XCTAssertEqual(firstClass.before, .none)
        XCTAssertEqual(firstClass.after, .free(from: 3, through: 12))

        let lastClass = ClassroomCourseLookup.neighbors(of: 11...12, statusMap: [10: .borrowed])
        XCTAssertEqual(lastClass.before, .busy(.borrowed, from: 10, through: 10))
        XCTAssertEqual(lastClass.after, .none)
    }

    func testOrderedCampusesPutsJiangAnFirst() {
        XCTAssertEqual(ClassroomListLogic.orderedCampuses(campuses).map(\.campusNumber), ["1", "2", "3"])
    }
}
