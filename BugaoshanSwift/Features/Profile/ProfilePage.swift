import SwiftUI

/// 校园功能聚合页（对应 campus_page.dart）：三节分组图标网格。
/// 大标题由页面内容承担（根级导航栏无标题且不占版面，见 MainTabView），随内容滚动；
/// 标题、分组头与网格共用系统默认内容边距，功能项只保留图标与名称，不加卡片底。
struct CampusPage: View {
    @EnvironmentObject private var config: AppConfig

    /// 去掉「我的 → 校园页」里隐藏的功能（默认全部显示）；整组都隐藏了就不显示组名
    private var sections: [(title: String, items: [DockItem])] {
        DockRegistry.campusSections.map { section in
            (section.title, section.ids.filter { !config.hiddenCampusIds.contains($0) }.compactMap(DockRegistry.item(id:)))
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
                if sections.isEmpty {
                    Text("校园页的功能都隐藏了，可以在「我的 → 校园页」里恢复。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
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
                                // 长按直接加入 / 移出 Dock（原先要去 我的 → Dock 设置），或从校园页隐藏
                                .contextMenu {
                                    dockMenu(for: item)
                                    Divider()
                                    Button {
                                        withAnimation { _ = config.hiddenCampusIds.insert(item.id) }
                                    } label: {
                                        Label("在校园页隐藏", systemImage: "eye.slash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
    }

    /// 磁贴长按菜单：在 Dock 里的给「移除」，不在的给「添加」（满 5 项时置灰并说明）
    @ViewBuilder
    private func dockMenu(for item: DockItem) -> some View {
        if config.visibleDockIds.contains(item.id) {
            Button(role: .destructive) {
                config.visibleDockIds.removeAll { $0 == item.id }
            } label: {
                Label("从 Dock 移除", systemImage: "minus.circle")
            }
        } else if config.visibleDockIds.count >= DockRegistry.maxCount {
            // 满了：仍列出这一项但置灰，第二行说明原因
            Button {} label: {
                Label("添加到 Dock", systemImage: "plus.circle")
                Text("Dock 已满，先移除一项")
            }
            .disabled(true)
        } else {
            Button {
                config.visibleDockIds.insert(item.id, at: DockRegistry.insertionIndex(in: config.visibleDockIds))
            } label: {
                Label("添加到 Dock", systemImage: "plus.circle")
            }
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
        case "zhidao":
            ZhidaoPage()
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
        // 长按浮起时的轮廓
        .contentShape(.contextMenuPreview, .rect(cornerRadius: 16))
    }
}

/// 我的页（对应 profile_page.dart）：账号信息 + 个人标签 + 守护 / 外观 / 通用设置 + 关于 + 退出登录。
/// 设置项直接列在本页，没有「设置」中间页
struct ProfilePage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var authBus: AuthBus

    @EnvironmentObject private var config: AppConfig

    @State private var showLogin = false
    @State private var confirmLogout = false
    @State private var confirmWipe = false
    @State private var isWiping = false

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
                            // 点数字发起的刷新给结果反馈（并入了在途的请求时还没有结果，不给）
                            let store = environment.profileLabels
                            guard !store.isLoading else { return }
                            Haptics.outcome(!store.hasError)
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

            // 设置项直接摊在本页（2026-11-11，原先是 我的 → 设置 再进各项，守护要点三层）
            Section {
                GuardianEntryRow(guardian: environment.guardian)
            }

            // 单选的设置是行内菜单，多项的才单独一页（个性化设置见 PersonalizationPages.swift）
            Section("外观") {
                NavigationLink {
                    SetThemeColorPage()
                } label: {
                    Label("主题色", systemImage: "paintpalette")
                }
                AppearanceModeRow()
                NavigationLink {
                    AppIconPage()
                } label: {
                    Label("App 图标", systemImage: "apps.iphone")
                }
                NavigationLink {
                    CourseStyleSettingsPage()
                } label: {
                    Label("课程样式", systemImage: "square.grid.3x3")
                }
                NavigationLink {
                    HomeLayoutSettingsPage()
                } label: {
                    Label("主页卡片", systemImage: "rectangle.stack")
                }
                FontScaleRow()
            }

            Section("通用") {
                LanguageRow()
                LaunchTabRow()
                NavigationLink {
                    SetDockPage()
                } label: {
                    Label("Dock 设置", systemImage: "square.grid.2x2")
                }
                NavigationLink {
                    CampusVisibilitySettingsPage()
                } label: {
                    Label("校园页", systemImage: "graduationcap")
                }
                Toggle(isOn: $config.enablePageTransitionAnimation) {
                    Label("课表翻周动画", systemImage: "timer")
                }
            }

            Section {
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

            // 清除数据排在最末（比退出登录更重，离常用项最远）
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
                        Text("清除所有数据")
                    }
                }
                .frame(maxWidth: .infinity)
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
        // 知到独立账号仅在清除全部数据时退出，保留设备标识。
        await environment.zhidao.logout()
        // 小组件刷新与 isWiping 复位须在 clearAllUserData 之前：
        // 清配置会把 RootView 切回向导，本页面随即销毁
        WidgetUpdateService.reloadTimelines()
        isWiping = false
        // App 图标也是个性化设置，一并换回默认（系统会弹一次提示）
        if UIApplication.shared.alternateIconName != nil {
            try? await UIApplication.shared.setAlternateIconName(nil)
        }
        config.clearAllUserData()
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
                                        .numericChange(label.value)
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

/// 「我的」页的守护入口：行尾写连接状态，不用点进去就知道守护在不在工作。
/// 单独成视图观察 `guardian`——`AppEnvironment` 不转发它的变化（见 `ui-guardian.md`）
private struct GuardianEntryRow: View {
    @ObservedObject var guardian: GuardianManager

    var body: some View {
        NavigationLink {
            GuardianSettingsPage()
        } label: {
            // 状态写在值位（箭头左边）。不用 .badge：iOS 27 把它排到箭头右边
            LabeledContent {
                status
            } label: {
                Label("守护", systemImage: "shield.lefthalf.filled")
            }
        }
    }

    private var status: Text {
        guard guardian.loggedIn else { return Text("未连接") }
        if guardian.lastError != nil { return Text("无法连接") }
        return guardian.status == nil ? Text("正在连接") : Text("已连接")
    }
}

/// 字体大小：三选一，行内菜单直接选（原先单独一页，页里只有这一个选择）
private struct FontScaleRow: View {
    @EnvironmentObject private var config: AppConfig

    var body: some View {
        Picker(selection: $config.fontScale) {
            Text("小").tag("small")
            Text("跟随系统").tag("")
            Text("大").tag("large")
        } label: {
            Label("字体大小", systemImage: "textformat.size")
        }
        .pickerStyle(.menu)
    }
}

/// 语言：行内菜单直接选（覆盖 UI 文案经 Localizable.xcstrings 本地化，键为中文原文）
private struct LanguageRow: View {
    /// 选中值（"" = 跟随系统）。出现时从 App 偏好域实时读取，保证系统侧改过语言后回显真实状态；
    /// 只在用户点选时（`selection` 的 set）写存储并提示重启——用 onChange 监听会把 onAppear 的
    /// 初始化赋值也当成用户选择，一出现就写覆盖并弹窗
    @State private var language = ""
    @State private var pendingRestart = false

    var body: some View {
        Picker(selection: selection) {
            Text("跟随系统").tag("")
            Text("中文").tag("zh-Hans")
            Text("English").tag("en")
        } label: {
            Label("语言", systemImage: "globe")
        }
        .pickerStyle(.menu)
        .onAppear {
            AppLanguageOverride.migrateLegacyIfNeeded()
            language = AppLanguageOverride.current()
        }
        .alert("需要重启", isPresented: $pendingRestart) {
            Button("好", role: .cancel) {}
        } message: {
            Text("语言设置将在重新打开 App 后生效。")
        }
    }

    private var selection: Binding<String> {
        Binding {
            language
        } set: { newValue in
            guard newValue != language else { return }
            language = newValue
            AppLanguageOverride.set(newValue)
            pendingRestart = true
        }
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
