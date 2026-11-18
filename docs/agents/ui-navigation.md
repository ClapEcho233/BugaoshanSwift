# UI 约定：导航、tab bar 与 Dock

`AGENTS.md` 的分册（用户已拍板，不要推翻；被否决的方案都写在条目里）。改 `MainTabView`、`RootNavigationBar`、`DockRegistry`、`SetDockPage`，或任何页面的导航栏按钮/标题菜单前先读。

## 导航与 tab bar

- tab bar 与 tab 根页面同层：push 二级页时新页面连同 tab bar 一起盖过去。结构固定为 `NavigationStack { TabView { … }.toolbar(.visible, for: .navigationBar).rootNavigationBarTakesNoSpace() }`（见 `App/MainTabView.swift`），**不要**改成每个 tab 各自一个 NavigationStack（tab bar 会浮在二级页上，用户否决过）
- 因此根页面标题/操作只能放在页面内容里：课表页内顶栏用 `.buttonStyle(.glass)` 圆钮 + Menu 标题菜单；校园/我的用内容内 largeTitle，左缘对齐 16pt
- 已实测排除的方案：每 tab 独立栈 + UIKit `hidesBottomBarWhenPushed`（SwiftUI 在中间插了 TabHostingController，无效）；外层栈里每 tab 再套 NavigationStack（被压平，导航栏不显示）；`.toolbar(.hidden, for: .tabBar)`（胶囊先行退场、转场生硬）
- **根页面保留一条透明、空的导航栏，转场同「设置」App**（2026-10-24 用户拍板，参照设置 App）：推入/返回两侧都有导航栏，导航栏本身不动，返回键固定在左上角原地凝结出现/消散，标题与页面内容随页面移动（交互式右滑同样）。原先根页面 `.toolbar(.hidden, for: .navigationBar)`，推入时系统把整条栏「从隐藏滑入」、返回时「滑出到隐藏」，走导航栏自己的动画节奏：27.1 真机上返回键起步时比页面超前 11–27pt（成绩 27pt、第二课堂 17pt），右滑返回时返回键/标题跳到别处（曾用 `InteractivePopBarAnchor` 把导航栏截图贴到退出页上规避，已删除），用户随后在模拟器上也看到明显脱钩。实现要点：① 必须显式 `.toolbar(.visible, for: .navigationBar)`——没有标题和按钮时 SwiftUI 会自动隐藏导航栏（只加 `.navigationBarTitleDisplayMode(.inline)` 时视图层级里根页面根本没有 NavigationBar）；② `App/RootNavigationBar.swift` 给导航栈根控制器设 `additionalSafeAreaInsets.top = -导航栏高度`，根页面安全区仍到状态栏下缘，四个根页面与隐藏导航栏时逐像素一致；③ 这条空导航栏不拦截点按（课表页内顶栏的翻周、标题菜单、「…」都在它的 y 62–116 范围内，实测照常可点），根页面下拉刷新转圈出现在大标题上方、松手后内容回原位。代价：返回键凝结/消散的约 0.1 秒会叠在根页面大标题（「校园」等，位于导航栏高度内）上，设置 App 的大标题在导航栏下方所以没有。根页面标题仍由内容承担：TabView 子视图的导航偏好传不到外层导航栏，导航栏大标题在单栈下也有 tab 间滚动跟踪不重绑的问题
- **导航栏按钮在推入/返回转场中保持稳定**（2026-10-24 用户真机录屏反馈「标题和按钮有时脱钩，不随页面一起位移」「进校园跑恰好加载完成时闪屏」，逐帧量返回键与页面内容的相对位置）：
  - 二级页的标题、副标题、标题菜单、工具栏按钮要在**推入时就确定**，不要等异步加载完成再增删：数据恰在转场中途到达时导航栏中途重排，返回键先落后页面约 23pt、下一帧又超前 7pt（校园跑首次进入，齿轮按钮在加载完成后才插入）；模拟器上页面停稳后插入按钮，返回键也会自己挪约 5pt。做法：按钮常驻、没数据时 `.disabled`（校园跑齿轮、计划完成度「全部展开」）；本地数据在 `init` 里同步读好（校历页 `AcademicCalendarService.localCalendar()`，原先在 task 里异步读，副标题、学期菜单、「今天」「导出」与星期表头都在推入后才出现）
  - 页面内容同理，推入后才异步读的本地数据会在转场中途才冒出来（2026-10-26 电费页实测）：`await` actor 读库本身 2–3ms，但回到主线程要等转场的布局做完，转场期间每次 `await` 约 0.25 秒，连读两次趋势图区空 0.4 秒。首帧就要显示的少量本地数据在 `onAppear` 里同步读（文档保证 onAppear 在首帧渲染前执行完）；数据库用 `DatabaseService` 的 nonisolated 同步读（`balanceRecordsNow`，与 actor 共用同一个 DatabaseQueue，按需照此加）。**不要放进 `init`**：`NavigationLink(destination:)` 每次父页面重绘都会构造目标页（电费页 init 在主页上被调用十余次）
  - 标题菜单修饰符**不要**写成 `if 条件 { content.toolbarTitleMenu {…} } else { content }`：切分支时整页视图被销毁重建（滚动位置、子视图状态全丢）。空的 `toolbarTitleMenu {}` 照样显示箭头（实测单方案也出现箭头），所以写成 `content.toolbar { if 条件 { ToolbarTitleMenu {…} } }`，条件只作用在工具栏内容上（学期 / 培养方案 / 综测学年菜单）
  - 根页面隐藏导航栏造成的系统性超前（返回键起步时比页面超前 11–27pt）已由上条「根页面保留透明空导航栏」解决
  - 单帧闪屏：转场开始前提交了一帧终态（推入时新页面直接铺满全屏、无导航栏；返回时根页面铺满），下一帧才从起点开始动画。用户录屏 14 次转场出现 2 次（首次进校园跑、从第二课堂返回），当时根页面还隐藏导航栏；27.0 模拟器上深链 14 次 + 真实点击 16 次均未复现，根因未定。根页面改为保留导航栏后待真机复查
  - 量法：录屏按帧取导航栏条带里返回键（最左的深色像素簇）与页面内一个参照物（粉色按钮 / 白色分段控件 / 卡片左缘）的 x 坐标，二者之差应恒定，变化即脱钩；单帧闪屏用「与前后帧差异都大、前后帧彼此相近」检出。用户把录屏放在 `~/Downloads` 时 Bash 读不到（系统隐私权限），用终端面板 `cp` 到临时目录再分析
- 二级页内嵌 TabView（如第二课堂）时 `Tab(role: .search)` + `.searchable` 不出搜索框，改用 `.safeAreaBar(edge: .top)` 放页内搜索框

## Dock 自定义（`DockRegistry` / `SetDockPage` / `MainTabView`）

- **只有主页/课表/校园/我的是 tab 根页面**（`DockRegistry.rootTabIds`）。成绩、电费等功能页依赖导航栏（标题/工具栏/搜索），而 tab 子页面的导航偏好传不到外层导航栏（见上），不能当 tab 根页面；它们在 dock 里是**快捷入口**（用户拍板）：`MainTabView` 的 selection Binding 拦下选中，改为 `navigationDestination(item:)` 推入 `CampusPage.destination(for:)`，与从校园页点进去完全一致（盖住 tab bar、返回回到原 tab）。快捷入口的 tab 内容是 `Color.clear`，录屏逐帧确认推入时原 tab 内容不闪空；唯一的痕迹是液态玻璃选中胶囊作为按压反馈滑到该项、返回后已回到原 tab。被否决的方案：功能页在 tab 内自带一套导航（二级页会被 tab bar 浮在上面）、只允许四个根页面
- 规则：课表、我的固定（`fixedIds`；课表是主页「去导入」的跳转目标，我的承载设置入口）；上限 5 项（iPhone tab bar 超过 5 项会被系统收进「更多」）；新加项插在末尾的「我的」之前；启动停在主页，主页被移出时落到第一个根页面（`initialTab(in:)`）。持久化的 dock 在 `AppConfig` 加载时经 `DockRegistry.sanitized` 归一化（丢已下线 id 与重复项、补回固定项、超限从末尾删非固定项），单测见 `DockTests`
- tab bar 用短名 `dockLabel`（`shortLabel ?? label`，对应 Flutter dockLabel），设置页列表用全名
- 功能图标（`DockItem.icon`，校园页磁贴、tab bar、Dock 设置共用）**轮廓必须互相可辨**（2026-10-17 用户反馈「太相似难以区分」）：旧版校园网设备/无感认证是 `wifi.router` 与其 `.fill`（还同色）、体测/校园跑都是跑步小人、综测/计划完成度都是带勾徽章、第二课堂/校历都是日历，另有四五个 `*.circle` 圆框图标轮廓一样。现在每项一个独立形状（课桌、路线、清单、电脑+手机、Wi-Fi、闪电、柱廊等），不用 `.circle` 包框，不拿同一符号的 outline/fill 区分两项；相邻磁贴不同色。新加项先对照现有 19 个图标挑形状，并看 tab bar 里自动变成 fill 后的样子。第二课堂是用户从候选里选定的 `studentdesk`（字面「课堂」）；被否决：`ticket`（tab bar 里像胶片）、`theatermasks`（「太不契合」）
- 设置页：顶部仿液态玻璃 tab bar 的实时预览（启动 tab 呈选中态）→「已添加 n/5」常驻编辑态（系统拖动手柄）+ 自绘行首移除钮（固定项同列置灰，各分区行首对齐；系统 `onDelete` 的删除控件会让固定行不缩进、列不齐）→ 按校园页分组列出可添加项（行首绿色加号，满 5 项置灰）→「恢复默认」二次确认

## 「我的」页与设置（`Features/Profile/ProfilePage.swift`）

- **没有「设置」中间页**（2026-11-11 用户同意摊平：原先「我的」页只有「设置」「关于」两行、大半屏空着，守护要走 我的 → 设置 → 守护 三层）。现在设置项直接列在「我的」页：账号卡（头像 + 标签行）→ 守护（行尾写连接状态：未连接 / 正在连接 / 已连接 / 无法连接，口径同守护页状态卡）→「外观」（主题色、外观模式、App 图标、课程样式、主页卡片、字体大小）→「通用」（语言、启动页、Dock 设置、校园页、课表翻周动画）→ 关于 → 退出登录 → 清除所有数据（最末，带说明页脚）。不要再加回一层「设置」
- **只有一个选择的设置不单独占一页**：字体大小、语言、外观模式、启动页是行内菜单（`.pickerStyle(.menu)`，同报修页地址那种行）。语言仍用自定义 Binding 在 set 里写存储并弹「需要重启」（理由见 `ui-patterns.md` 里语言页那条）
- **动画设置只剩一个开关**「课表翻周动画」：原先一整页（开关 + 0–1000ms 时长滑块 + 循环预览）是 Flutter 版遗留，只影响课表按钮翻周。时长固定 0.25 秒，系统开了「减弱动态效果」时不带动画（`AppConfig.pageAnimation`）；`page_transition_duration_ms` 这个存储键不再读写
- 用户文档里的入口路径随之是「我的 → 守护」（`docs/guardian-user-guide.md`、通知页的未连接提示）

## 校园页磁贴长按、App 图标快捷操作

- **校园页磁贴长按 = 加入 / 移出 Dock**（2026-11-11，原先只能去 Dock 设置页）：在 Dock 里的给「从 Dock 移除」，不在的给「添加到 Dock」，满 5 项时该项置灰并注明「Dock 已满，先移除一项」。规则与 Dock 设置页同一套（`DockRegistry.insertionIndex`、上限）。**课表网格不加长按菜单**（用户否决过，见 `ui-course.md`），主页卡片也没有加
- **长按 App 图标的快捷操作**（`App/QuickActions.swift`）：课表 / 成绩 / 电费查询 / 第二课堂（`QuickActions.dockIds`，系统最多显示 4 个），点了直达，走小组件深链同一条路由（`AppEnvironment.pendingRoute`）。启动时动态登记（标题用 Dock 项的本地化名称），不写 Info.plist。SwiftUI 的 App 生命周期收不到快捷操作，所以有一个**只做这件事**的 `AppDelegate` + 场景代理：冷启动时从场景连接参数取、App 在后台时由场景代理回调，都只把目标页记到 `QuickActionCenter`，`RootView` 的 `WidgetBridge` 取走。不要往这个 AppDelegate 里加别的职责（通知相关的应用代理是 2026-10-22 有意删掉的，见 `ui-guardian.md`）。验证：模拟器主屏长按图标，冷启动（先 `simctl terminate`）与后台两种都点一次
- 考虑过没做：校园磁贴到功能页的放大转场（根页面导航栏是定制的，转场稳定性风险大）、磁贴上的状态角标（考试、余额主页已有，会重复）

## 个性化设置（2026-11-18，`App/Personalization.swift`、`Features/Profile/PersonalizationPages.swift`）

- 用户要求「所有个性化配置的默认设置为当前的样子，保证加完个性化配置后全默认 UI 看上去和现在是一样的」。**新加任何个性化选项都要守这条**：默认值等于加之前的行为，`AppConfig` 里给默认值、`clearAllUserData`（和所在页的「恢复默认」）里一并重置。验证方法：改动前先截基线（`scripts/home_screenshots.sh` 五个时段 + 课表 / 校园页），改完同样截一遍逐像素比（裁掉状态栏）；主页倒计时、课表进度条随时间变，单独看。2026-11-18 这批改动比对结果：主页四个固定时段、校园页 0 像素差异
- 外观模式（跟随系统 / 浅色 / 深色）：设在**窗口**的 `overrideUserInterfaceStyle` 上（`AppearanceMode.apply`，RootView 的 onAppear 与 onChange），不用 `.preferredColorScheme`——后者从深色改回跟随系统时已弹出的 sheet、系统弹窗不一定跟着变。小组件只跟系统
- 启动页：只能选 Dock 里的根页面，或「上次停留的页面」（`AppConfig.lastRootTab`，切 tab 时写；**不做 @Published**，否则每切一次 tab 全 App 重绘）。规则在 `DockRegistry.launchTab`：选的页不在 Dock / 不是根页面 / 还没有记录时回落 `initialTab`（主页优先）。`MainTabView` 只在**首次** onAppear 定启动页（`didPickLaunchTab`）：二级页返回时根内容会再次 onAppear，不能把用户切回启动页。深链、快捷操作照常覆盖启动页。行内菜单的选中值显示实际会停的页面（默认规则显示为主页）；Dock 设置顶部预览的选中态也跟启动页
- App 图标：5 套备用图标（川大蓝 / 松绿 / 绛紫 = 原图红色系 HSV 色相旋转；墨灰 = 灰阶；深色 = 白底换深色、中性色反转明度），都由 `scripts/generate_app_icon.swift` 生成，各带浅色/深色/着色外观，另有 180px 预览图 `AppIconPreview-*`（App 内读不到图标资产本身）。构建设置 `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES` 见 `build.md`。系统换图标一定弹一次「已更改图标」，没法静默；「清除所有数据」也换回默认图标
- 校园页隐藏功能：磁贴长按菜单加「在校园页隐藏」（排在 Dock 项之后，中间分隔线），在「我的 → 校园页」逐项开关恢复。只影响校园页网格，Dock、深链、快捷操作照常；全部隐藏时校园页写一行提示
- 主页卡片、配色色板、背景图选项分别见 `ui-home.md`、`ui-course.md`

