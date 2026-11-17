import CoreImage.CIFilterBuiltins
import CoreLocation
import XCTest
@testable import BugaoshanSwift

/// 知到页面的展示口径：坐标换算、手势轨迹、状态映射、时间文案。不联网
final class ZhidaoDisplayTests: XCTestCase {

    // MARK: 坐标

    /// 参考值来自公开的 coordtransform（gcj02tobd09(116.404, 39.915)）
    func testGCJ02ToBD09MatchesPublishedVector() {
        let location = ZhidaoGeo.bd09(fromGCJ02: CLLocationCoordinate2D(latitude: 39.915, longitude: 116.404))
        XCTAssertEqual(location.bd09Longitude, 116.41036949371029, accuracy: 1e-9)
        XCTAssertEqual(location.bd09Latitude, 39.92133699351021, accuracy: 1e-9)
    }

    func testWGS84GoesThroughGCJ02BeforeBD09() {
        let wgs = CLLocationCoordinate2D(latitude: 30.6303, longitude: 104.0836)
        let direct = ZhidaoGeo.bd09(fromWGS84: wgs)
        let chained = ZhidaoGeo.bd09(fromGCJ02: ChingaoGeo.wgs84ToGCJ02(wgs))
        XCTAssertEqual(direct, chained)
        // 望江校区一带 WGS-84 → BD-09 偏移约东 0.0091°、北 0.0034°（量级核对，防止只加了一层偏移）
        XCTAssertEqual(direct.bd09Longitude - wgs.longitude, 0.0091, accuracy: 0.0005)
        XCTAssertEqual(direct.bd09Latitude - wgs.latitude, 0.0034, accuracy: 0.0005)
    }

    // MARK: 手势

    func testGesturePathUsesRowMajorDigitsAndMinimumFour() {
        var path = ZhidaoGesturePath()
        for point in [1, 4, 7] { path.append(point) }
        XCTAssertFalse(path.isComplete)
        path.append(8)
        XCTAssertTrue(path.isComplete)
        XCTAssertEqual(path.string, "1478")
    }

    func testGesturePathFillsSkippedMiddlePoint() {
        var row = ZhidaoGesturePath()
        row.append(1); row.append(3)
        XCTAssertEqual(row.points, [1, 2, 3])

        var diagonal = ZhidaoGesturePath()
        diagonal.append(3); diagonal.append(7)
        XCTAssertEqual(diagonal.points, [3, 5, 7])

        // 中间点已选过：不重复补
        var visited = ZhidaoGesturePath()
        visited.append(5); visited.append(1); visited.append(9)
        XCTAssertEqual(visited.points, [5, 1, 9])

        // 「日」字形（马步）之间没有格点
        var knight = ZhidaoGesturePath()
        knight.append(1); knight.append(8)
        XCTAssertEqual(knight.points, [1, 8])
    }

    func testGesturePathIgnoresRepeatsAndOutOfRange() {
        var path = ZhidaoGesturePath()
        for point in [2, 2, 0, 10, 5, 2] { path.append(point) }
        XCTAssertEqual(path.points, [2, 5])
        path.reset()
        XCTAssertTrue(path.points.isEmpty)
        XCTAssertEqual(path.string, "")
    }

    func testMiddlePointTable() {
        XCTAssertEqual(ZhidaoGesturePath.middle(between: 1, and: 9), 5)
        XCTAssertEqual(ZhidaoGesturePath.middle(between: 7, and: 1), 4)
        XCTAssertEqual(ZhidaoGesturePath.middle(between: 4, and: 6), 5)
        XCTAssertEqual(ZhidaoGesturePath.middle(between: 2, and: 8), 5)
        XCTAssertNil(ZhidaoGesturePath.middle(between: 1, and: 2))
        XCTAssertNil(ZhidaoGesturePath.middle(between: 1, and: 6))
        XCTAssertNil(ZhidaoGesturePath.middle(between: 5, and: 9))
    }

    // MARK: 状态

    func testDetailStatusMapping() {
        XCTAssertEqual(ZhidaoSignInState(status: 0), .deleted)
        XCTAssertEqual(ZhidaoSignInState(status: 1), .missed)
        XCTAssertEqual(ZhidaoSignInState(status: 2), .signed)
        XCTAssertEqual(ZhidaoSignInState(status: 3), .open)
        XCTAssertNil(ZhidaoSignInState(status: 4))
        XCTAssertNil(ZhidaoSignInState(status: nil))
    }

    func testRecordShowsOnlySignedOrMissed() {
        func record(_ status: Int?) -> ZhidaoSignInRecord {
            ZhidaoSignInRecord(id: "1", status: status, type: 2, checkedAt: nil, reason: nil, remark: nil)
        }
        XCTAssertEqual(record(2).state, .signed)
        XCTAssertEqual(record(1).state, .missed)
        XCTAssertNil(record(3).state)
        XCTAssertNil(record(0).state)
        XCTAssertNil(record(nil).state)
    }

    func testKindKeepsUnknownTypes() {
        XCTAssertEqual(ZhidaoSignInKind(type: 1), .location)
        XCTAssertEqual(ZhidaoSignInKind(type: 2), .gesture)
        XCTAssertEqual(ZhidaoSignInKind(type: 3), .qrCode)
        XCTAssertEqual(ZhidaoSignInKind(type: 5), .other(5))
    }

    // MARK: 二维码图片识别（相册截图）

    func testDecodesQRCodeFromImage() async throws {
        let content = "https://example.com/sign?code=测试+abc&t=1794787210000"
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        let output = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        // 加一圈白边，模拟截图里的静区
        let padded = output.composited(over: CIImage(color: .white).cropped(to: output.extent.insetBy(dx: -60, dy: -60)))
        let image = try XCTUnwrap(CIContext().createCGImage(padded, from: padded.extent))
        let decoded = await ZhidaoQRDecoder.decode(image)
        XCTAssertEqual(decoded, content)
    }

    func testImageWithoutQRCodeDecodesToNil() async throws {
        let blank = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 200))
        let image = try XCTUnwrap(CIContext().createCGImage(blank, from: blank.extent))
        let decoded = await ZhidaoQRDecoder.decode(image)
        XCTAssertNil(decoded)
    }

    // MARK: 时间

    func testCountdownFormat() {
        XCTAssertEqual(ZhidaoTimeDisplay.countdown(0), "00:00")
        XCTAssertEqual(ZhidaoTimeDisplay.countdown(-5), "00:00")
        XCTAssertEqual(ZhidaoTimeDisplay.countdown(65.9), "01:05")
        XCTAssertEqual(ZhidaoTimeDisplay.countdown(3_725), "1:02:05")
    }

    func testCourseRangeUsesBeijingDates() {
        // 北京 2026-09-01 00:30 = UTC 8-31 16:30：设备时区不同也按北京日期
        let start = BeijingTime.date(year: 2026, month: 9, day: 1, hour: 0, minute: 30)
        let end = BeijingTime.date(year: 2027, month: 1, day: 10, hour: 23)
        XCTAssertEqual(ZhidaoTimeDisplay.courseRange(start: start, end: end), "2026.09.01 – 2027.01.10")
        XCTAssertEqual(ZhidaoTimeDisplay.courseRange(start: start, end: nil), "2026.09.01")
        XCTAssertNil(ZhidaoTimeDisplay.courseRange(start: nil, end: nil))
    }

    func testDayTimeOmitsDateToday() {
        let now = BeijingTime.date(year: 2026, month: 11, day: 16, hour: 12)
        let morning = BeijingTime.date(year: 2026, month: 11, day: 16, hour: 8, minute: 5)
        XCTAssertEqual(ZhidaoTimeDisplay.dayTime(morning, now: now), "08:05")
        let yesterday = BeijingTime.date(year: 2026, month: 11, day: 15, hour: 8, minute: 5)
        XCTAssertTrue(ZhidaoTimeDisplay.dayTime(yesterday, now: now).hasSuffix("08:05"))
        XCTAssertNotEqual(ZhidaoTimeDisplay.dayTime(yesterday, now: now), "08:05")
    }
}
