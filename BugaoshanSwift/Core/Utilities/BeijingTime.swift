import Foundation
import os

// MARK: - 北京时间（对应 beijing_time.dart：固定 UTC+8，不依赖设备时区）
//
// 学校的一切时间都是北京当地时间：开学日/校历/考试日（yyyy-MM-dd）、节次表（08:15）、
// 二课活动起止、报修工单时间等。App 内「今天是哪天、星期几、现在第几节、离开考还有多久」
// 一律先把这些钟面时间按北京时区换算成绝对时刻（UTC），再与 Date() 比较；不能拿设备时区
// （Calendar.current / 默认 DateFormatter）取出的时、分、星期数字去和学校的数字比——
// 设备不在东八区（出境、模拟器跟随 Mac 时区）时会整体错位。展示同样按北京时间。

enum BeijingTime {
    static let timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

    /// 北京时区的公历日历：学校日期的年月日、星期、零点、加减天数都用它，不用 Calendar.current。
    /// Calendar 构造/桥接成本高（电费趋势图每次 body 求值都会用到），静态共享；
    /// Calendar 为值类型、所调方法均为只读，跨线程共享安全
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }()

    /// DateFormatter 构造成本高（毫秒级），按 pattern 缓存复用；
    /// 趋势图轴标签与采样列表在 body 中高频调用。Formatter 非线程安全，
    /// 取用与格式化均在锁内完成。
    private static let formatterCache = OSAllocatedUnfairLock(
        initialState: [String: DateFormatter]())

    /// 北京日历日 y/m/d + h/m → UTC Date
    static func date(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.timeZone = timeZone
        return calendar.date(from: comps)!
    }

    /// utcTime 所在北京日 00:00 对应的 UTC 即时
    static func startOfDayUtc(of utcTime: Date) -> Date {
        calendar.startOfDay(for: utcTime)
    }

    static func startOfTodayUtc() -> Date {
        startOfDayUtc(of: Date())
    }

    /// 北京钟面的当日分钟数（0…1439），与节次表 TimeSlot 的 HH:mm 比较用
    static func minuteOfDay(_ date: Date) -> Int {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        return (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
    }

    /// day 所在北京日的第 minuteOfDay 分钟对应的绝对时刻（如某天 08:15 上课的 UTC 时刻）
    static func date(on day: Date, minuteOfDay: Int) -> Date {
        startOfDayUtc(of: day).addingTimeInterval(TimeInterval(minuteOfDay * 60))
    }

    /// 北京日的星期：周一=1 … 周日=7（与 Course.dayOfWeek 同序）
    static func weekday(_ date: Date) -> Int {
        let weekday = calendar.component(.weekday, from: date)
        return weekday == 1 ? 7 : weekday - 1
    }

    static func isSameDay(_ a: Date, _ b: Date) -> Bool {
        calendar.isDate(a, inSameDayAs: b)
    }

    /// 设备时区当前是否与北京时间不同（出境/模拟器）：界面据此提示「时间均为北京时间」
    static func deviceDiffers(at date: Date = Date(), deviceTimeZone: TimeZone = .current) -> Bool {
        deviceTimeZone.secondsFromGMT(for: date) != timeZone.secondsFromGMT(for: date)
    }

    /// 按北京时区格式化
    static func format(_ utcTime: Date, pattern: String) -> String {
        formatterCache.withLock { cache in
            let formatter: DateFormatter
            if let cached = cache[pattern] {
                formatter = cached
            } else {
                formatter = DateFormatter()
                formatter.timeZone = timeZone
                formatter.dateFormat = pattern
                cache[pattern] = formatter
            }
            return formatter.string(from: utcTime)
        }
    }
}

extension Date.FormatStyle {
    /// 同一格式改按北京时间展示（`Date.formatted` 默认用设备时区）
    var beijingTime: Self {
        var style = self
        style.timeZone = BeijingTime.timeZone
        return style
    }
}
