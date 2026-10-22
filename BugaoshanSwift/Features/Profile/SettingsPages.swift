import SwiftUI

// MARK: - 主题色设置（set_theme_color_page.dart）

struct SetThemeColorPage: View {
    @EnvironmentObject private var config: AppConfig

    static let presets: [(name: String, argb: Int)] = [
        ("川大蓝", 0xFF2196F3),
        ("松绿", 0xFF3FA796),
        ("竹青", 0xFF5AB8A8),
        ("绛紫", 0xFF8B7CF6),
        ("珊瑚", 0xFFE86A92),
        ("琥珀", 0xFFE8A33D),
        ("朱红", 0xFFE05D5D),
        ("墨灰", 0xFF536473),
    ]

    /// 「跟随系统」的展示色：AccentColor 资产未配色即系统默认 systemBlue。
    /// 不能用 Color.accentColor——它在 RootView 的 .tint 之下解析为当前主题色
    static let systemAccent = Color(uiColor: .systemBlue)

    @State private var extractFailed = false
    @State private var isExtracting = false

    var body: some View {
        List {
            Section("预设") {
                Button {
                    config.themeColorFromBackground = false
                    config.themeColorARGB = 0
                } label: {
                    checkRow("跟随系统", color: Self.systemAccent, selected:!config.themeColorFromBackground && config.themeColorARGB == 0)
                }
                ForEach(Self.presets, id: \.name) { preset in
                    Button {
                        config.themeColorFromBackground = false
                        config.themeColorARGB = preset.argb
                    } label: {
                        checkRow(LocalizedStringKey(preset.name), color: preset.argb.argbColor,
                                 selected: !config.themeColorFromBackground && config.themeColorARGB == preset.argb)
                    }
                }
            }
            Section("自定义") {
                ColorPicker("选择颜色", selection: pickerColor, supportsOpacity: false)
            }
            backgroundSection
        }
        .navigationTitle("主题色")
        .navigationBarTitleDisplayMode(.inline)
        .alert("取色失败", isPresented: $extractFailed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("无法从背景图提取颜色，请重新设置背景图。")
        }
    }

    /// ColorPicker 直接绑定当前生效色（含背景图取色分支）：
/// 不用 @State + onAppear 同步，避免程序赋值触发 onChange 把
    /// 背景图取色模式静默切换为自定义模式
    private var pickerColor: Binding<Color> {
        Binding(
            get: { config.themeColor ?? Color.accentColor },
            set: { newValue in
                config.themeColorFromBackground = false
                config.themeColorARGB = newValue.argbValue
            }
        )
    }

    /// 背景图主色模式（set_theme_color_page.dart 的背景图片模式）：
    /// 取课表背景图主色为主题色；未设背景图时引导去课程样式页
    @ViewBuilder
    private var backgroundSection: some View {
        Section("背景图") {
            if config.backgroundImagePath != nil {
                Button {
                    applyBackgroundColor()
                } label: {
                    HStack {
                        Circle()
                            .fill(config.backgroundDominantColorARGB != 0
                                  ? AnyShapeStyle(config.backgroundDominantColorARGB.argbColor)
                                  : AnyShapeStyle(Color(.systemGray4)))
                            .frame(width: 22, height: 22)
                        Text("跟随背景图主色")
                            .foregroundStyle(config.backgroundDominantColorARGB != 0
                                             ? config.backgroundDominantColorARGB.argbColor
                                             : Color.primary)
                        Spacer()
                        if isExtracting {
                            ProgressView().controlSize(.small)
                        } else if config.themeColorFromBackground {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .disabled(isExtracting)
            } else {
                NavigationLink {
                    CourseStyleSettingsPage()
                } label: {
                    HStack {
                        Circle()
                            .fill(Color(.systemGray4))
                            .frame(width: 22, height: 22)
                        Text("跟随背景图主色")
                    }
                }
                Text("设置课表背景图后，可从中提取主题色。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func applyBackgroundColor() {
        guard let path = config.backgroundImagePath else { return }
        // 已有提取结果直接生效；否则后台提取（解码 + 像素遍历不卡主线程）
        if config.backgroundDominantColorARGB != 0 {
            config.themeColorFromBackground = true
            return
        }
        isExtracting = true
        Task {
            let extracted = await Task.detached(priority: .userInitiated) {
                BackgroundColorExtractor.dominantColorARGB(atPath: path)
            }.value
            if let extracted {
                config.backgroundDominantColorARGB = extracted
                config.themeColorFromBackground = true
            } else {
                extractFailed = true
            }
            isExtracting = false
        }
    }

    /// 名称文字用该项自身颜色：List 内 Button 的 `.primary` 层级样式会解析为当前 tint，
    /// 导致所有名称随主题色一起变色
    private func checkRow(_ name: LocalizedStringKey, color: Color, selected: Bool) -> some View {
        HStack {
            Circle().fill(color).frame(width: 22, height: 22)
            Text(name).foregroundStyle(color)
            Spacer()
            if selected {
                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
            }
        }
    }
}

// MARK: - Dock 设置（set_dock_page.dart）

/// 主 dock 项的增删与排序：顶部实时预览 → 已添加（常驻编辑态拖动排序、行首移除）
/// → 按校园页分组列出可添加项 → 恢复默认。
/// 主页/课表/校园/我的是 tab 根页面，其余功能页在 dock 里是快捷入口（见 MainTabView）
struct SetDockPage: View {
    @EnvironmentObject private var config: AppConfig

    @State private var confirmReset = false

    private var addedItems: [DockItem] {
        config.visibleDockIds.compactMap(DockRegistry.item(id:))
    }

    /// 可添加项：根页面一组，功能页沿用校园页分组
    private var availableSections: [(title: String, items: [DockItem])] {
        let groups = [(title: "页面", ids: ["home", "course", "campus", "profile"])] + DockRegistry.campusSections
        return groups.map { group in
            (group.title, group.ids.filter { !config.visibleDockIds.contains($0) }.compactMap(DockRegistry.item(id:)))
        }
        .filter { !$0.items.isEmpty }
    }

    private var isFull: Bool {
        config.visibleDockIds.count >= DockRegistry.maxCount
    }

    var body: some View {
        List {
            Section {
                DockPreview(ids: config.visibleDockIds)
                    .integralHeight()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            Section {
                ForEach(addedItems, id: \.id) { item in
                    let fixed = DockRegistry.fixedIds.contains(item.id)
                    HStack(spacing: 12) {
                        // 自绘删除控件（不用系统 onDelete）：固定项也占同一列、置灰，
                        // 各分区行首对齐；点一下即移除，可随时从下方加回
                        Button {
                            withAnimation {
                                config.visibleDockIds.removeAll { $0 == item.id }
                            }
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.title3)
                                .foregroundStyle(Color.white, fixed ? Color(.systemGray3) : Color.red)
                        }
                        .buttonStyle(.borderless)
                        .disabled(fixed)
                        .accessibilityLabel(Text("从 Dock 移除"))
                        DockItemIcon(item: item)
                        Text(LocalizedStringKey(item.label))
                        Spacer()
                        if fixed {
                            Text("固定")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .integralHeight()
                }
                .onMove { from, to in
                    var ids = addedItems.map(\.id)
                    ids.move(fromOffsets: from, toOffset: to)
                    config.visibleDockIds = ids
                }
            } header: {
                Text("已添加 \(config.visibleDockIds.count)/\(DockRegistry.maxCount)")
                    .integralHeight()
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("拖动调整顺序。课表和我的固定在 Dock 中；其余功能页是快捷入口，点按后直接打开该页面。")
                    if isFull {
                        Text("Dock 最多 \(DockRegistry.maxCount) 项，移除一项后才能添加。")
                    }
                }
            }

            ForEach(availableSections, id: \.title) { section in
                Section(LocalizedStringKey(section.title)) {
                    ForEach(section.items, id: \.id) { item in
                        Button {
                            withAnimation {
                                config.visibleDockIds.insert(item.id, at: DockRegistry.insertionIndex(in: config.visibleDockIds))
                            }
                        } label: {
                            HStack(spacing: 12) {
                                // 与上方删除控件同列
                                Image(systemName: "plus.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white, isFull ? Color.secondary : Color.green)
                                DockItemIcon(item: item)
                                    .opacity(isFull ? 0.5 : 1)
                                // Button 内 .primary 会解析成主题色，禁用变灰也要自己处理
                                Text(LocalizedStringKey(item.label))
                                    .foregroundStyle(isFull ? Color.secondary : Color.primary)
                            }
                        }
                        .disabled(isFull)
                        .accessibilityHint(Text("添加到 Dock"))
                    }
                }
            }

            Section {
                Button("恢复默认") {
                    confirmReset = true
                }
                .disabled(config.visibleDockIds == AppConfig.defaultVisibleDockIds)
                .confirmationDialog("恢复默认 Dock？", isPresented: $confirmReset, titleVisibility: .visible) {
                    Button("恢复默认", role: .destructive) {
                        withAnimation { config.resetDockToDefault() }
                    }
                } message: {
                    Text("Dock 将恢复为主页、课表、校园、我的。")
                }
            }
        }
        // 常驻编辑态：拖动手柄始终可见，不用再点「编辑」
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Dock 设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Dock 实时预览：仿液态玻璃 tab bar，启动时停留的 tab 呈选中态
private struct DockPreview: View {
    let ids: [String]

    var body: some View {
        let selected = DockRegistry.initialTab(in: ids)
        HStack(spacing: 0) {
            ForEach(ids.compactMap(DockRegistry.item(id:)), id: \.id) { item in
                let isSelected = item.id == selected
                VStack(spacing: 3) {
                    Image(systemName: item.icon)
                        .font(.title3.weight(.medium))
                        .frame(height: 24)
                    Text(LocalizedStringKey(item.dockLabel))
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background {
                    if isSelected {
                        Capsule().fill(Color.primary.opacity(0.08))
                    }
                }
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .animation(.snappy, value: ids)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Dock 预览"))
    }
}

/// 把高度向上取整到整点。「已添加」分区增删行后，变动处与上一行之间会漏出 1px 页面底色
///（亚像素取整，看着像一条残留的通栏分隔线；与动画、编辑态、行身份无关，均实测排除）；
/// 预览、页眉与行内容的高度都落在整点后不再出现
private struct IntegralHeightLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width, height: size.height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(bounds.size))
    }
}

private extension View {
    func integralHeight() -> some View {
        IntegralHeightLayout { self }
    }
}

/// Dock 项图标：与校园页功能格同一视觉（主题色浅底圆角块）
struct DockItemIcon: View {
    let item: DockItem

    var body: some View {
        let accent = item.accent.argbColor
        Image(systemName: item.icon)
            .font(.body.weight(.medium))
            .foregroundStyle(accent)
            .frame(width: 30, height: 30)
            .background(accent.opacity(0.14), in: .rect(cornerRadius: 8))
    }
}

// MARK: - 动画时长（set_duration_page.dart）

/// 页面切换动画开关 + 时长滑块（0–1000ms，50ms 一档）+ 循环预览
struct SetDurationPage: View {
    @EnvironmentObject private var config: AppConfig

    /// 预览方块是否处于放大态（按当前时长往复切换）
    @State private var previewExpanded = false

    var body: some View {
        List {
            Section {
                Toggle("页面切换动画", isOn: $config.enablePageTransitionAnimation)
            } footer: {
                Text("关闭后课表翻周等页面切换不再播放动画。")
            }
            Section("动画时长") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("时长")
                        Spacer()
                        Text(verbatim: "\(Int(config.pageTransitionDurationMs)) ms")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $config.pageTransitionDurationMs, in: 0...1000, step: 50) {
                        Text("动画时长")
                    }
                    .disabled(!config.enablePageTransitionAnimation)
                }
                .padding(.vertical, 2)
            }
            Section {
                previewCard
                    .frame(maxWidth: .infinity)
                    .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
            } footer: {
                Text("时长影响课表翻周等页面切换动画的快慢。")
            }
            Section {
                Button("设为默认（250 ms）") {
                    config.pageTransitionDurationMs = 250
                }
            }
        }
        .navigationTitle("动画")
        .navigationBarTitleDisplayMode(.inline)
        // 循环预览：task(id:) 随页面销毁自动取消；时长/开关变化时重启
        .task(id: "\(Int(config.pageTransitionDurationMs))-\(config.enablePageTransitionAnimation)") {
            while !Task.isCancelled {
                let duration = max(config.pageTransitionDurationMs, 1) / 1000
                withAnimation(config.enablePageTransitionAnimation ? .easeInOut(duration: duration) : nil) {
                    previewExpanded.toggle()
                }
                try? await Task.sleep(for: .seconds(duration + 0.8))
            }
        }
    }

    /// 预览卡：方块按当前时长在两种尺寸/圆角间往复（对应 Flutter 版 AnimatedContainer 预览）
    private var previewCard: some View {
        RoundedRectangle(cornerRadius: previewExpanded ? 28 : 10)
            .fill(previewExpanded ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.secondary.opacity(0.35)))
            .frame(width: previewExpanded ? 120 : 80, height: previewExpanded ? 120 : 80)
            .overlay {
                Image(systemName: "mountain.2.fill")
                    .rotationEffect(.degrees(180))
                    .foregroundStyle(previewExpanded ? Color.white : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 150)
    }
}

// MARK: - 字体与语言（set_font_page.dart / set_language_page.dart）

struct SetFontPage: View {
    @EnvironmentObject private var config: AppConfig

    var body: some View {
        List {
            Picker("字体大小", selection: $config.fontScale) {
                Text("小").tag("small")
                Text("跟随系统").tag("")
                Text("大").tag("large")
            }
            .pickerStyle(.inline)
        }
        .navigationTitle("字体大小")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// App 级语言覆盖：读写 App 自身偏好域的 AppleLanguages（与系统「设置 → App → 语言」
/// 同一存储，双向一致）
enum AppLanguageOverride {
    /// 语言页 Picker 的 tag（与 Localizable.xcstrings 的语言一致）；"" 表示跟随系统
    static let supported = ["zh-Hans", "en"]
    private static let key = "AppleLanguages"
    /// 旧实现的独立键（与系统每-App 语言设置脱钩，已废弃，只做一次性迁移）
    private static let legacyKey = "app_language"

    /// App 偏好域里的覆盖值（nil = 跟随系统）。不能用 `stringArray(forKey:)`：未覆盖时
    /// 合并查找会落到全局域的系统语言列表（如 zh-Hans-US），把「跟随系统」误判成钉选
    static func stored(in defaults: UserDefaults = .standard,
                       domain: String = Bundle.main.bundleIdentifier ?? "") -> String? {
        (defaults.persistentDomain(forName: domain)?[key] as? [String])?.first
    }

    /// 页面回显用的选中值："" = 跟随系统，其余归一到 `supported` 里的 tag
    static func current(in defaults: UserDefaults = .standard,
                        domain: String = Bundle.main.bundleIdentifier ?? "") -> String {
        stored(in: defaults, domain: domain).map(pickerTag(for:)) ?? ""
    }

    /// 带地区的标识（系统每-App 设置写的 zh-Hans-US / en-GB、旧版的 zh）按系统规则匹配到
    /// `supported`；匹配结果语言不同（不支持的语言会回落到某个可用本地化）时原样返回
    static func pickerTag(for identifier: String) -> String {
        guard let match = Bundle.preferredLocalizations(from: supported, forPreferences: [identifier]).first,
              Locale.Language(identifier: match).languageCode == Locale.Language(identifier: identifier).languageCode
        else { return identifier }
        return match
    }

    /// 用户选择：写入覆盖，"" 则移除（回落跟随系统）
    static func set(_ tag: String, in defaults: UserDefaults = .standard) {
        if tag.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set([tag], forKey: key)
        }
    }

    /// 旧键一次性迁移：App 域未设置覆盖时采用旧偏好，之后删除旧键——否则用户改回
    /// 「跟随系统」后下次进入又会被旧键重新钉选
    static func migrateLegacyIfNeeded(in defaults: UserDefaults = .standard,
                                      domain: String = Bundle.main.bundleIdentifier ?? "") {
        guard let legacy = defaults.string(forKey: legacyKey) else { return }
        if !legacy.isEmpty && stored(in: defaults, domain: domain) == nil {
            set(pickerTag(for: legacy), in: defaults)
        }
        defaults.removeObject(forKey: legacyKey)
    }
}

/// 语言切换（覆盖 UI 文案经 Localizable.xcstrings 本地化，键为中文原文）
struct SetLanguagePage: View {
    /// Picker 选中值（"" = 跟随系统）。进入页面时从 App 偏好域实时读取，保证系统侧改过
    /// 语言后 App 内回显真实状态；只在用户点选时（`selection` 的 set）写存储并提示重启——
    /// 用 onChange 监听会把 onAppear 的初始化赋值也当成用户选择，一进页面就写覆盖并弹窗
    @State private var language = ""
    @State private var pendingRestart = false

    var body: some View {
        List {
            Picker("语言", selection: selection) {
                Text("跟随系统").tag("")
                Text("中文").tag("zh-Hans")
                Text("English").tag("en")
            }
            .pickerStyle(.inline)
            Section {
                Text("切换语言后需要重新启动 App 才能完全生效。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("语言")
        .navigationBarTitleDisplayMode(.inline)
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

// MARK: - 开发者页（dev_page.dart + auth_log_viewer_page.dart）

struct DevPage: View {
    @EnvironmentObject private var config: AppConfig

    var body: some View {
        List {
            Section("诊断") {
                NavigationLink {
                    AuthLogViewerPage()
                } label: {
                    Label("认证日志", systemImage: "doc.text.magnifyingglass")
                }
                NavigationLink {
                    GuardianPushTestPage()
                } label: {
                    Label("推送测试", systemImage: "bell.badge")
                }
            }
            Section("关于本机") {
                LabeledContent("系统", value: UIDevice.current.systemName + " " + UIDevice.current.systemVersion)
                LabeledContent("设备", value: UIDevice.current.model)
                LabeledContent("语言", value: Locale.current.identifier)
            }
            Section {
                Button(role: .destructive) {
                    config.developerModeEnabled = false
                } label: {
                    Text("关闭开发者模式")
                }
            }
        }
        .navigationTitle("开发者")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 认证日志查看器：级别过滤 + 复制/清空
struct AuthLogViewerPage: View {
    @State private var logText = AuthLogger.shared.exportText()
    @State private var levelFilter = ""
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("级别", selection: $levelFilter) {
                Text("全部").tag("")
                Text("W 警告").tag("W")
                Text("E 错误").tag("E")
            }
            .pickerStyle(.segmented)
            .padding(8)
            ScrollView {
                Text(filteredText)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
        }
        .navigationTitle("认证日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = filteredText
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                Button(role: .destructive) {
                    AuthLogger.shared.clear()
                    logText = ""
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
        .onAppear {
            logText = AuthLogger.shared.exportText()
        }
    }

    private var filteredText: String {
        guard !levelFilter.isEmpty else { return logText }
        let marker = "[\(levelFilter)]"
        return logText
            .components(separatedBy: "\n")
            .filter { $0.contains(marker) }
            .joined(separator: "\n")
    }
}

// MARK: - 更新检查（关于页内嵌）

struct UpdateCheckSection: View {
    @EnvironmentObject private var config: AppConfig

    @State private var isChecking = false
    @State private var resultMessage: String?
    @State private var updateURL: URL?

    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    var body: some View {
        Section("更新") {
            Toggle("包含预发布版", isOn: $config.includePrerelease)
            Button {
                Task { await check() }
            } label: {
                HStack {
                    if isChecking {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
            .disabled(isChecking)
            if let resultMessage {
                Text(resultMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let updateURL {
                Link(destination: updateURL) {
                    Label("前往下载页", systemImage: "arrow.up.right.square")
                }
            }
        }
        .alert("检查更新", isPresented: Binding(
            get: { resultMessage != nil && updateURL == nil },
            set: { if !$0 { resultMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(resultMessage ?? "")
        }
    }

    private func check() async {
        isChecking = true
        resultMessage = nil
        updateURL = nil
        defer { isChecking = false }
        do {
            let latest = try await UpdateChecker.fetchLatestVersion()
            if UpdateChecker.hasUpdate(currentVersion: currentVersion, latestVersion: latest) {
                resultMessage = String(localized: "发现新版本 \(latest)")
                updateURL = URL(string: "https://github.com/\(UpdateChecker.githubRepo)/releases/latest")
                return
            }
            if config.includePrerelease {
                if let pre = try await UpdateChecker.fetchLatestPrerelease(),
                   UpdateChecker.isNewerPrerelease(pre, currentVersion: currentVersion, gitTag: "v\(currentVersion)") {
                    resultMessage = String(localized: "发现预发布版 \(pre)")
                    updateURL = URL(string: "https://github.com/\(UpdateChecker.githubRepo)/releases")
                    return
                }
            }
            resultMessage = String(localized: "已是最新版本（\(currentVersion)）")
        } catch {
            resultMessage = String(localized: "检查失败：\(error.localizedDescription)")
        }
    }
}
