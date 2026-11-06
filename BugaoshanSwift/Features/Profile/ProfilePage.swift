import SwiftUI

/// 校园功能聚合页（对应 campus_page.dart）：三节分组图标网格。
/// 大标题由页面内容承担（根级导航栏无标题且不占版面，见 MainTabView），随内容滚动；
/// 标题、分组头与网格共用系统默认内容边距，功能项只保留图标与名称，不加卡片底。
struct CampusPage: View {

    private var sections: [(title: String, items: [DockItem])] {
        DockRegistry.campusSections.map { section in
            (section.title, section.ids.compactMap(DockRegistry.item(id:)))
        }
        .filter { !$0.items.isEmpty }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                // 根级导航栏无标题（见 MainTabView），大标题由内容承担，随内容滚动
                Text("校园")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    // 与「我的」页（List 首个页眉）标题同一高度，切换 tab 时标题不跳动
                    .padding(.top, 10)
                ForEach(sections, id: \.title) { section in
                    VStack(alignment: .leading, spacing: 14) {
                        Text(LocalizedStringKey(section.title))
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 12)], spacing: 20) {
                            ForEach(section.items, id: \.id) { item in
                                NavigationLink {
                                    Self.destination(for: item.id)
                                } label: {
                                    CampusItemCell(item: item)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    /// 带参数的功能路由（dock 快捷入口、深链）：电费页按类型打开，其余同 destination(for:)
    @ViewBuilder
    static func destination(for route: AppRoute) -> some View {
        if route.dockId == "balance_query", let type = route.balanceType {
            BalanceQueryPage(initialType: type)
        } else {
            destination(for: route.dockId)
        }
    }

    /// 功能路由：已实现的走真页面，其余占位
    @ViewBuilder
    static func destination(for id: String) -> some View {
        switch id {
        case "grades":
            GradesPage()
        case "academic_calendar":
            AcademicCalendarPage()
        case "network_device":
            NetworkDevicePage()
        case "passpoint":
            PasspointPage()
        case "repair":
            RepairPage()
        case "balance_query":
            BalanceQueryPage()
        case "exam_plan":
            ExamPlanPage()
        case "classroom":
            ClassroomPage()
        case "fitness_test":
            FitnessTestPage()
        case "chingao":
            ChingaoPage()
        case "plan_completion":
            PlanCompletionPage()
        case "leave":
            ServiceHallPage()
        case "ccyl":
            CcylPage()
        case "qe":
            QePage()
        case "zysc":
            ZyscPage()
        default:
            PlaceholderFeaturePage(dockId: id)
        }
    }
}

/// 网格功能项：彩色图标块 + 名称（与主屏 App 图标同语言，无卡片底）
struct CampusItemCell: View {
    let item: DockItem

    private var accent: Color { item.accent.argbColor }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: item.icon)
                .font(.title2.weight(.medium))
                .foregroundStyle(accent)
                .frame(width: 56, height: 56)
                .background(accent.opacity(0.14), in: .rect(cornerRadius: 16))
            Text(LocalizedStringKey(item.label))
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
    }
}

/// 我的页（对应 profile_page.dart）：账号信息 + 个人标签 + 菜单 + 退出登录
struct ProfilePage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var authBus: AuthBus

    @State private var showLogin = false
    @State private var confirmLogout = false

    private var isLoggedIn: Bool { authBus.scuState == .ready }

    var body: some View {
        List {
            Section {
                if isLoggedIn {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            ((authBus.realname ?? authBus.username).map { Text(verbatim: $0) } ?? Text("已登录"))
                                .font(.headline)
                            Text(authBus.username ?? "")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    // 下方标签行为居中等分排布，分隔线从头像左缘起而非姓名处
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    ProfileLabelsRow(store: environment.profileLabels) { name in
                        Task {
                            if let name {
                                await environment.refreshProfileLabel(name)
                            } else {
                                await environment.fetchUserInfo()
                            }
                        }
                    }
                } else if authBus.isRestoringSession {
                    // 冷启动续期/自动登录中：不先显示「未登录」再跳成已登录
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle")
                            .font(.system(size: 44))
                            .foregroundStyle(.tertiary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("正在登录…")
                                .font(.headline)
                            Text(verbatim: authBus.username
                                 ?? UserDefaults.standard.string(forKey: StorageKeys.scuUserNumber) ?? "")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        ProgressView()
                    }
                    .padding(.vertical, 4)
                } else {
                    Button {
                        showLogin = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle")
                                .font(.system(size: 44))
                                .foregroundStyle(.tertiary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("未登录")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text("登录后可使用校园功能")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
                }
            } header: {
                // 根级导航栏无标题（见 MainTabView）：大标题作为首个分组的页眉，
                // 随内容滚动；清零页眉水平内缩，左缘对齐分组卡片边缘
                //（与校园页标题、系统大标题同一左缘）
                Text("我的")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.primary)
                    .textCase(nil)
                    .accessibilityAddTraits(.isHeader)
                    .listRowInsets(.horizontal, 0)
            }
            .headerProminence(.increased)

            Section("应用") {
                NavigationLink {
                    SoftwareSettingsPage()
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
                NavigationLink {
                    AboutPage()
                } label: {
                    Label("关于", systemImage: "info.circle")
                }
            }

            // 退出登录置于页底独立分组（与系统「设置 → Apple 账户」一致）
            if isLoggedIn {
                Section {
                    Button("退出登录", role: .destructive) {
                        confirmLogout = true
                    }
                    .frame(maxWidth: .infinity)
                    // 对话框挂在按钮上：iOS 26+ 以气泡形式从来源视图弹出，
                    // 挂在 List 上会从页底弹出、压住 tab bar
                    .confirmationDialog("退出统一身份认证登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
                        Button("退出登录", role: .destructive) {
                            Task { await environment.logout() }
                        }
                    }
                }
            }
        }
        // 下拉刷新资料与标签（未登录时 fetchUserInfo 直接返回）
        .pageRefreshable {
            await environment.fetchUserInfo()
        }
        .sheet(isPresented: $showLogin) {
            NavigationStack {
                ScuLoginPage()
                    .environmentObject(environment)
            }
        }
    }
}

/// 个人信息标签行（对应 user_info_card.dart）：图书借阅量 / 校园卡余额 / 网费余额
/// 等值等分排布，点哪个数字刷新哪个（对应 Dart onTap: provider.retry；接口一次返回全部标签，
/// 只有被点的那项显示占位条）。无数据且未在加载/失败时不占行；刷新失败保留旧值并提示。
private struct ProfileLabelsRow: View {
    @ObservedObject var store: ProfileLabelsStore
    /// 点击某项（标签名）；整体重试传 nil
    let onRefresh: (String?) -> Void

    var body: some View {
        if let labels = store.labels {
            if !labels.isEmpty {
                VStack(spacing: 2) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(labels, id: \.name) { label in
                            // .plain：同一行多个按钮各自响应（List 行内默认整行只认一个）
                            Button {
                                onRefresh(label.name)
                            } label: {
                                VStack(spacing: 4) {
                                    Text(verbatim: label.value)
                                        .font(.title3.bold())
                                        .monospacedDigit()
                                        .foregroundStyle(Color.accentColor)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.6)
                                        .refreshPlaceholder(store.isRefreshing(label.name))
                                    Text(verbatim: label.displayName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    if store.hasError && !store.isLoading {
                        Label("刷新失败，展示的是缓存数据", systemImage: "exclamationmark.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 6)
                    }
                }
                .animation(.default, value: store.isLoading)
                .animation(.default, value: store.focusedNames)
            }
        } else if store.isLoading {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                Text("正在加载个人信息...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else if store.hasError {
            Button {
                onRefresh(nil)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.red)
                    Text("个人信息加载失败")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("点击重试")
                        .font(.footnote)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .buttonStyle(.plain)
        }
    }
}

/// 软件设置页（software_setting_page.dart 全量入口）：
/// 通用（语言/动画）→ 样式（主题色/课程样式/字体）→ Dock → 危险区
struct SoftwareSettingsPage: View {
    @EnvironmentObject private var config: AppConfig
    @EnvironmentObject private var environment: AppEnvironment

    @State private var confirmWipe = false
    @State private var isWiping = false

    var body: some View {
        List {
            Section("通用") {
                NavigationLink {
                    SetLanguagePage()
                } label: {
                    Label("语言", systemImage: "globe")
                }
                NavigationLink {
                    SetDurationPage()
                } label: {
                    Label("动画", systemImage: "timer")
                }
            }
            Section("样式") {
                NavigationLink {
                    SetThemeColorPage()
                } label: {
                    Label("主题色", systemImage: "paintpalette")
                }
                NavigationLink {
                    CourseStyleSettingsPage()
                } label: {
                    Label("课程样式", systemImage: "square.grid.3x3")
                }
                NavigationLink {
                    SetFontPage()
                } label: {
                    Label("字体大小", systemImage: "textformat.size")
                }
            }
            Section("Dock") {
                NavigationLink {
                    SetDockPage()
                } label: {
                    Label("Dock 设置", systemImage: "square.grid.2x2")
                }
            }
            Section("服务") {
                NavigationLink {
                    GuardianSettingsPage()
                } label: {
                    Label("守护", systemImage: "shield.lefthalf.filled")
                }
            }
            Section {
                Button(role: .destructive) {
                    confirmWipe = true
                } label: {
                    if isWiping {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("正在清除…")
                        }
                    } else {
                        Label("清除所有数据", systemImage: "trash")
                    }
                }
                .disabled(isWiping)
                // 挂在按钮上，气泡从按钮弹出
                .confirmationDialog("清除所有数据？", isPresented: $confirmWipe, titleVisibility: .visible) {
                    Button("清除所有数据", role: .destructive) {
                        Task { await wipeAllData() }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("课表、凭据与设置将被永久删除，且无法恢复。")
                }
            } footer: {
                Text("退出登录并删除本机全部课表、账号与个性化设置。")
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 危险区（software_setting_page.dart 清除所有数据）：
    /// 登出全部子系统 → 清登录凭据 → 清课表数据库 → 清全部配置。
    /// 清配置后首启向导重置，RootView 会自动切回向导流程
    private func wipeAllData() async {
        isWiping = true
        await environment.logout()
        await environment.scuAuth.clearCredentials()
        try? await environment.database.clearAllCourseData()
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: StorageKeys.scuUserRealname)
        defaults.removeObject(forKey: StorageKeys.scuUserNumber)
        defaults.removeObject(forKey: StorageKeys.scuLoginTimestamp)
        // 二课自动签配置与记录（对应 Flutter 清空全部 SharedPreferences）
        defaults.removeObject(forKey: StorageKeys.ccylAutoSignEnabled)
        defaults.removeObject(forKey: StorageKeys.ccylAutoSignRecords)
        // 志愿四川：保存的证件号与密码 + 网页登录态（独立账号，退出统一认证时不清）
        await ZyscCredentialStore().delete()
        await ZyscWeb.removeWebsiteData()
        // 小组件刷新与 isWiping 复位须在 clearAllUserData 之前：
        // 清配置会把 RootView 切回向导，本页面随即销毁
        WidgetUpdateService.reloadTimelines()
        isWiping = false
        config.clearAllUserData()
    }
}

/// 关于页：版本号连点 5 次开启开发者模式；检查更新；开源致谢
struct AboutPage: View {
    @EnvironmentObject private var config: AppConfig

    @State private var versionTapCount = 0

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "mountain.2.fill")
                        .font(.system(size: 52))
                        .rotationEffect(.degrees(180))
                        .foregroundStyle(Color.accentColor)
                    Text("不高山下")
                        .font(.title2.bold())
                    Text("iOS 原生重制版")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("版本 \(version)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .onTapGesture {
                            versionTapCount += 1
                            if versionTapCount >= 5 {
                                versionTapCount = 0
                                config.developerModeEnabled = true
                            }
                        }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }

            UpdateCheckSection()

            Section("链接") {
                Link(destination: URL(string: Constants.appLink)!) {
                    Label("GitHub 仓库", systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }

            if config.developerModeEnabled {
                Section("开发者") {
                    NavigationLink {
                        DevPage()
                    } label: {
                        Label("开发者选项", systemImage: "wrench.and.screwdriver")
                    }
                }
            }

            Section("开源致谢") {
                Text("本项目衍生自开源项目「不高山上」（The-Brotherhood-of-SCU/Bugaoshan，AGPL-3.0）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}
