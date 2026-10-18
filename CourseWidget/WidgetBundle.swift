import SwiftUI
import WidgetKit

/// 不高山下的全部小组件。数据均为 App 写入 App Group 的本地数据（课表/电费采样直读 SQLite，
/// 考表、电费房间、校历、主题色由 App 镜像，见 WidgetShared），小组件自身不发网络请求
@main
struct BugaoshanWidgets: WidgetBundle {
    var body: some Widget {
        CourseWidget()
        WeekScheduleWidget()
        ExamWidget()
        TermWidget()
        ElectricityWidget()
    }
}
