import Foundation
import WidgetKit

/// 小组件联动：数据变化后刷新时间线，并把小组件需要、但不在共享 SQLite 里的数据镜像到 App Group。
/// 课表与电费采样小组件直接读 App Group 里的 bugaoshan.db；考表、电费房间、校历、主题色在这里写入。
/// 键名/文件名与小组件 `WidgetShared`、kind 与 `WidgetKind` 一致（小组件不共享 App 代码，改一侧必须同步另一侧）。
/// 校园卡/网费余额刻意不镜像（ProfileLabelsStore 约定余额只驻内存、不落盘）
enum WidgetUpdateService {

    enum Kind {
        static let course = "CourseWidget"
        static let weekSchedule = "WeekScheduleWidget"
        static let exam = "ExamWidget"
        static let electricity = "ElectricityWidget"
        static let term = "TermWidget"
    }

    static let examsKey = "widget_exams_v1"
    static let roomKeyKey = "widget_balance_room_key"
    static let roomNameKey = "widget_balance_room_name"
    static let themeColorKey = "widget_theme_color_argb"
    static let calendarFileName = "widget_academic_calendar.json"

    /// 小组件点按（及 Bark 通知）的深链：bugaoshan://open/<Dock id>（RootView.onOpenURL 处理）；
    /// 电费页可带 `?type=1|2`（BalanceType）直接展示照明/空调，其他值忽略
    static func route(fromDeepLink url: URL) -> AppRoute? {
        guard url.scheme == "bugaoshan", url.host() == "open",
              let dockId = url.pathComponents.dropFirst().first else { return nil }
        let type = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "type" }?.value.flatMap(Int.init)
        let balanceType = [BalanceType.electric, BalanceType.ac].contains(type) ? type : nil
        return AppRoute(dockId: dockId, balanceType: balanceType)
    }

    static func reloadTimelines() {
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func reload(_ kinds: String...) {
        for kind in kinds {
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        }
    }

    private static var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: Constants.appGroupId)
    }

    // MARK: - 考表

    /// 小组件只需要这几个字段（准考证号、提示不出 App）
    private struct ExamSnapshot: Encodable {
        struct Exam: Encodable {
            let courseName: String
            let date: String
            let timeRange: String
            let location: String
            let seatNumber: String
        }

        let fetchedAt: Date
        let exams: [Exam]
    }

    static func examSnapshotData(_ exams: [ExamInfo], fetchedAt: Date) -> Data? {
        let snapshot = ExamSnapshot(
            fetchedAt: fetchedAt,
            exams: exams.map {
                // 课名去掉课程号-课序号前缀（小组件只展示，不需要原文）
                .init(courseName: $0.displayName, date: $0.date, timeRange: $0.timeRange,
                      location: $0.location, seatNumber: $0.seatNumber)
            }
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        // 键序固定：内容不变时字节相同，不重复写入、不白刷新小组件
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(snapshot)
    }

    /// 考表缓存变化（拉取成功 / 换号清空 / 登出）时镜像；nil = 清除（小组件显示「暂无考表」）
    static func publishExams(_ exams: [ExamInfo]?, fetchedAt: Date?) {
        guard let defaults = sharedDefaults else { return }
        if let exams, let fetchedAt, let data = examSnapshotData(exams, fetchedAt: fetchedAt) {
            guard defaults.data(forKey: examsKey) != data else { return }
            defaults.set(data, forKey: examsKey)
        } else {
            guard defaults.object(forKey: examsKey) != nil else { return }
            defaults.removeObject(forKey: examsKey)
        }
        reload(Kind.exam)
    }

    // MARK: - 电费房间

    /// 电费页绑定/解绑后镜像房间（电费小组件按它从共享库取采样）
    static func publishRoom(key: String?, name: String) {
        guard let defaults = sharedDefaults else { return }
        let changed = defaults.string(forKey: roomKeyKey) != key || defaults.string(forKey: roomNameKey) != name
        guard changed else { return }
        if let key {
            defaults.set(key, forKey: roomKeyKey)
            defaults.set(name, forKey: roomNameKey)
        } else {
            defaults.removeObject(forKey: roomKeyKey)
            defaults.removeObject(forKey: roomNameKey)
        }
        reload(Kind.electricity)
    }

    // MARK: - 校历

    /// 校历（缓存或内置）以展开格式写入 App Group 文件，内容不变时不写
    static func publishAcademicCalendar(_ calendar: AcademicCalendarData) {
        guard !calendar.semesters.isEmpty,
              let url = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: Constants.appGroupId)?
                .appendingPathComponent(calendarFileName),
              let data = try? Self.sortedEncoder.encode(calendar)
        else { return }
        guard (try? Data(contentsOf: url)) != data else { return }
        try? data.write(to: url, options: .atomic)
        reload(Kind.term, Kind.course)
    }

    private static var sortedEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    // MARK: - 主题色

    /// App 主题色（ARGB，0 = 跟随系统）：小组件的强调色跟着它
    static func publishThemeColor(_ argb: Int) {
        guard let defaults = sharedDefaults,
              defaults.object(forKey: themeColorKey) as? Int != argb else { return }
        defaults.set(argb, forKey: themeColorKey)
        reloadTimelines()
    }
}
