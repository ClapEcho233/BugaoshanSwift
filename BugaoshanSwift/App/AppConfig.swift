import Foundation
import Combine
import UIKit
import SwiftUI

/// 应用配置（对应 lib/providers/app_config_provider.dart 的核心子集）。
/// 全部自动持久化到 UserDefaults；后续阶段补齐 ~40 项设置的其余部分。
@MainActor
final class AppConfig: ObservableObject {

    static let currentEulaVersion = 1
    static let defaultVisibleDockIds = ["home", "course", "campus", "profile"]

    private let defaults: UserDefaults

    // MARK: 启动门

    @Published var acceptedEulaVersion: Int {
        didSet { defaults.set(acceptedEulaVersion, forKey: "accepted_eula_version") }
    }

    @Published var firstLaunchWizardCompleted: Bool {
        didSet { defaults.set(firstLaunchWizardCompleted, forKey: "first_launch_wizard_completed") }
    }

    // MARK: Dock

    /// 可见 dock 项（顺序即渲染顺序）
    @Published var visibleDockIds: [String] {
        didSet { defaults.set(visibleDockIds, forKey: "visible_dock_ids") }
    }

    // MARK: 课表展示

    @Published var showWeekend: Bool {
        didSet { defaults.set(showWeekend, forKey: "course_show_weekend") }
    }

    /// 行高：0 = 自动（整表一屏适应，默认）；>0 = 显式行高（48–120，
/// 超出可视高时课表网格纵向滚动）。旧默认 72 迁移为 0（视为未设置）
    @Published var courseRowHeight: Double {
        didSet { defaults.set(courseRowHeight, forKey: "course_row_height") }
    }

    /// 课表按钮翻周是否带动画（「我的」页的开关）。时长固定：原先可调 0–1000ms 的滑块
    /// 是 Flutter 版遗留，2026-11-11 去掉
    @Published var enablePageTransitionAnimation: Bool {
        didSet { defaults.set(enablePageTransitionAnimation, forKey: "enable_page_transition_animation") }
    }

    // MARK: 课表样式（set_course_style_page.dart 全量）

    /// 课程卡颜色浓度 0.3–1.0
    @Published var courseColorOpacity: Double {
        didSet { defaults.set(courseColorOpacity, forKey: "course_color_opacity") }
    }

    /// 课程卡字号 8–20（iOS 版默认 12，保持既有视觉；Flutter 版默认 14）
    @Published var courseCardFontSize: Double {
        didSet { defaults.set(courseCardFontSize, forKey: "course_card_font_size") }
    }

    /// 显示节次网格线
    @Published var showCourseGrid: Bool {
        didSet { defaults.set(showCourseGrid, forKey: "course_show_grid") }
    }

    /// 课程卡显示教师姓名
    @Published var showTeacherName: Bool {
        didSet { defaults.set(showTeacherName, forKey: "course_show_teacher_name") }
    }

    /// 课程卡显示地点
    @Published var showLocation: Bool {
        didSet { defaults.set(showLocation, forKey: "course_show_location") }
    }

    /// 课程卡显示周次
    @Published var showCourseWeeks: Bool {
        didSet { defaults.set(showCourseWeeks, forKey: "course_show_weeks") }
    }

    /// 显示非本周课程（半透明叠放）；默认关闭——课表只显示本周课程
    ///（与 Flutter 版默认 true 不同，iOS 版按需求默认不显示非本周课程）
    @Published var showNonCurrentWeekCourses: Bool {
        didSet { defaults.set(showNonCurrentWeekCourses, forKey: "course_show_non_current_week") }
    }

    /// 课表背景图路径（nil = 无）
    @Published var backgroundImagePath: String? {
        didSet {
            if let backgroundImagePath {
                defaults.set(backgroundImagePath, forKey: "background_image_path")
            } else {
                defaults.removeObject(forKey: "background_image_path")
            }
            // 换图时路径不变（固定写 schedule_bg.jpg），图层靠这个计数重读
            backgroundImageRevision += 1
        }
    }

    /// 背景图不透明度 0.05–0.8
    @Published var backgroundImageOpacity: Double {
        didSet { defaults.set(backgroundImageOpacity, forKey: "background_image_opacity") }
    }

    /// 主题色跟随背景图主色
    @Published var themeColorFromBackground: Bool {
        didSet { defaults.set(themeColorFromBackground, forKey: "theme_color_from_background") }
    }

    /// 背景图提取的主色（ARGB；0 = 未提取）
    @Published var backgroundDominantColorARGB: Int {
        didSet { defaults.set(backgroundDominantColorARGB, forKey: "background_dominant_color_argb") }
    }

    /// 背景图模糊半径 0–20（0 = 不模糊，默认）
    @Published var backgroundImageBlur: Double {
        didSet { defaults.set(backgroundImageBlur, forKey: "background_image_blur") }
    }

    /// 背景图铺满时的裁切位置（默认居中）
    @Published var backgroundImageAlignment: BackgroundImageAlignment {
        didSet { defaults.set(backgroundImageAlignment.rawValue, forKey: "background_image_alignment") }
    }

    /// 主页也铺背景图（默认只有课表）
    @Published var backgroundImageOnHome: Bool {
        didSet { defaults.set(backgroundImageOnHome, forKey: "background_image_on_home") }
    }

    /// 背景图文件换过一次就 +1（不持久化）。换图时存储路径不变（固定写 schedule_bg.jpg），
    /// 图层只看路径的话不会重读，要看这个
    @Published private(set) var backgroundImageRevision = 0

    /// 随机配色用的色板（导入、新建课程、「随机配色」；默认即原来的 30 色）。
    /// 存储键与 `CourseColorScheme.storageKey` 相同：解析器等非主线程代码直接读 UserDefaults
    @Published var courseColorScheme: CourseColorScheme {
        didSet { defaults.set(courseColorScheme.rawValue, forKey: CourseColorScheme.storageKey) }
    }

    // MARK: 个性化（2026-11-18；默认值都等于加这些设置之前的样子）

    /// 外观模式（默认跟随系统）
    @Published var appearanceMode: AppearanceMode {
        didSet { defaults.set(appearanceMode.rawValue, forKey: "appearance_mode") }
    }

    /// 启动页：""（默认：主页优先，否则第一个根页面）/ 根页面 id / "last"（上次停留的页面）
    @Published var launchTab: String {
        didSet { defaults.set(launchTab, forKey: "launch_tab") }
    }

    /// 上次停留的根页面（启动页选「上次停留的页面」时用）。不做 @Published：每切一次 tab 都要写，
    /// 不能因此让观察 AppConfig 的全部页面重绘
    var lastRootTab: String? {
        get { defaults.string(forKey: "last_root_tab") }
        set { defaults.set(newValue, forKey: "last_root_tab") }
    }

    /// 主页分区顺序（课程卡片固定在最上，不在此列）
    @Published var homeSectionOrder: [HomeSection] {
        didSet { defaults.set(homeSectionOrder.map(\.rawValue), forKey: "home_section_order") }
    }

    /// 主页隐藏的分区（默认全部显示）
    @Published var hiddenHomeSections: Set<HomeSection> {
        didSet { defaults.set(hiddenHomeSections.map(\.rawValue).sorted(), forKey: "home_hidden_sections") }
    }

    /// 主页余额里隐藏的项目（默认全部显示）
    @Published var hiddenHomeBalanceKinds: Set<HomeBalanceItem.Kind> {
        didSet { defaults.set(hiddenHomeBalanceKinds.map(\.rawValue).sorted(), forKey: "home_hidden_balance_kinds") }
    }

    /// 校园页隐藏的功能（Dock id；默认全部显示）。只影响校园页网格，Dock 与深链照常
    @Published var hiddenCampusIds: Set<String> {
        didSet { defaults.set(hiddenCampusIds.sorted(), forKey: "campus_hidden_ids") }
    }

    // MARK: 外观

    /// 主题强调色（ARGB；0 = 跟随系统默认）
    @Published var themeColorARGB: Int {
        didSet { defaults.set(themeColorARGB, forKey: "theme_color_argb") }
    }

    /// 字体大小偏好："" = 跟随系统 / "small" / "large"
    @Published var fontScale: String {
        didSet { defaults.set(fontScale, forKey: "font_scale") }
    }

    // MARK: 更新

    /// 检查更新时包含预发布版
    @Published var includePrerelease: Bool {
        didSet { defaults.set(includePrerelease, forKey: "include_prerelease") }
    }

    /// 开发者模式（关于页版本号连点 5 次开启）
    @Published var developerModeEnabled: Bool {
        didSet { defaults.set(developerModeEnabled, forKey: "developer_mode_enabled") }
    }

    /// 主题色：背景图取色模式优先，其次显式主题色，0 = 跟随系统
    var themeColor: Color? {
        let argb = effectiveThemeColorARGB
        return argb == 0 ? nil : argb.argbColor
    }

    /// 实际生效的主题色 ARGB（0 = 跟随系统），小组件强调色同步它
    var effectiveThemeColorARGB: Int {
        if themeColorFromBackground, backgroundDominantColorARGB != 0 {
            return backgroundDominantColorARGB
        }
        return themeColorARGB
    }

    /// 课表翻页动画（nil = 不带动画：开关关着，或系统开了「减弱动态效果」）
    var pageAnimation: Animation? {
        guard enablePageTransitionAnimation, !UIAccessibility.isReduceMotionEnabled else { return nil }
        return .easeOut(duration: 0.25)
    }

    var dynamicTypeSize: DynamicTypeSize? {
        switch fontScale {
        case "small": return .small
        case "large": return .xLarge
        default: return nil
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        acceptedEulaVersion = defaults.object(forKey: "accepted_eula_version") as? Int ?? 0
        firstLaunchWizardCompleted = defaults.bool(forKey: "first_launch_wizard_completed")
        visibleDockIds = Self.migratedDockIds(defaults)
        showWeekend = defaults.object(forKey: "course_show_weekend") as? Bool ?? false
        // 旧版默认 72 视为未设置 → 迁移为自动（0）；其余显式值保留
        if let stored = defaults.object(forKey: "course_row_height") as? Double, stored != 72 {
            courseRowHeight = stored
        } else {
            courseRowHeight = 0
        }
        enablePageTransitionAnimation = defaults.object(forKey: "enable_page_transition_animation") as? Bool ?? true
        courseColorOpacity = defaults.object(forKey: "course_color_opacity") as? Double ?? 0.85
        courseCardFontSize = defaults.object(forKey: "course_card_font_size") as? Double ?? 12
        showCourseGrid = defaults.object(forKey: "course_show_grid") as? Bool ?? true
        showTeacherName = defaults.object(forKey: "course_show_teacher_name") as? Bool ?? true
        showLocation = defaults.object(forKey: "course_show_location") as? Bool ?? true
        showCourseWeeks = defaults.object(forKey: "course_show_weeks") as? Bool ?? true
        showNonCurrentWeekCourses = defaults.object(forKey: "course_show_non_current_week") as? Bool ?? false
        backgroundImagePath = defaults.string(forKey: "background_image_path")
        backgroundImageOpacity = defaults.object(forKey: "background_image_opacity") as? Double ?? 0.3
        themeColorFromBackground = defaults.bool(forKey: "theme_color_from_background")
        backgroundDominantColorARGB = defaults.object(forKey: "background_dominant_color_argb") as? Int ?? 0
        backgroundImageBlur = defaults.object(forKey: "background_image_blur") as? Double ?? 0
        backgroundImageAlignment = defaults.string(forKey: "background_image_alignment")
            .flatMap(BackgroundImageAlignment.init(rawValue:)) ?? .center
        backgroundImageOnHome = defaults.bool(forKey: "background_image_on_home")
        courseColorScheme = defaults.string(forKey: CourseColorScheme.storageKey)
            .flatMap(CourseColorScheme.init(rawValue:)) ?? .standard
        appearanceMode = defaults.string(forKey: "appearance_mode").flatMap(AppearanceMode.init(rawValue:)) ?? .system
        launchTab = defaults.string(forKey: "launch_tab") ?? ""
        homeSectionOrder = HomeSection.sanitizedOrder(defaults.stringArray(forKey: "home_section_order") ?? [])
        hiddenHomeSections = Set((defaults.stringArray(forKey: "home_hidden_sections") ?? []).compactMap(HomeSection.init(rawValue:)))
        hiddenHomeBalanceKinds = Set((defaults.stringArray(forKey: "home_hidden_balance_kinds") ?? [])
            .compactMap(HomeBalanceItem.Kind.init(rawValue:)))
        // 丢掉已下线的功能 id（如已删除的知到），否则「全部显示」会一直可点却没有可恢复的项
        hiddenCampusIds = Set((defaults.stringArray(forKey: "campus_hidden_ids") ?? []).filter { DockRegistry.item(id: $0) != nil })
        themeColorARGB = defaults.object(forKey: "theme_color_argb") as? Int ?? 0
        fontScale = defaults.string(forKey: "font_scale") ?? ""
        includePrerelease = defaults.bool(forKey: "include_prerelease")
        developerModeEnabled = defaults.bool(forKey: "developer_mode_enabled")
    }

    /// 主页 tab 为后加：老用户的 dock 已持久化，一次性把主页插到最前（标记后不再插，
    /// 用户之后在 Dock 设置里移除主页不会被加回）。随后按 `DockRegistry.sanitized`
    /// 归一化（已删功能的旧 id、超出上限等）。init 期赋值不触发 didSet，这里自行落盘
    private static func migratedDockIds(_ defaults: UserDefaults) -> [String] {
        guard let stored = defaults.stringArray(forKey: "visible_dock_ids") else {
            defaults.set(true, forKey: "dock_home_migrated")
            return defaultVisibleDockIds
        }
        var ids = stored
        if !defaults.bool(forKey: "dock_home_migrated") {
            if !ids.contains("home") {
                ids.insert("home", at: 0)
            }
            defaults.set(true, forKey: "dock_home_migrated")
        }
        ids = DockRegistry.sanitized(ids)
        if ids != stored {
            defaults.set(ids, forKey: "visible_dock_ids")
        }
        return ids
    }

    func resetDockToDefault() {
        visibleDockIds = Self.defaultVisibleDockIds
    }

    /// 课表样式恢复默认（对应 set_course_style_page.dart 重置按钮）
    func resetCourseStyle() {
        courseColorOpacity = 0.85
        courseCardFontSize = 12
        showCourseGrid = true
        courseRowHeight = 0
        showTeacherName = true
        showLocation = true
        showCourseWeeks = true
        showWeekend = false
        showNonCurrentWeekCourses = false
        backgroundImageOpacity = 0.3
        backgroundImageBlur = 0
        backgroundImageAlignment = .center
        backgroundImageOnHome = false
        courseColorScheme = .standard
    }

    /// 主页卡片恢复默认：全部显示，默认顺序
    func resetHomeLayout() {
        homeSectionOrder = HomeSection.allCases
        hiddenHomeSections = []
        hiddenHomeBalanceKinds = []
    }

    /// 主页上实际显示的分区（按用户顺序，去掉隐藏的）
    var visibleHomeSections: [HomeSection] {
        homeSectionOrder.filter { !hiddenHomeSections.contains($0) }
    }

    /// 冷启动停留的 tab（见 `DockRegistry.launchTab`）
    var effectiveLaunchTab: String {
        DockRegistry.launchTab(in: visibleDockIds, preference: launchTab, lastTab: lastRootTab)
    }

    /// 危险区：清空全部应用配置（对应 app_config_provider.dart 的 clearAll）。
    /// 保留 EULA 接受记录（避免清数据后强制重读协议），其余配置含首启向导、
    /// 语言覆盖全部回落默认；同时删除背景图文件。
    func clearAllUserData() {
        // 先取旧背景图路径，重置后再删文件
        let oldBackgroundPath = backgroundImagePath
        firstLaunchWizardCompleted = false
        visibleDockIds = Self.defaultVisibleDockIds
        showWeekend = false
        courseRowHeight = 0
        enablePageTransitionAnimation = true
        themeColorARGB = 0
        fontScale = ""
        includePrerelease = false
        developerModeEnabled = false
        courseColorOpacity = 0.85
        courseCardFontSize = 12
        showCourseGrid = true
        showTeacherName = true
        showLocation = true
        showCourseWeeks = true
        showNonCurrentWeekCourses = false
        backgroundImagePath = nil
        backgroundImageOpacity = 0.3
        themeColorFromBackground = false
        backgroundDominantColorARGB = 0
        backgroundImageBlur = 0
        backgroundImageAlignment = .center
        backgroundImageOnHome = false
        courseColorScheme = .standard
        appearanceMode = .system
        launchTab = ""
        lastRootTab = nil
        resetHomeLayout()
        hiddenCampusIds = []
        // 语言覆盖回落系统（与系统每-App 语言设置保持一致语义）
        defaults.removeObject(forKey: "AppleLanguages")
        defaults.removeObject(forKey: "app_language")
        if let oldBackgroundPath {
            BackgroundImageStore.deleteImage(atPath: oldBackgroundPath)
        }
    }
}

// MARK: - Dock 项注册表（对应 campus_item_config.dart）

struct DockItem {
    let id: String
    let label: String
    let icon: String   // SF Symbol
    let accent: Int    // ARGB
    /// tab bar 上的短名（全名放不下时缩写，对应 Flutter dockLabel；nil = 同全名）
    var shortLabel: String? = nil

    var dockLabel: String { shortLabel ?? label }

    /// 主页/课表/校园/我的是真正的 tab 根页面；其余功能页在 dock 里是快捷入口，
    /// 点按时推入该页面（tab 子页面的标题/工具栏传不到外层导航栏，见 MainTabView）
    var isRootTab: Bool { DockRegistry.rootTabIds.contains(id) }
}

enum DockRegistry {

    static let all: [DockItem] = [
        DockItem(id: "home", label: "主页", icon: "house", accent: 0xFF5B8DEF),
        DockItem(id: "course", label: "课表", icon: "book", accent: 0xFF5B8DEF),
        DockItem(id: "campus", label: "校园", icon: "graduationcap", accent: 0xFF5B8DEF),
        DockItem(id: "profile", label: "我的", icon: "person.crop.circle", accent: 0xFF5B8DEF),
        DockItem(id: "grades", label: "成绩", icon: "chart.bar", accent: 0xFF5B8DEF),
        DockItem(id: "ccyl", label: "第二课堂", icon: "studentdesk", accent: 0xFF8B7CF6),
        DockItem(id: "qe", label: "综测", icon: "checkmark.seal", accent: 0xFFE0A458),
        DockItem(id: "plan_completion", label: "计划完成度", icon: "checklist", accent: 0xFF3FA796, shortLabel: "完成度"),
        DockItem(id: "fitness_test", label: "体测", icon: "figure.run", accent: 0xFFF27059),
        DockItem(id: "chingao", label: "校园跑", icon: "point.bottomleft.forward.to.point.topright.scurvepath", accent: 0xFF4CB782),
        DockItem(id: "exam_plan", label: "考表", icon: "doc.text", accent: 0xFFE86A92),
        DockItem(id: "course_select", label: "选课", icon: "scope", accent: 0xFF2F9ED8),
        DockItem(id: "classroom", label: "教室查询", icon: "door.left.hand.open", accent: 0xFF57A773, shortLabel: "教室"),
        DockItem(id: "network_device", label: "校园网设备", icon: "laptopcomputer.and.iphone", accent: 0xFF5AB8A8, shortLabel: "校园网"),
        DockItem(id: "passpoint", label: "无感认证", icon: "wifi", accent: 0xFF4A9FE0, shortLabel: "无感"),
        DockItem(id: "balance_query", label: "电费查询", icon: "bolt", accent: 0xFFE8A33D, shortLabel: "电费"),
        DockItem(id: "repair", label: "宿舍报修", icon: "wrench.and.screwdriver", accent: 0xFF6C8CD5, shortLabel: "报修"),
        DockItem(id: "academic_calendar", label: "校历", icon: "calendar", accent: 0xFFD97757),
        DockItem(id: "zysc", label: "志愿四川", icon: "heart", accent: 0xFF9A7FD1, shortLabel: "志愿"),
        DockItem(id: "leave", label: "办事大厅", icon: "building.columns", accent: 0xFF6488C4),
    ]

    static let rootTabIds: Set<String> = ["home", "course", "campus", "profile"]

    /// 不可移出 dock：课表是核心功能（主页「去导入」跳它），我的承载设置入口
    static let fixedIds: Set<String> = ["course", "profile"]

    /// dock 上限：iPhone tab bar 超过 5 项会被系统收进「更多」
    static let maxCount = 5

    /// 持久化的 dock 归一化：丢掉已下线/未知的 id 与重复项，补回固定项，
    /// 超出上限时从末尾起移除非固定项
    static func sanitized(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var result = ids.filter { item(id: $0) != nil && seen.insert($0).inserted }
        if !result.contains("course") { result.insert("course", at: 0) }
        if !result.contains("profile") { result.append("profile") }
        while result.count > maxCount, let index = result.lastIndex(where: { !fixedIds.contains($0) }) {
            result.remove(at: index)
        }
        return result
    }

    /// 启动时停留的 tab：主页优先，否则第一个根页面（快捷入口不能被选中）
    static func initialTab(in ids: [String]) -> String {
        if ids.contains("home") { return "home" }
        return ids.first(where: rootTabIds.contains) ?? "course"
    }

    /// 新加入项的位置：「我的」在末尾时插在它前面，否则追加到末尾
    static func insertionIndex(in ids: [String]) -> Int {
        ids.last == "profile" ? ids.count - 1 : ids.count
    }

    /// 校园页三节分组（顺序即展示顺序）
    static let campusSections: [(title: String, ids: [String])] = [
        ("学业", ["grades", "ccyl", "qe", "plan_completion", "fitness_test", "chingao", "exam_plan", "course_select"]),
        ("实用工具", ["classroom", "network_device", "passpoint", "balance_query", "repair",
                      "academic_calendar", "zysc", "leave"]),
    ]

    static func item(id: String) -> DockItem? {
        all.first { $0.id == id }
    }
}
