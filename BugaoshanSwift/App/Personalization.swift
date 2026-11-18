import SwiftUI
import UIKit

// 个性化设置的选项类型（2026-11-18）。每一项的默认值都等于加这些设置之前的样子：
// 全部保持默认时界面与原来逐像素一致（见 docs/agents/ui-navigation.md「个性化设置」）

// MARK: - 外观模式

/// 浅色 / 深色 / 跟随系统（「我的 → 外观 → 外观模式」）。默认跟随系统
enum AppearanceMode: String, CaseIterable {
    case system = ""
    case light
    case dark

    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    /// 直接设到窗口上，不用 `.preferredColorScheme`：后者从深色改回「跟随系统」时
    /// 已弹出的 sheet、系统弹窗不一定跟着变，窗口级覆盖对 UIKit 部分（定制的根导航栏等）同样生效
    @MainActor
    func apply() {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = interfaceStyle
            }
        }
    }
}

// MARK: - 启动页

extension DockRegistry {
    /// 启动页偏好取值「上次停留的页面」
    static let lastTabPreference = "last"

    /// 冷启动停在哪个 tab。`preference`：""（默认规则，同 `initialTab`）/ 根页面 id / `lastTabPreference`。
    /// 选中的页面不在 Dock 里（被移出了）或不是根页面时回落默认规则
    static func launchTab(in ids: [String], preference: String, lastTab: String?) -> String {
        let target = preference == lastTabPreference ? lastTab : preference
        if let target, ids.contains(target), rootTabIds.contains(target) {
            return target
        }
        return initialTab(in: ids)
    }
}

// MARK: - 主页卡片

/// 主页上可隐藏、可排序的分区。日期标题与课程卡片固定在最上面，不在此列
enum HomeSection: String, CaseIterable, Identifiable {
    case exams
    case balance
    case calendar

    var id: String { rawValue }

    /// 持久化的顺序归一化：丢掉未知与重复项，缺的按默认顺序补在末尾
    static func sanitizedOrder(_ raw: [String]) -> [HomeSection] {
        var result: [HomeSection] = []
        for value in raw {
            if let section = HomeSection(rawValue: value), !result.contains(section) {
                result.append(section)
            }
        }
        for section in allCases where !result.contains(section) {
            result.append(section)
        }
        return result
    }
}

// MARK: - App 图标

/// 备用 App 图标（`scripts/generate_app_icon.swift` 生成；名称与构建设置
/// `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES` 一致）。图标资产本身在 App 里读不到，
/// 设置页显示同名的预览图 `AppIconPreview-*`
struct AppIconOption: Identifiable {
    /// nil = 默认图标
    let iconName: String?
    let title: LocalizedStringResource
    let previewAsset: String

    var id: String { iconName ?? "default" }

    static let all: [AppIconOption] = [
        AppIconOption(iconName: nil, title: "默认", previewAsset: "AppIconPreview-Default"),
        AppIconOption(iconName: "AppIcon-Blue", title: "川大蓝", previewAsset: "AppIconPreview-Blue"),
        AppIconOption(iconName: "AppIcon-Green", title: "松绿", previewAsset: "AppIconPreview-Green"),
        AppIconOption(iconName: "AppIcon-Purple", title: "绛紫", previewAsset: "AppIconPreview-Purple"),
        AppIconOption(iconName: "AppIcon-Gray", title: "墨灰", previewAsset: "AppIconPreview-Gray"),
        AppIconOption(iconName: "AppIcon-Dark", title: "深色", previewAsset: "AppIconPreview-Dark"),
    ]

    static func option(named name: String?) -> AppIconOption {
        all.first { $0.iconName == name } ?? all[0]
    }
}

// MARK: - 背景图对齐

/// 背景图铺满时的裁切位置。默认居中（原来的样子）
enum BackgroundImageAlignment: String, CaseIterable {
    case center = ""
    case top
    case bottom

    var alignment: Alignment {
        switch self {
        case .center: .center
        case .top: .top
        case .bottom: .bottom
        }
    }
}
