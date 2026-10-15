#if DEBUG
import Foundation

/// 主页截图用模拟场景（只在 Debug 构建存在）：启动参数 `-HomeMockScenario <场景>` 让主页用一份
/// 固定课表与固定时刻渲染，每次改主页后截同一组状态给用户核对（`scripts/home_screenshots.sh`）。
/// 课表只在内存里替换、不写数据库；余额/考试/校历等其他分区仍是真实数据。
/// 模拟日 2026-10-15（周四，2026 秋第 7 周，江安节次）：
/// 高数 08:15–09:55 → 英语 10:15–11:55 →（空档 1 小时 55 分）→ 数电 13:50–16:25 →
///（空档 2 小时 55 分）→ 音乐 19:20–21:55；次日周五 13:50 形势与政策
enum HomeMockScenario: String, CaseIterable {
    /// 第一节课前
    case before
    /// 某节课上（不是最后一节）
    case during
    /// 下课时（两节之间）
    case breakTime = "break"
    /// 最后一节课上
    case last
    /// 最后一节课后（明天有课）
    case after

    static var current: HomeMockScenario? {
        UserDefaults.standard.string(forKey: "HomeMockScenario").flatMap(Self.init(rawValue:))
    }

    var now: Date {
        let (hour, minute) = switch self {
        case .before: (7, 40)
        case .during: (10, 40)
        case .breakTime: (12, 30)
        case .last: (20, 30)
        case .after: (22, 30)
        }
        return BeijingTime.date(year: 2026, month: 10, day: 15, hour: hour, minute: minute)
    }

    static var config: ScheduleConfig {
        var config = ScheduleConfig()
        config.semesterName = "2026-2027学年秋季学期"
        config.semesterStartDate = ScheduleConfig.parseDate("2026-08-31")!
        config.totalWeeks = 20
        config.timeSlots = ScheduleConfig.jiangAnTimeSlots
        return config
    }

    /// 课名/教师保留教务导入的原始形态（课序号、星号、多位教师），顺带验证主页展示去噪
    static let courses: [Course] = [
        Course(id: "mock-math", name: "高等数学(I)-2 (03)", teacher: "王建国*", location: "一教A座A101",
               endWeek: 16, dayOfWeek: 4, startSection: 1, endSection: 2, colorValue: 0xFF2196F3),
        Course(id: "mock-english", name: "大学英语(综合)-3 (12)", teacher: "Emily Zhang*", location: "二教B座B203",
               endWeek: 16, dayOfWeek: 4, startSection: 3, endSection: 4, colorValue: 0xFF3FA796),
        Course(id: "mock-dsp", name: "数字电子技术基础(II) (01)", teacher: "贺帅佳*", location: "一教B座B505",
               endWeek: 16, dayOfWeek: 4, startSection: 5, endSection: 7, colorValue: 0xFFE8A33D),
        Course(id: "mock-music", name: "凝固的音乐：西方建筑与雕塑 (01)", teacher: "陈岚*,陈春华,陈鸿",
               location: "一教A座A603", endWeek: 16, dayOfWeek: 4, startSection: 10, endSection: 12,
               colorValue: 0xFF8B7CF6),
        Course(id: "mock-policy", name: "形势与政策-3 (08)", teacher: "李梦诗*", location: "一教B座B507",
               endWeek: 16, dayOfWeek: 5, startSection: 5, endSection: 6, colorValue: 0xFFE86A92),
    ]
}
#endif
