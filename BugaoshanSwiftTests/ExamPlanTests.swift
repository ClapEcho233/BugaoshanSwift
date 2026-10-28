import Foundation
import XCTest
@testable import BugaoshanSwift

/// 考表：真实页面解析、展示口径（课名去前缀、考场拆分、空值）、页面分组、ICS 标题与 UID
final class ExamPlanTests: XCTestCase {

    private func bj(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0) -> Date {
        BeijingTime.date(year: y, month: mo, day: d, hour: h, minute: mi)
    }

    /// 2026-10-28 真实考表页的考试时间轴部分（水印里的学号换成占位数字）
    private func realPage() throws -> String {
        let url = try XCTUnwrap(Bundle(for: type(of: self)).url(forResource: "exam_plan", withExtension: "html"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func exam(
        _ name: String, _ date: String, _ range: String, kind: String? = nil,
        location: String = "江安 综合楼C座 C206", seat: String = "18"
    ) -> ExamInfo {
        ExamInfo(courseName: name, week: "10", date: date, weekday: "", timeRange: range,
                 location: location, seatNumber: seat, ticketNumber: "", tip: "无", examName: kind)
    }

    // MARK: - 解析

    func testParseRealPage() throws {
        let exams = ZhjwApiService.parseExamCards(try realPage())
        XCTAssertEqual(exams.count, 2)

        let first = exams[0]
        XCTAssertEqual(first.courseName, "（201018030-41）概率统计（理工）")
        XCTAssertEqual(first.examName, "期中考试")
        XCTAssertEqual(first.week, "10")
        XCTAssertEqual(first.date, "2026-11-07")
        XCTAssertEqual(first.weekday, "星期六")
        XCTAssertEqual(first.timeRange, "16:30-18:00")
        XCTAssertEqual(first.location, "江安 综合楼C座 C206")
        XCTAssertEqual(first.seatNumber, "18")
        // 没有准考证号时原文是 &nbsp; 后一段换行缩进
        XCTAssertEqual(first.ticketNumber, "")
        XCTAssertEqual(first.tip, "无")

        // 周日挂到下一周（与 ScheduleConfig.teachingWeek 同口径）
        let second = exams[1]
        XCTAssertEqual(second.courseName, "（202028020-08）大学物理（理工）Ⅲ-2")
        XCTAssertEqual(second.week, "11")
        XCTAssertEqual(second.weekday, "星期日")
        XCTAssertEqual(second.location, "江安 综合楼C座 C303")
        XCTAssertEqual(second.seatNumber, "55")
        XCTAssertNotEqual(first.id, second.id)
    }

    func testParseEndedExamWithTicketAndTip() {
        let html = """
        <div class="widget-box widget-color-grey collapsed">
            <div class="widget-header widget-header-small">
                <h5 class="widget-title smaller">（101018010-01）高等数学（已结束）</h5>
            </div>
            <div class="widget-body">
                <div class="widget-main" style="position: relative;">
                    考试名称:&nbsp;期末考试</br>
                    考试时间:&nbsp;19周&nbsp;2027-01-08&nbsp;星期五&nbsp;08:30-10:30</br>
                    地点:&nbsp;望江&nbsp;基础教学楼A座&nbsp;A305</br>
                    座位号:&nbsp;7</br> 准考证号:&nbsp;202701080011</br>
                    <span style='color: red;'>考试提示信息：&nbsp;携带学生证</span>
                </div>
            </div>
        </div>
        </div>
        """
        let exams = ZhjwApiService.parseExamCards(html)
        XCTAssertEqual(exams.count, 1)
        XCTAssertEqual(exams[0].courseName, "（101018010-01）高等数学")
        XCTAssertEqual(exams[0].examName, "期末考试")
        XCTAssertEqual(exams[0].ticket, "202701080011")
        XCTAssertEqual(exams[0].notice, "携带学生证")
        XCTAssertEqual(exams[0].place, ExamPlace(room: "A305", area: "望江 · 基础教学楼A座"))
    }

    /// 旧版缓存（UserDefaults home_exam_cache_v1）没有 examName 字段，照样能读
    func testDecodesCacheWithoutExamName() throws {
        let json = #"""
        {"courseName":"高等数学","week":"18","date":"2027-01-08","weekday":"星期五","timeRange":"08:30-10:30",
         "location":"江安 一教A座 A101","seatNumber":"23","ticketNumber":"\n\t\t","tip":"无"}
        """#
        let exam = try JSONDecoder().decode(ExamInfo.self, from: Data(json.utf8))
        XCTAssertNil(exam.examName)
        XCTAssertNil(exam.kindLabel)
        XCTAssertNil(exam.ticket)
    }

    // MARK: - 展示口径

    func testDisplayNameStripsCourseCode() {
        XCTAssertEqual(ExamInfo.splitCourseName("（201018030-41）概率统计（理工）").code, "201018030-41")
        XCTAssertEqual(ExamInfo.splitCourseName("（201018030-41）概率统计（理工）").name, "概率统计（理工）")
        XCTAssertEqual(ExamInfo.splitCourseName("(202028020-08) 大学物理（理工）Ⅲ-2").name, "大学物理（理工）Ⅲ-2")
        // 课名里的括号不是课号
        XCTAssertNil(ExamInfo.splitCourseName("（理工）概率统计").code)
        XCTAssertEqual(ExamInfo.splitCourseName("大学英语(2)").name, "大学英语(2)")
        // 只有前缀没有课名时保留原文
        XCTAssertEqual(ExamInfo.splitCourseName("（201018030-41）").name, "（201018030-41）")
    }

    func testPlaceAndEmptyFields() {
        XCTAssertEqual(ExamPlace(location: "江安 综合楼C座 C206"), ExamPlace(room: "C206", area: "江安 · 综合楼C座"))
        XCTAssertEqual(ExamPlace(location: "C206"), ExamPlace(room: "C206"))
        XCTAssertNil(ExamPlace(location: "未知"))
        XCTAssertNil(ExamPlace(location: "  "))

        let unknown = exam("A", "未知", "未知", location: "未知", seat: "未知")
        XCTAssertNil(unknown.seat)
        XCTAssertNil(unknown.place)
        XCTAssertNil(unknown.notice)
        XCTAssertNil(unknown.interval)
    }

    // MARK: - 分组

    func testSections() {
        let now = bj(2026, 11, 7, 17)
        let exams = [
            exam("后天", "2026-11-09", "08:30-10:30"),
            exam("进行中", "2026-11-07", "16:30-18:00"),
            exam("上周", "2026-10-31", "14:00-16:00"),
            exam("待定", "未知", "未知", kind: "期末考试"),
            exam("今天早上", "2026-11-07", "08:30-10:30"),
        ]
        let sections = ExamPlanSections.make(exams, now: now)
        XCTAssertEqual(sections.upcoming.map(\.exam.courseName), ["进行中", "后天"])
        XCTAssertEqual(sections.undated.map(\.courseName), ["待定"])
        XCTAssertEqual(sections.past.map(\.exam.courseName), ["今天早上", "上周"])
    }

    // MARK: - ICS

    func testExamIcsTitleAndUid() {
        let midterm = exam("（201018030-41）概率统计（理工）", "2026-11-07", "16:30-18:00", kind: "期中考试")
        let final = exam("（201018030-41）概率统计（理工）", "2027-01-08", "08:30-10:30", kind: "期末考试")
        let legacy = exam("（201018030-41）概率统计（理工）", "2027-01-08", "08:30-10:30")
        let ics = IcsBuilder.examIcs(exams: [midterm, final, legacy])

        XCTAssertTrue(ics.contains("SUMMARY:概率统计（理工）期中考试"))
        XCTAssertTrue(ics.contains("SUMMARY:概率统计（理工）期末考试"))
        XCTAssertTrue(ics.contains("SUMMARY:概率统计（理工）考试"))
        XCTAssertFalse(ics.contains("201018030-41"))

        let uids = ics.split(separator: "\n").filter { $0.hasPrefix("UID:") }.map(String.init)
        XCTAssertEqual(Set(uids).count, 3, "同一门课的期中、期末各自一个事件")
        // 没有考试名称时与旧版（只按原课名）一致
        let legacyUid = "UID:exam-\(IcsBuilder.uidHash("exam|（201018030-41）概率统计（理工）"))@bugaoshan"
        XCTAssertEqual(uids.last, legacyUid)
        // 座位号「未知」不写进描述
        let unknownSeat = IcsBuilder.examIcs(exams: [exam("A", "2026-11-07", "16:30-18:00", seat: "未知")])
        XCTAssertFalse(unknownSeat.contains("座位号"))
    }
}
