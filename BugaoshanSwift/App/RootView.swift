import SwiftUI
import Combine

/// 三级启动门：EULA 门 → 首启向导 → 主界面。
/// 会话过期全局提示（5s 冷却）挂在这里（对应 SessionExpiredListener）。
struct RootView: View {
    @EnvironmentObject private var config: AppConfig
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var authBus: AuthBus

    @State private var showLogin = false
    @State private var lastExpiredNoticeAt = Date.distantPast
    @State private var showAutoLoginFailedAlert = false

    var body: some View {
        Group {
            if config.acceptedEulaVersion < AppConfig.currentEulaVersion {
                EulaGatePage()
            } else if !config.firstLaunchWizardCompleted {
                WizardPage()
            } else {
                MainTabView()
            }
        }
        .tint(config.themeColor ?? Color.accentColor)
        .modifier(FontScaleModifier(scale: config.dynamicTypeSize))
        // 外观模式设到窗口上（见 AppearanceMode.apply）；onAppear 在首帧渲染前执行，冷启动不闪
        .onAppear { config.appearanceMode.apply() }
        .onChange(of: config.appearanceMode) { _, mode in mode.apply() }
        .sheet(isPresented: $showLogin) {
            NavigationStack {
                ScuLoginPage()
                    .environmentObject(environment)
            }
        }
        .onChange(of: authBus.sessionExpiredTrigger) {
            let now = Date()
            guard now.timeIntervalSince(lastExpiredNoticeAt) > 5 else { return }
            lastExpiredNoticeAt = now
            showLogin = true
        }
        .onChange(of: authBus.autoLoginFailedTrigger) {
            showAutoLoginFailedAlert = true
        }
        .alert("自动登录失败", isPresented: $showAutoLoginFailedAlert) {
            Button("去登录") { showLogin = true }
            Button("稍后", role: .cancel) {}
        } message: {
            Text("连续 3 次验证码识别失败，请手动重新登录。")
        }
        .modifier(GuardianForegroundSync(environment: environment, authBus: authBus))
        .modifier(WidgetBridge(environment: environment, config: config))
        .modifier(ScuSessionForegroundRetry(environment: environment))
    }
}

/// App 回到前台时，若统一认证续期/自动登录上次因网络失败没成功（离线开 App、地铁里信号差），
/// 再试一次（AppEnvironment 内部有 15 秒冷却；密码被拒、主动登出不再试）。页面需要登录时也会按需再试
struct ScuSessionForegroundRetry: ViewModifier {
    let environment: AppEnvironment
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.onChange(of: scenePhase) {
            guard scenePhase == .active else { return }
            let env = environment
            Task { await env.retryStalledSessionResume() }
        }
    }
}

/// 守护云端样本前台同步（独立 modifier：App 回到前台即增量拉取云端样本——
/// 云端数据为准，无需进电费页；未配置守护时空操作。拆出 RootView body
/// 以控制主表达式复杂度）。统一认证登录到其他学号时断开原学号的守护连接。
/// 上课提醒用的课程在回到前台与课表变动时同步给守护服务器（内容不变时不重复上传）
struct GuardianForegroundSync: ViewModifier {
    let environment: AppEnvironment
    @ObservedObject var authBus: AuthBus
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) {
                guard scenePhase == .active else { return }
                let env = environment
                Task {
                    await env.guardian.syncOnForeground(database: env.database)
                    await env.guardian.syncCourseReminders(database: env.database)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .courseScheduleChanged)) { _ in
                let env = environment
                Task { await env.guardian.syncCourseReminders(database: env.database) }
            }
            .onChange(of: authBus.scuState) { _, state in
                guard state == .ready else { return }
                let env = environment
                Task {
                    if let principal = await env.scuAuth.principal {
                        await env.guardian.scuAccountChanged(to: principal)
                    }
                }
            }
    }
}

/// 小组件联动：点按小组件的深链（bugaoshan://open/<Dock id>[?type=]）跳到对应页面；
/// 长按 App 图标的快捷操作走同一条路由；主题色变化（含启动时）同步给小组件作强调色
struct WidgetBridge: ViewModifier {
    let environment: AppEnvironment
    @ObservedObject var config: AppConfig

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                if let route = WidgetUpdateService.route(fromDeepLink: url) {
                    environment.pendingRoute = route
                }
            }
            // 订阅时会先收到当前值：冷启动时记下的快捷操作在界面建好后取走
            .onReceive(QuickActionCenter.shared.$pendingDockId) { dockId in
                guard let dockId else { return }
                QuickActionCenter.shared.pendingDockId = nil
                environment.pendingRoute = AppRoute(dockId: dockId)
            }
            .onChange(of: config.effectiveThemeColorARGB, initial: true) { _, argb in
                WidgetUpdateService.publishThemeColor(argb)
            }
    }
}

// MARK: - EULA 门（不能返回；不同意即退出）

/// 系统条款页样式：正文分组列表 + 同意开关，底部工具栏「不同意 / 同意」
struct EulaGatePage: View {
    @EnvironmentObject private var config: AppConfig
    @State private var agreed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    EulaContent()
                        .padding(.vertical, 4)
                }
                Section {
                    Toggle("我已阅读并同意以上协议", isOn: $agreed)
                }
            }
            .navigationTitle("最终用户许可协议")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Button("不同意") {
                        exit(0)
                    }
                }
                ToolbarSpacer(.flexible, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) {
                    Button("同意") {
                        config.acceptedEulaVersion = AppConfig.currentEulaVersion
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!agreed)
                }
            }
        }
    }
}

/// EULA 正文（对应 assets/eula.md，简化渲染为纯文本段落）
struct EulaContent: View {
    private static let paragraphs: [String] = [
        String(localized: "本应用（不高山下）移植自开源项目「不高山上」（由四川大学学生自发组织的社区维护），面向四川大学在校学生与教职工提供课表管理、成绩查询、校园服务聚合等便利功能。"),
        String(localized: "本应用与四川大学官方无关，所有数据均直接来源于学校官方系统（统一身份认证、教务处、微服务平台等），应用本身不运营任何后台服务器存储您的账号信息。"),
        String(localized: "您的统一身份认证凭据仅保存在您本人的设备安全存储中，用于在您授权范围内完成自动登录与数据获取。请妥善保管设备，避免账号信息泄露。"),
        String(localized: "本应用按「现状」提供，不对其可用性、准确性与适用性作任何保证。因学校系统变更导致的临时不可用，请理解并等待适配更新。"),
        String(localized: "继续使用即表示您已阅读、理解并同意本协议的全部内容。"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(Self.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(verbatim: paragraph)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
        }
    }
}

// MARK: - 首启向导（欢迎 → 登录+导入 → 功能一览 → 开始使用）

struct WizardPage: View {
    @EnvironmentObject private var config: AppConfig
    @EnvironmentObject private var environment: AppEnvironment

    @State private var page = 0
    @State private var showLogin = false

    var body: some View {
        VStack(spacing: 0) {
            // 系统分页指示器（页点由 TabView page 样式原生绘制）
            TabView(selection: $page) {
                WizardWelcomePage().tag(0)
                WizardLoginImportPage(onLogin: { showLogin = true }).tag(1)
                WizardFeaturesPage().tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .interactive))

            HStack {
                if page == 0 {
                    Button("跳过") {
                        config.firstLaunchWizardCompleted = true
                    }
                } else {
                    Button("上一页") {
                        withAnimation { page -= 1 }
                    }
                }
                Spacer()
                Button(page == 2 ? "开始使用" : "下一页") {
                    if page == 2 {
                        config.firstLaunchWizardCompleted = true
                    } else {
                        withAnimation { page += 1 }
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
            .scenePadding()
        }
        .sheet(isPresented: $showLogin) {
            NavigationStack {
                ScuLoginPage()
                    .environmentObject(environment)
            }
        }
    }
}

struct WizardWelcomePage: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "mountain.2.fill")
                .font(.system(size: 80))
                .rotationEffect(.degrees(180))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text("不高山下")
                .font(.largeTitle.bold())
            Text("四川大学校园助手 · 原生重制版")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 向导页通用骨架（系统「新功能」页样式）：大标题 + 图标行列表，整体垂直居中
private struct WizardSectionPage<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 32) {
            Text(title)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 24) {
                content
            }
        }
        .scenePadding()
        .frame(maxWidth: 480, maxHeight: .infinity)
        .frame(maxWidth: .infinity)
    }
}

/// 向导图标行：左侧彩色 SF Symbol + 标题/说明（无卡片底）
private struct WizardFeatureRow: View {
    let icon: String
    let tint: Color
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(systemName: icon)
                .font(.title)
                .foregroundStyle(tint)
                .frame(width: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 向导第 2 页：两步（登录 → 导入）
struct WizardLoginImportPage: View {
    @EnvironmentObject private var authBus: AuthBus

    let onLogin: () -> Void

    private var isLoggedIn: Bool { authBus.scuState == .ready }

    var body: some View {
        WizardSectionPage(title: "开始之前") {
            Button(action: onLogin) {
                HStack(spacing: 8) {
                    WizardFeatureRow(
                        icon: isLoggedIn ? "checkmark.circle.fill" : "1.circle.fill",
                        tint: isLoggedIn ? .green : Color.accentColor,
                        title: isLoggedIn ? "已完成统一身份认证登录" : "完成统一身份认证登录",
                        subtitle: "使用学号与统一身份认证密码登录"
                    )
                    if !isLoggedIn {
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(isLoggedIn)
            // 导入入口在课表页（标题菜单 / 更多菜单）
            WizardFeatureRow(
                icon: "2.circle.fill",
                tint: .secondary,
                title: "从教务系统导入课表",
                subtitle: "登录后可在课表页一键导入本学期课表"
            )
        }
    }
}

struct WizardFeaturesPage: View {
    var body: some View {
        WizardSectionPage(title: "功能一览") {
            WizardFeatureRow(icon: "book", tint: Color.accentColor, title: "课表",
                             subtitle: "多课表管理、教务导入、日历导出、桌面小组件")
            WizardFeatureRow(icon: "graduationcap", tint: Color.accentColor, title: "校园",
                             subtitle: "成绩、电费、报修等 12 项校园服务")
            WizardFeatureRow(icon: "person.crop.circle", tint: Color.accentColor, title: "我的",
                             subtitle: "账号信息与个性化设置")
        }
    }
}


/// 字体大小偏好修饰器（nil = 跟随系统）
struct FontScaleModifier: ViewModifier {
    let scale: DynamicTypeSize?

    func body(content: Content) -> some View {
        if let scale {
            content.dynamicTypeSize(scale)
        } else {
            content
        }
    }
}
