import SwiftUI
import PhotosUI

/// 课程样式设置页（set_course_style_page.dart）：
/// 顶部固定实时预览（不随设置列表滚动，调节时始终可见）；列表内容
/// 从预览下方穿过时经渐变带渐隐消失（软过渡，无硬切割线）。
struct CourseStyleSettingsPage: View {
    @EnvironmentObject private var config: AppConfig

    @State private var pickerItem: PhotosPickerItem?
    @State private var imageError = false
    @State private var isSavingImage = false

    var body: some View {
        List {
                Section("课程卡") {
                    sliderRow("颜色浓度", value: $config.courseColorOpacity,
                              range: 0.3...1, steps: 14) { "\(Int(config.courseColorOpacity * 100))%" }
                    sliderRow("卡片字号", value: $config.courseCardFontSize,
                              range: 8...20, steps: 12) { "\(Int(config.courseCardFontSize))" }
                }

                Section("网格") {
                    Toggle("显示网格线", isOn: $config.showCourseGrid)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("行高")
                            Spacer()
                            config.courseRowHeight > 0 ? Text(verbatim: "\(Int(config.courseRowHeight))") : Text("自动")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        // 自动态以 72 为拖动起点；拖动即写入显式值直接生效
                        Slider(value: rowHeightBinding, in: 48...120, step: 4)
                    }
                    .padding(.vertical, 2)
                    if config.courseRowHeight > 0 {
                        Button("恢复自动（一屏适应）") {
                            config.courseRowHeight = 0
                        }
                        .font(.footnote)
                    }
                    Toggle("显示周末", isOn: $config.showWeekend)
                }

                Section("显示内容") {
                    Toggle("显示教师", isOn: $config.showTeacherName)
                    Toggle("显示地点", isOn: $config.showLocation)
                    Toggle("显示周次", isOn: $config.showCourseWeeks)
                    Toggle("显示非本周课程", isOn: $config.showNonCurrentWeekCourses)
                }

                paletteSection

                backgroundSection

                Section {
                    Button("恢复默认") {
                        config.resetCourseStyle()
                    }
                }
        }
        // 首屏内容从预览头下方开始；滚动后内容穿过预览头底部，
        // 经毛玻璃渐出带模糊渐隐消失（柔和过渡，无硬切线）
        .contentMargins(.top, Self.previewHeaderHeight, for: .scrollContent)
        .overlay(alignment: .top) {
            previewHeader
        }
        .navigationTitle("课程样式")
        .navigationBarTitleDisplayMode(.inline)
        .alert("背景图设置失败", isPresented: $imageError) {
            Button("好", role: .cancel) {}
        } message: {
            Text("无法读取所选图片，请换一张试试。")
        }
    }

    /// 预览头总高：顶边距 8 + 预览卡 320 + 模糊渐出带 32
    private static let previewHeaderHeight: Double = 360

    // MARK: - 固定预览头

    /// 预览卡固定悬浮：卡区背景与页面同色（不遮挡）；底部接一条
    /// 毛玻璃渐出带（ultraThinMaterial + 渐变 mask）——滚动内容从带下
    /// 穿过时先被模糊、再渐隐消失，柔和过渡无硬切线。
    /// 整体不拦截触摸（滑动穿透到列表）
    private var previewHeader: some View {
        VStack(spacing: 0) {
            CourseStylePreview()
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 2)
                .frame(maxWidth: .infinity)
                .background(Color(.systemGroupedBackground))
            // 模糊渐出带：顶部材质全强度（衔接卡区，内容被模糊），
            // 向下渐隐到透明（内容清晰浮现）
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .frame(height: 32)
                .allowsHitTesting(false)
        }
        .frame(height: Self.previewHeaderHeight)
        .allowsHitTesting(false)
    }

    // MARK: - 配色色板

    /// 随机配色用哪套色板（导入、新建课程、「随机配色」）；下方列出这套色板的全部颜色
    private var paletteSection: some View {
        Section {
            Picker("色板", selection: $config.courseColorScheme) {
                Text("默认").tag(CourseColorScheme.standard)
                Text("柔和").tag(CourseColorScheme.soft)
                Text("鲜明").tag(CourseColorScheme.vivid)
            }
            .pickerStyle(.menu)
            CoursePaletteSwatches(colors: config.courseColorScheme.colors)
        } header: {
            Text("配色")
        } footer: {
            Text("导入课表、新建课程和「随机配色」从这套颜色里取色，已有课程的颜色不变。")
        }
    }

    // MARK: - 背景图

    private var backgroundSection: some View {
        Section("背景图") {
            // label 闭包是 @Sendable，不能直接读 MainActor 上的 config
            let hasBackground = config.backgroundImagePath != nil
            PhotosPicker(selection: $pickerItem, matching: .images) {
                Label(
                    hasBackground ? "更换背景图" : "设置背景图",
                    systemImage: "photo.on.rectangle"
                )
            }
            .disabled(isSavingImage)
            if isSavingImage {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在处理图片…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if config.backgroundImagePath != nil {
                Button(role: .destructive) {
                    removeBackgroundImage()
                } label: {
                    Label("移除背景图", systemImage: "trash")
                }
                sliderRow("背景不透明度", value: $config.backgroundImageOpacity,
                          range: 0.05...0.8, steps: 15) { "\(Int(config.backgroundImageOpacity * 100))%" }
                sliderRow("模糊", value: $config.backgroundImageBlur, range: 0...20, steps: 20) {
                    config.backgroundImageBlur > 0 ? "\(Int(config.backgroundImageBlur))" : String(localized: "无")
                }
                // 图片比例与屏幕不同时铺满会裁掉一部分，选保留哪一端
                Picker("裁切位置", selection: $config.backgroundImageAlignment) {
                    Text("居中").tag(BackgroundImageAlignment.center)
                    Text("顶部").tag(BackgroundImageAlignment.top)
                    Text("底部").tag(BackgroundImageAlignment.bottom)
                }
                .pickerStyle(.menu)
                Toggle("主页也显示背景图", isOn: $config.backgroundImageOnHome)
                Toggle("主题色跟随背景图", isOn: $config.themeColorFromBackground)
            }
        }
        .onChange(of: pickerItem) { _, newItem in
            guard let newItem else { return }
            applyPickedImage(newItem)
        }
    }

    private func applyPickedImage(_ item: PhotosPickerItem) {
        isSavingImage = true
        defer { pickerItem = nil }
        Task {
            defer { isSavingImage = false }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                imageError = true
                return
            }
            let oldPath = config.backgroundImagePath
            // 重活（解码缩放/JPEG 重编码/像素遍历）放后台，避免卡主线程；
            // View 里的 Task 继承 MainActor，必须显式 detached
            let result = await Task.detached(priority: .userInitiated) { () -> (path: String, dominant: Int)? in
                guard let path = BackgroundImageStore.saveImage(data, replacing: oldPath) else { return nil }
                let dominant = BackgroundColorExtractor.dominantColorARGB(atPath: path) ?? 0
                return (path, dominant)
            }.value
            guard let result else {
                imageError = true
                return
            }
            config.backgroundImagePath = result.path
            config.backgroundDominantColorARGB = result.dominant
        }
    }

    private func removeBackgroundImage() {
        // 对应 Flutter：移除背景图时若主题色跟随背景图 → 回落默认主题色
        if config.themeColorFromBackground {
            config.themeColorFromBackground = false
        }
        config.backgroundDominantColorARGB = 0
        if let path = config.backgroundImagePath {
            BackgroundImageStore.deleteImage(atPath: path)
        }
        config.backgroundImagePath = nil
    }

    // MARK: - 滑块行

    /// 行高滑块绑定：自动（0）态以 72 为显示/拖动起点，拖动即写入显式值
    private var rowHeightBinding: Binding<Double> {
        Binding(
            get: { config.courseRowHeight > 0 ? config.courseRowHeight : 72 },
            set: { config.courseRowHeight = $0 }
        )
    }

    private func sliderRow(
        _ label: LocalizedStringKey,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        steps: Int,
        valueText: @escaping () -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                Spacer()
                Text(verbatim: valueText())
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: (range.upperBound - range.lowerBound) / Double(steps))
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 色板色块

/// 色板全部颜色（每行 10 个圆点，按色相排列）
private struct CoursePaletteSwatches: View {
    let colors: [Int]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 10), spacing: 8) {
            ForEach(colors, id: \.self) { color in
                Circle()
                    .fill(color.argbColor)
                    .frame(width: 20, height: 20)
            }
        }
        .padding(.vertical, 6)
        .animation(.default, value: colors)
        .accessibilityHidden(true)
    }
}

// MARK: - 实时预览（演示课表）

/// 演示数据：覆盖连堂/单双周/晚间/非本周课程，让全部开关效果可见
private enum CourseStyleDemo {

    static let config: ScheduleConfig = {
        var c = ScheduleConfig()
        c.morningSections = 2
        c.afternoonSections = 2
        c.eveningSections = 1
        // 学期起点对齐到 7 周前 → 当前教学周 ≈ 8，表头日期真实滚动
        c.semesterStartDate = BeijingTime.calendar.date(byAdding: .day, value: -7 * 7, to: Date())!
        return c
    }()

    static let courses: [Course] = [
        Course(id: "d1", name: "高等数学（一）", teacher: "张老师", location: "一教 A101",
               startWeek: 1, endWeek: 16, dayOfWeek: 1, startSection: 1, endSection: 2,
               colorValue: 0xFF2196F3, weekType: .every),
        Course(id: "d2", name: "大学英语", teacher: "李老师", location: "外语楼 B203",
               startWeek: 1, endWeek: 16, dayOfWeek: 2, startSection: 3, endSection: 4,
               colorValue: 0xFF3FA796, weekType: .odd),
        Course(id: "d3", name: "数据结构", teacher: "王老师", location: "基教 C305",
               startWeek: 1, endWeek: 16, dayOfWeek: 3, startSection: 1, endSection: 3,
               colorValue: 0xFF8B7CF6, weekType: .every),
        Course(id: "d4", name: "体育", teacher: "陈老师", location: "体育馆",
               startWeek: 1, endWeek: 16, dayOfWeek: 4, startSection: 3, endSection: 4,
               colorValue: 0xFFE8A33D, weekType: .even),
        Course(id: "d5", name: "中国近代史纲要", teacher: "刘老师", location: "一教 A202",
               startWeek: 1, endWeek: 16, dayOfWeek: 5, startSection: 1, endSection: 2,
               colorValue: 0xFFE05D5D, weekType: .every),
        // 非本周课程（17-20 周）：演示「显示非本周课程」半透明效果
        Course(id: "d6", name: "操作系统", teacher: "赵老师", location: "基教 B401",
               startWeek: 17, endWeek: 20, dayOfWeek: 5, startSection: 3, endSection: 4,
               colorValue: 0xFF5AB8A8, weekType: .every),
        Course(id: "d7", name: "形势与政策", teacher: "周老师", location: "一教 D102",
               startWeek: 1, endWeek: 16, dayOfWeek: 3, startSection: 5, endSection: 5,
               colorValue: 0xFFE86A92, weekType: .every),
    ]

    static var week: Int { config.getCurrentWeek() }
}

/// 演示网格：表头 + 节次列 + 天列，底下铺背景图（即时反映设置）。
/// 高度固定、不随行高设置变化（避免调节行高时预览拉长/缩短）；
/// 预览内行高 = 固定高度均分节数，行高效果请到课表页查看
private struct CourseStylePreview: View {
    @EnvironmentObject private var config: AppConfig

    /// 预览固定高度
    private let height: Double = 320

    /// 预览内行高：固定均分（不读取 courseRowHeight）；35 = 表头一行（日期圆 24 + 上下各 5）与分隔线
    private var rowHeight: Double {
        (height - 35) / Double(CourseStyleDemo.config.sectionsPerDay)
    }

    private var style: CourseGridStyle {
        CourseGridStyle(
            cardFontSize: config.courseCardFontSize,
            colorOpacity: config.courseColorOpacity,
            showGridLines: config.showCourseGrid,
            showTeacherName: config.showTeacherName,
            showLocation: config.showLocation,
            showWeeks: config.showCourseWeeks,
            showNonCurrentWeekCourses: config.showNonCurrentWeekCourses
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            CourseGridHeader(
                config: CourseStyleDemo.config,
                week: CourseStyleDemo.week,
                showWeekend: config.showWeekend,
                todayWeek: CourseStyleDemo.week
            )
            Divider()
            HStack(alignment: .top, spacing: 0) {
                CourseGridGutter(
                    config: CourseStyleDemo.config,
                    week: CourseStyleDemo.week,
                    todayWeek: CourseStyleDemo.week,
                    rowHeight: rowHeight
                )
                CourseGridDayColumns(
                    courses: CourseStyleDemo.courses,
                    config: CourseStyleDemo.config,
                    week: CourseStyleDemo.week,
                    showWeekend: config.showWeekend,
                    todayWeek: CourseStyleDemo.week,
                    rowHeight: rowHeight,
                    style: style
                )
            }
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .background { ScheduleBackgroundLayer() }
        .background(Color(.systemBackground))
        .clipShape(.rect(cornerRadius: 12))
        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
    }
}
