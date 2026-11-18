import SwiftUI
import UIKit

// 个性化设置（2026-11-18）：外观模式、启动页（「我的」页行内菜单）、App 图标、主页卡片、校园页。
// 单选的设置是行内菜单，不单独占一页；多项的才有自己的页面（同字体大小、语言的约定）

// MARK: - 外观模式（行内菜单）

struct AppearanceModeRow: View {
    @EnvironmentObject private var config: AppConfig

    var body: some View {
        Picker(selection: $config.appearanceMode) {
            Text("跟随系统").tag(AppearanceMode.system)
            Text("浅色").tag(AppearanceMode.light)
            Text("深色").tag(AppearanceMode.dark)
        } label: {
            Label("外观模式", systemImage: "circle.lefthalf.filled")
        }
        .pickerStyle(.menu)
    }
}

// MARK: - 启动页（行内菜单）

/// 只能选 Dock 里的根页面（快捷入口不能当启动页）。选中值显示的是实际会停的页面：
/// 默认规则（主页优先）显示为主页，选的页被移出 Dock 后显示为回落到的页面
struct LaunchTabRow: View {
    @EnvironmentObject private var config: AppConfig

    private var rootItems: [DockItem] {
        config.visibleDockIds.filter(DockRegistry.rootTabIds.contains).compactMap(DockRegistry.item(id:))
    }

    var body: some View {
        Picker(selection: selection) {
            ForEach(rootItems, id: \.id) { item in
                Text(LocalizedStringKey(item.label)).tag(item.id)
            }
            Text("上次停留的页面").tag(DockRegistry.lastTabPreference)
        } label: {
            Label("启动页", systemImage: "arrow.up.forward.app")
        }
        .pickerStyle(.menu)
    }

    private var selection: Binding<String> {
        Binding {
            if config.launchTab == DockRegistry.lastTabPreference { return DockRegistry.lastTabPreference }
            return DockRegistry.launchTab(in: config.visibleDockIds, preference: config.launchTab, lastTab: nil)
        } set: { newValue in
            config.launchTab = newValue
        }
    }
}

// MARK: - App 图标

/// 备用图标网格（每行 3 个），点按即换。系统换图标时一定会弹一次「已更改图标」提示
struct AppIconPage: View {
    /// 当前图标（nil = 默认）。系统记着，不进 AppConfig；onAppear 在首帧前读好
    @State private var current: String?
    @State private var failureMessage: String?

    var body: some View {
        List {
            Section {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 20) {
                    ForEach(AppIconOption.all) { option in
                        Button {
                            select(option)
                        } label: {
                            AppIconCell(option: option, isSelected: option.iconName == current)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 10)
            } footer: {
                Text("更换图标时系统会弹出一次提示。")
            }
        }
        .navigationTitle("App 图标")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { current = UIApplication.shared.alternateIconName }
        .alert("更换图标失败", isPresented: Binding(
            get: { failureMessage != nil },
            set: { if !$0 { failureMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: failureMessage ?? "")
        }
    }

    private func select(_ option: AppIconOption) {
        guard option.iconName != current, UIApplication.shared.supportsAlternateIcons else { return }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(option.iconName)
                current = option.iconName
            } catch {
                failureMessage = error.localizedDescription
            }
        }
    }
}

private struct AppIconCell: View {
    let option: AppIconOption
    let isSelected: Bool

    private static let size: CGFloat = 64
    /// 主屏图标圆角约为边长的 22.5%
    private static let shape = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)

    var body: some View {
        VStack(spacing: 8) {
            Image(option.previewAsset)
                .resizable()
                .frame(width: Self.size, height: Self.size)
                .clipShape(Self.shape)
                // 白底图标放在白色分组卡片上要有一圈细边
                .overlay { Self.shape.strokeBorder(Color(.separator), lineWidth: 0.5) }
                .padding(4)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: Self.size * 0.225 + 4, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    }
                }
            Text(option.title)
                .font(.caption)
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - 主页卡片

/// 主页分区的显隐与顺序 + 余额里显示哪几项。常驻编辑态（同 Dock 设置），拖动手柄始终可见
struct HomeLayoutSettingsPage: View {
    @EnvironmentObject private var config: AppConfig

    private var isDefault: Bool {
        config.homeSectionOrder == HomeSection.allCases
            && config.hiddenHomeSections.isEmpty
            && config.hiddenHomeBalanceKinds.isEmpty
    }

    var body: some View {
        List {
            Section {
                ForEach(config.homeSectionOrder) { section in
                    Toggle(isOn: sectionVisible(section)) {
                        HomeSectionLabel(section: section)
                    }
                }
                .onMove { from, to in
                    config.homeSectionOrder.move(fromOffsets: from, toOffset: to)
                }
            } header: {
                Text("卡片")
            } footer: {
                Text("拖动调整顺序。课程卡片固定在最上方；近期考试只在有未结束的考试时出现，校历只在近期有事件时出现。")
            }

            Section {
                ForEach(HomeBalanceItem.Kind.allCases, id: \.self) { kind in
                    Toggle(isOn: balanceVisible(kind)) {
                        HomeBalanceKindLabel(kind: kind)
                    }
                }
            } header: {
                Text("余额")
            } footer: {
                Text("关掉的项目不在主页显示。照明和空调电费都关掉后，主页不再自动查询电费。")
            }
            .disabled(config.hiddenHomeSections.contains(.balance))

            Section {
                Button("恢复默认") {
                    withAnimation { config.resetHomeLayout() }
                }
                .disabled(isDefault)
            }
        }
        .environment(\.editMode, .constant(.active))
        .selectionFeedback(trigger: config.homeSectionOrder)
        .navigationTitle("主页卡片")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func sectionVisible(_ section: HomeSection) -> Binding<Bool> {
        Binding {
            !config.hiddenHomeSections.contains(section)
        } set: { visible in
            if visible {
                config.hiddenHomeSections.remove(section)
            } else {
                config.hiddenHomeSections.insert(section)
            }
        }
    }

    private func balanceVisible(_ kind: HomeBalanceItem.Kind) -> Binding<Bool> {
        Binding {
            !config.hiddenHomeBalanceKinds.contains(kind)
        } set: { visible in
            if visible {
                config.hiddenHomeBalanceKinds.remove(kind)
            } else {
                config.hiddenHomeBalanceKinds.insert(kind)
            }
        }
    }
}

private struct HomeSectionLabel: View {
    let section: HomeSection

    var body: some View {
        switch section {
        case .exams:
            Label("近期考试", systemImage: "doc.text")
        case .balance:
            Label("余额", systemImage: "yensign.circle")
        case .calendar:
            Label("校历", systemImage: "calendar")
        }
    }
}

/// 图标与颜色同主页余额小卡片
private struct HomeBalanceKindLabel: View {
    let kind: HomeBalanceItem.Kind

    var body: some View {
        switch kind {
        case .campusCard:
            Label { Text("校园卡") } icon: { icon("creditcard.fill", .indigo) }
        case .network:
            Label { Text("网费") } icon: { icon("wifi", .green) }
        case .electric:
            Label { Text("照明电费") } icon: { icon("bolt.fill", .orange) }
        case .ac:
            Label { Text("空调电费") } icon: { icon("snowflake", .blue) }
        }
    }

    private func icon(_ symbol: String, _ tint: Color) -> some View {
        Image(systemName: symbol).foregroundStyle(tint)
    }
}

// MARK: - 校园页

/// 校园页显示哪些功能（按校园页分组逐项开关）。隐藏只影响校园页网格，Dock 与深链照常；
/// 校园页磁贴长按也能隐藏
struct CampusVisibilitySettingsPage: View {
    @EnvironmentObject private var config: AppConfig

    private var sections: [(title: String, items: [DockItem])] {
        DockRegistry.campusSections.map { section in
            (section.title, section.ids.compactMap(DockRegistry.item(id:)))
        }
    }

    var body: some View {
        List {
            ForEach(sections, id: \.title) { section in
                Section(LocalizedStringKey(section.title)) {
                    ForEach(section.items, id: \.id) { item in
                        Toggle(isOn: visible(item.id)) {
                            HStack(spacing: 12) {
                                DockItemIcon(item: item)
                                Text(LocalizedStringKey(item.label))
                            }
                        }
                    }
                }
            }

            Section {
                Button("全部显示") {
                    withAnimation { config.hiddenCampusIds = [] }
                }
                .disabled(config.hiddenCampusIds.isEmpty)
            } footer: {
                Text("隐藏的功能不在校园页显示，Dock 里的快捷入口不受影响。在校园页长按功能也可以隐藏。")
            }
        }
        .navigationTitle("校园页")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func visible(_ id: String) -> Binding<Bool> {
        Binding {
            !config.hiddenCampusIds.contains(id)
        } set: { visible in
            if visible {
                config.hiddenCampusIds.remove(id)
            } else {
                config.hiddenCampusIds.insert(id)
            }
        }
    }
}
