import Foundation

// MARK: - 考表展示口径
// 解析层保持教务原文（进考表缓存、ICS UID 也用它），这里只做展示用的去噪与拆分

extension ExamInfo {

    /// 去掉课程号-课序号前缀：「（201018030-41）概率统计（理工）」→「概率统计（理工）」
    var displayName: String { Self.splitCourseName(courseName).name }

    /// 「201018030-41」；课名没有前缀时为 nil
    var courseCode: String? { Self.splitCourseName(courseName).code }

    /// 只认开头一对括号里全是字母数字与短横线的写法，课名自带的「（理工）」「(2)」不动
    static func splitCourseName(_ raw: String) -> (code: String?, name: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.prefixMatch(of: #/[（(]\s*([0-9A-Za-z]+(?:-[0-9A-Za-z]+)*)\s*[）)]\s*/#) else {
            return (nil, trimmed)
        }
        let name = String(trimmed[match.range.upperBound...])
        guard !name.isEmpty else { return (nil, trimmed) }
        return (String(match.output.1), name)
    }

    /// 座位号；解析不到时（「未知」/空）为 nil
    var seat: String? {
        let seat = seatNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        return seat.isEmpty || seat == "未知" ? nil : seat
    }

    /// 准考证号；旧缓存里没有准考证号时是一串换行缩进
    var ticket: String? {
        let ticket = ticketNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        return ticket.isEmpty ? nil : ticket
    }

    /// 考试提示信息；教务没有提示时写「无」
    var notice: String? {
        let tip = tip.trimmingCharacters(in: .whitespacesAndNewlines)
        return tip.isEmpty || tip == "无" ? nil : tip
    }

    /// 考试名称的展示文案：期中/期末按界面语言显示，其余原样
    var kindLabel: String? {
        guard let name = examName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        switch name {
        case "期中考试": return String(localized: "期中考试")
        case "期末考试": return String(localized: "期末考试")
        default: return name
        }
    }

    var place: ExamPlace? { ExamPlace(location: location) }
}

/// 考场：教务地点是空格（原文 &nbsp;）分隔的「校区 楼 教室」，如「江安 综合楼C座 C206」
struct ExamPlace: Equatable {
    /// 最后一段，通常是教室号「C206」
    var room: String
    /// 前面几段「江安 · 综合楼C座」；地点只有一段时为 nil
    var area: String?

    init(room: String, area: String? = nil) {
        self.room = room
        self.area = area
    }

    /// 「未知」/空为 nil
    init?(location: String) {
        let parts = location.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let room = parts.last, !(parts.count == 1 && room == "未知") else { return nil }
        self.room = room
        self.area = parts.count > 1 ? parts.dropLast().joined(separator: " · ") : nil
    }
}

/// 考表页分组：未开始（含进行中，按开考时刻）→ 时间待定 → 已结束（最近的在前）
struct ExamPlanSections: Equatable {
    var upcoming: [HomeExamEntry]
    var undated: [ExamInfo]
    var past: [HomeExamEntry]

    static func make(_ exams: [ExamInfo], now: Date) -> ExamPlanSections {
        var undated: [ExamInfo] = []
        var past: [HomeExamEntry] = []
        for exam in exams {
            guard let interval = exam.interval else {
                undated.append(exam)
                continue
            }
            if interval.end <= now {
                past.append(HomeExamEntry(exam: exam, interval: interval))
            }
        }
        return ExamPlanSections(
            upcoming: HomeExams.upcoming(exams, now: now),
            undated: undated,
            past: past.sorted { $0.interval.start > $1.interval.start }
        )
    }
}
