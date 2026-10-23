import SwiftUI

/// 课表横向翻周：分页 ScrollView 里放非惰性 HStack，当前页前后各 `radius` 页是建好、排好版的真实网格，
/// 其余页是同尺寸的空白占位。
///
/// 不用 `TabView(.page)`：它在某页滑入视野时才给那一页排版，一页二三十张课程卡的中文断行要十几毫秒，
/// 每次翻页都在滑动途中掉帧（用户反馈「滑起来卡卡的」）。这里滑动途中不改任何视图状态，只是移动图层：
/// 停稳后才提交页码（顶栏标题、日期随之更新）并补建页，一帧只建一页；
/// 连续快速翻页一直没停下时，才在越过一半时补建前方那一页。
///
/// 按钮翻到相邻页带动画；跨多页跳转（选择周次、回到本周、切换课表）直接定位，中间的页没建，滑过去会是空白
struct CourseWeekPager<Page: View>: View {
    let pageCount: Int
    @Binding var selection: Int
    /// 按钮翻到相邻页的动画（nil = 关闭翻页动画）
    let animation: Animation?
    @ViewBuilder let page: (Int) -> Page

    /// 当前页前后各建几页：2 页保证滑完一页、还没停稳时再滑，下一页也已经排好版
    private let radius = 2

    /// 已建好的页（闭区间）。首次出现只建当前页，之后逐帧向两侧补建
    @State private var built: ClosedRange<Int>
    @State private var tracker: ScrollTracker
    /// 首次出现时的滚动位置（只用于初始定位）
    private let initialAnchor: UnitPoint

    init(
        pageCount: Int,
        selection: Binding<Int>,
        animation: Animation?,
        @ViewBuilder page: @escaping (Int) -> Page
    ) {
        self.pageCount = pageCount
        _selection = selection
        self.animation = animation
        self.page = page
        let index = selection.wrappedValue
        _built = State(initialValue: index...index)
        _tracker = State(initialValue: ScrollTracker(visible: index))
        initialAnchor = UnitPoint(x: pageCount > 1 ? Double(index) / Double(pageCount - 1) : 0, y: 0.5)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(0..<pageCount, id: \.self) { index in
                        ZStack {
                            if built.contains(index) {
                                page(index)
                            }
                        }
                        .containerRelativeFrame([.horizontal, .vertical])
                        // 只有停着的这一页能点：手指按下时 SwiftUI 要为可点的视图更新响应链，
                        // 五页一百多个课程卡按钮全部参与时，每次按下都要多花十几毫秒
                        .allowsHitTesting(index == selection)
                        .accessibilityHidden(index != selection)
                    }
                }
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(initialAnchor, for: .initialOffset)
            .onScrollGeometryChange(for: Int.self) { geometry in
                guard geometry.containerSize.width > 0 else { return tracker.visible }
                return Int((geometry.contentOffset.x / geometry.containerSize.width).rounded())
            } action: { old, visible in
                tracker.visible = visible
                // 连续快速翻页一直没停下：前方那一页还没建就立即补建（只建这一页），免得滑过去是空白
                guard tracker.isScrolling else { return }
                let ahead = visible > old ? visible + 1 : visible - 1
                if (0..<pageCount).contains(ahead), !built.contains(ahead) {
                    built = min(built.lowerBound, ahead, visible)...max(built.upperBound, ahead, visible)
                }
            }
            .onScrollPhaseChange { _, phase in
                tracker.isScrolling = phase != .idle
                if phase == .idle {
                    // 停稳后才提交页码，顶栏重算与补建都不落在滑动途中
                    if tracker.visible != selection, (0..<pageCount).contains(tracker.visible) {
                        selection = tracker.visible
                    }
                    fillBuiltPages(around: tracker.visible)
                } else {
                    tracker.fill?.cancel()
                }
            }
            .onChange(of: selection) { _, target in
                // 按钮/菜单翻页（滑动停稳后提交的页码与 visible 相同，不再滚动）
                let visible = tracker.visible
                guard visible != target else { return }
                if abs(target - visible) == 1, let animation {
                    built = min(built.lowerBound, target)...max(built.upperBound, target)
                    withAnimation(animation) {
                        proxy.scrollTo(target, anchor: .leading)
                    }
                } else {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        if !built.contains(target) {
                            built = target...target
                        }
                        proxy.scrollTo(target, anchor: .leading)
                    }
                    tracker.visible = target
                    fillBuiltPages(around: target)
                }
            }
            .onChange(of: pageCount) {
                fillBuiltPages(around: selection)
            }
            .onAppear {
                fillBuiltPages(around: selection)
            }
        }
    }

    /// 把已建范围调整到当前页前后各 `radius` 页：范围外的页立即丢掉，缺的页每帧补建一页（先往后翻的方向）
    private func fillBuiltPages(around index: Int) {
        tracker.fill?.cancel()
        guard pageCount > 0 else { return }
        let current = min(max(index, 0), pageCount - 1)
        let target = max(current - radius, 0)...min(current + radius, pageCount - 1)
        if built.contains(current) {
            built = max(built.lowerBound, target.lowerBound)...min(built.upperBound, target.upperBound)
        } else {
            built = current...current
        }
        guard built != target else { return }
        tracker.fill = Task {
            while built != target {
                // 先让出一帧：当前页先上屏，补建的页不和它挤在同一帧
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled, !tracker.isScrolling else { return }
                built = built.upperBound < target.upperBound
                    ? built.lowerBound...(built.upperBound + 1)
                    : (built.lowerBound - 1)...built.upperBound
            }
        }
    }
}

/// 滑动途中的临时状态：放在引用里而不是 @State，滑动时改它不会触发视图重算
@MainActor
private final class ScrollTracker {
    /// 当前停在（或滑动中越过一半的）哪一页
    var visible: Int
    var isScrolling = false
    var fill: Task<Void, Never>?

    init(visible: Int) {
        self.visible = visible
    }
}
