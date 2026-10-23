import Foundation
import XCTest
@testable import BugaoshanSwift

/// 教室列表的节次筛选、排序与「能空多久」（ClassroomListLogic）
final class ClassroomListLogicTests: XCTestCase {

    private func room(_ name: String, seats: Int = 100) -> ClassroomInfo {
        ClassroomInfo(
            classroomName: name, classroomStatusCode: "", classroomTypeCode: "",
            campusNumber: "1", classroomNumber: name, teachingBuildingNumber: "12",
            placeNum: seats, remark: "", sfkjy: "")
    }

    private func slot(_ room: String, _ periods: ClosedRange<Int>, _ module: String = "06") -> ClassroomTimeSlot {
        ClassroomTimeSlot(
            campusNumber: "1", teachingBuildingNumber: "12", classroomNumber: room,
            xq: 5, sessionstart: periods.lowerBound, continuingsession: periods.count,
            timestatenumber: "", occupancymoduleId: module)
    }

    /// B101 第 1-2 节上课、第 8-9 节考试；B205 第 5-12 节上课；B1001 全天空闲；B302 第 3-6 节借用
    private var result: ClassroomQueryResult {
        ClassroomQueryResult(
            classrooms: [room("B1001", seats: 60), room("B205", seats: 200), room("B101", seats: 120), room("B302", seats: 90)],
            classroomTime: [
                slot("B101", 1...2), slot("B101", 8...9, "07"),
                slot("B205", 5...12),
                slot("B302", 3...6, "room"),
            ],
            date: "2026-10-23", jxzc: 8)
    }

    private func names(_ rooms: [ClassroomInfo]) -> [String] { rooms.map(\.classroomName) }

    // MARK: - 排序

    func testDefaultSortIsRoomNumberAscendingNumericAware() {
        let rooms = ClassroomListLogic.rooms(in: result, freeDuring: nil, sort: .roomNumber, referencePeriod: 3)
        // 数字感知：B205 在 B1001 之前（字典序会把 B1001 排到 B205 前面）
        XCTAssertEqual(names(rooms), ["B101", "B205", "B302", "B1001"])
    }

    func testFreeLongestPutsFreeNowFirstThenSoonestFree() {
        // 参考第 3 节：B1001 空到末节，B205 空到第 4 节，B101 空到第 7 节；B302 借用到第 6 节
        let rooms = ClassroomListLogic.rooms(in: result, freeDuring: nil, sort: .freeLongest, referencePeriod: 3)
        XCTAssertEqual(names(rooms), ["B1001", "B101", "B205", "B302"])

        // 参考第 6 节：B205 之后一直被占用，垫底；B302 第 6 节后空闲，排在它前面
        let later = ClassroomListLogic.rooms(in: result, freeDuring: nil, sort: .freeLongest, referencePeriod: 6)
        XCTAssertEqual(names(later), ["B1001", "B101", "B302", "B205"])
    }

    func testFreeLongestFallsBackToRoomNumberWithoutReferencePeriod() {
        // 别的日期 / 今天课后：没有参考节次，按教室号
        let rooms = ClassroomListLogic.rooms(in: result, freeDuring: nil, sort: .freeLongest, referencePeriod: nil)
        XCTAssertEqual(names(rooms), ["B101", "B205", "B302", "B1001"])
        XCTAssertEqual(ClassroomListLogic.effectiveSort(.freeLongest, referencePeriod: nil), .roomNumber)
        XCTAssertEqual(ClassroomListLogic.effectiveSort(.mostSeats, referencePeriod: nil), .mostSeats)
    }

    func testMostFreeAndMostSeats() {
        // 空闲节数：B1001 12、B101 8、B302 8、B205 4（同为 8 节按教室号）
        let mostFree = ClassroomListLogic.rooms(in: result, freeDuring: nil, sort: .mostFree, referencePeriod: nil)
        XCTAssertEqual(names(mostFree), ["B1001", "B101", "B302", "B205"])

        let mostSeats = ClassroomListLogic.rooms(in: result, freeDuring: nil, sort: .mostSeats, referencePeriod: nil)
        XCTAssertEqual(names(mostSeats), ["B205", "B101", "B302", "B1001"])
    }

    // MARK: - 筛选

    func testPeriodFilterKeepsRoomsFreeForWholeRange() {
        // 第 5-9 节：B205 上课、B101 第 8-9 节考试、B302 第 5-6 节借用 → 只剩 B1001
        let afternoon = ClassroomPeriodFilter.custom(start: 5, end: 9).periods(currentPeriod: nil)
        XCTAssertEqual(names(ClassroomListLogic.rooms(in: result, freeDuring: afternoon, sort: .roomNumber, referencePeriod: nil)),
                       ["B1001"])
        // 第 1-4 节：B101 第 1-2 节、B302 第 3-4 节被占 → B205、B1001
        let morning = ClassroomPeriodFilter.custom(start: 1, end: 4).periods(currentPeriod: nil)
        XCTAssertEqual(names(ClassroomListLogic.rooms(in: result, freeDuring: morning, sort: .roomNumber, referencePeriod: nil)),
                       ["B205", "B1001"])
        // 「现在」= 当前节次单节：第 3 节 B302 借用、B101/B205/B1001 空闲
        let now = ClassroomPeriodFilter.now.periods(currentPeriod: 3)
        XCTAssertEqual(names(ClassroomListLogic.rooms(in: result, freeDuring: now, sort: .roomNumber, referencePeriod: 3)),
                       ["B101", "B205", "B1001"])
    }

    func testFilterRanges() {
        XCTAssertNil(ClassroomPeriodFilter.all.periods(currentPeriod: 3))
        XCTAssertEqual(ClassroomPeriodFilter.now.periods(currentPeriod: 3), 3...3)
        // 「现在」只在今天上课时段生效
        XCTAssertNil(ClassroomPeriodFilter.now.periods(currentPeriod: nil))
        // 自定义起止颠倒时自动调正
        XCTAssertEqual(ClassroomPeriodFilter.custom(start: 7, end: 5).periods(currentPeriod: nil), 5...7)
    }

    // MARK: - 能空多久

    func testAvailability() {
        let maps = result.statusMapsByRoom()
        XCTAssertEqual(ClassroomListLogic.availability(maps["B101"] ?? [:], from: 3), .free(through: 7))
        XCTAssertEqual(ClassroomListLogic.availability(maps["B101"] ?? [:], from: 1), .busy(through: 2))
        XCTAssertEqual(ClassroomListLogic.availability(maps["B205"] ?? [:], from: 5), .busy(through: 12))
        // 没有任何占用记录 → 空到末节
        XCTAssertEqual(ClassroomListLogic.availability([:], from: 10), .free(through: 12))
        XCTAssertEqual(ClassroomListLogic.availability([:], from: 12), .free(through: 12))
    }

    func testReferencePeriod() {
        let slots = ScheduleConfig.jiangAnTimeSlots
        // 07:00（早于第一节预备期）按第 1 节算
        XCTAssertEqual(ClassroomListLogic.referencePeriod(timeSlots: slots, minuteOfDay: 7 * 60), 1)
        // 12:30 午休 → 下一节（第 5 节）
        XCTAssertEqual(ClassroomListLogic.referencePeriod(timeSlots: slots, minuteOfDay: 12 * 60 + 30), 5)
        // 第 12 节下课后 → 没有参考节次
        XCTAssertNil(ClassroomListLogic.referencePeriod(timeSlots: slots, minuteOfDay: 22 * 60))
        XCTAssertNil(ClassroomListLogic.referencePeriod(timeSlots: [], minuteOfDay: 7 * 60))
    }
}
