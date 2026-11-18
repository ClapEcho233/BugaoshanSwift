# UI 约定：通用写法与 SwiftUI / iOS 27 实测坑

`AGENTS.md` 的分册（用户已拍板，不要推翻；被否决的方案都写在条目里）。写任何列表页、表单页、图表或 sheet 前先读：原生化的尺度、列表页骨架（顶栏、下拉刷新、状态覆盖层）、系统控件的实测坑。

## 原生化 ≠ 全部塞进列表

用户要原生控件、符合 HIG，但信息密度与扫读效率优先。被否决过：成绩统计改成 LabeledContent 逐行、签到/签退拆两行按钮、校历换系统 UICalendarView、同一分区叠两个分段控件。

- 多个并列数字 → Grid/HStack 大数字 + caption 标签（与「我的」页统计行同一视觉语言）
- 成对操作 → 同一行并排按钮；主操作 → 底部 `.safeAreaBar(edge: .bottom)` 通栏玻璃按钮
- 撤销型操作（如取消报名）不占底部通栏：2026-10-17 用户反馈二课活动详情的红色「取消报名」通栏紧贴签到/签退按钮、容易误触。现为已报名时底栏不显示、标题旁「已报名」徽标，列表末尾单独分区一行红字「取消报名」+ 从该行弹出的二次确认；活动已结束（按 endTime）不再提供取消（同综测活动详情）。签到/签退区为两列：状态（图标圆底 + 「已签到 HH:mm / 未签到」）在上、浅色 `.bordered` 胶囊按钮在下，不再用实心绿/橙按钮 + 单独「状态」行
- 分段控件/筛选条 → 顶部 safeAreaBar，不放 `ToolbarItem(.principal)`；年份/学期切换 → `toolbarTitleMenu`
- 次要维度收进分区标题行的 `.pickerStyle(.menu)`；自定义日期范围用系统「开始/结束」两行 DatePicker，不要并排大号日期胶囊
- **电费页照明/空调不用菜单切换**（2026-10-22 用户反馈标题行菜单「展开选择有点繁琐」，且从主页空调卡等入口进来默认总是照明）：顶部两张余额卡兼作类型切换——白卡直接放在页面底上（同主页余额卡：图标圆底 + 类型名、¥ 圆体大数字、单价，`listRowBackground(.clear)`），选中只做小面积强调：图标圆底实心白字、类型名着色，未选中为浅色圆底、灰字（**被否决**：分区白底里再套两张卡、选中卡铺类型色浅底 + 描边——「这个大框太丑了」）；点未选中的只切换（没有读数时顺带重试），点已选中的重新查询；下方分区标题随之为「照明余额趋势 / 空调余额趋势」，趋势线用类型色（照明橙、空调蓝）。入口带类型：主页空调卡箭头、深链 `?type=2`（中尺寸电费小组件的空调列、锁屏圆形显示空调时）直接展示空调，不带类型的入口（校园页、dock、守护页）默认照明。不要再在趋势分区里加类型分段控件（与时间范围叠成两个分段控件，被否决过）
- **电费页进页不切整页加载态**（2026-10-26 用户反馈进页先出「模板页」、再白底「查询中…」、再完整界面，加载快时闪两下）：旧版余额卡先显示「—」（在等守护同步，查询还没开始），查询一开始整页换成白底 `ProgressView`，读数回来再换回列表。现在页面结构从推入起固定：趋势图与采样记录首帧即有本地历史（同步读，见 `ui-navigation.md`「导航栏按钮在推入/返回转场中保持稳定」），余额卡没有读数时显示与读数同形的占位条（数字 + 单价行，`.redacted`），读数回来淡入、卡片不变高，失败才换「查询失败」。不要加回整页加载态
- 趋势折线图纵轴贴合数据（不从 0 起），只留水平网格
- 图表切换时间范围/类型时，坐标域与数据必须同一帧更新：历史一次读全、内存按范围筛选（见 `BalanceQueryPage` / `BalanceTrendMath.records`）。按范围 `onChange` 异步重读库会先按新坐标域画旧数据、回读后再跳一次（电费趋势图曾因此「抽搐」）；空态占位与图表同高、统计行常驻，避免分区高度随范围跳动
- 电费趋势图画所选范围内**全部采样**，不做日聚合（用户拍板；Flutter 版「每日取最后一条」已废弃——接入守护后每小时一条采样，日聚合会丢掉日内用电与充值时刻）。但折线顶点要先过 `BalanceTrendMath.plotPoints` 压掉余额未变的平台中段：学校按整度电分批扣费，用电少时几天才扣一次，逐点连线会画成「长平台 + 一小时内垂直断崖」（用户反馈过）；压缩后下跌从平台起点斜连到扣费点，充值保留平台终点、跳变仍在真实时刻，每次采样都有变化时原样保留。拖动读数也吸附这些顶点（选中圆点落在线上），采样记录列表与期间用量仍用全量采样。量级数千点，必须用矢量化 `LinePlot`/`AreaPlot`，不要回退成 `ForEach` 逐点 Mark（拖动读数会卡）；`AreaPlot` 只有 keyPath 投影、没法传常量下界，所以面积从 0 起、靠 `chartPlotStyle { $0.clipped() }` 裁掉纵轴下界以下部分，渐变用 `.alignsMarkStylesWithPlotArea()` 对齐绘图区；拖动读数用 `BalanceTrendMath.nearest` 二分查找。「期间用量/电费」= 相邻采样降幅累加（`BalanceTrendMath.consumption`，充值区间不计），不用首尾差值——后者遇到期间充值只能显示「—」；余额不变时显示 0，不足 2 条采样才显示「—」
- 并排的余额/统计大数字可点击单独刷新（同「我的」页标签行；电费页两张余额卡兼作类型切换，点已选中的才刷新，见上条）：`.buttonStyle(.plain)` 让同一行多个按钮各自响应，刷新中数字 `.refreshPlaceholder(…)` 占位（下拉刷新时不占位），失败保留旧值并提示

## 交互反馈：触感与数字过渡（`App/InteractionFeedback.swift`）

2026-11-11 用户同意加（此前全 App 没有任何触感反馈，数字都是直接跳变）。口径只有下面这些，新页面照此接，**不要自己挑强度、不要再加第三类触感**：

- **选中项变了 → `.selectionFeedback(trigger:)`**（一下轻触感）：分段控件（成绩、二课状态、综测、教室校区、报修、电费时间范围）、电费页两张余额卡切类型、Dock 增删与拖动、课表翻到相邻一周。课表只认相邻一页（`abs(new - old) == 1`）：选周次、回到本周、切课表、冷启动落到本周这类跳转不给
- **一次提交有了结果 → `Haptics.success()` / `Haptics.failure()`**（或 `Haptics.outcome(_:)`）：二课报名/取消/预约/签到签退/绑定、综测报名/取消/签到提交、报修提交、办事大厅提交、无感认证添加/取消、校园网设备下线、电费绑定房间、课程与课表设置保存、统一认证登录、守护连接、Bark 保存、通知开关保存失败、校园跑开始/取消/保存配置。写在拿到结果的那一行旁边，可以从任意隔离域调用
- **点数字单独刷新**（主页余额卡、「我的」标签行、电费页点已选中的卡）也按结果给成功/失败；但这次点按并入了已在途的请求时还没有结果，不给（看 store 是否仍在加载；`HomeModel.refreshElectricity` 返回 `Bool?`，nil = 没发起）
- **不加**：下拉刷新（系统刷新控件自带）、纯跳转的点按、开关与菜单（系统自带）
- **数字变化用 `.numericChange(value)`** 逐位滚动：主页余额卡金额、主页课程卡倒计时（`countsDown: true`）、「我的」标签行、电费页余额大数字；二课成绩单原本就有。只给「同一个位置上数值会变」的数字加，静态列表里的数字不加。系统开了「减弱动态效果」时不滚动（修饰符里已处理）

## 列表页骨架（`App/ListPageSupport.swift`）

- **顶部控件栏用 `.pinnedTopBar { … }`**（原生 safeAreaBar，内容滚入呈系统毛玻璃——用户明确要这个效果），**下拉刷新用 `.listRefreshable` 代替 `.refreshable`**。原因：iOS 27 下 List 默认登记为导航栏内容滚动视图，刷新控件由导航栏托管，转圈压在控件上、下拉把控件一起推下、刷新后列表永久上移。被否决的替代：控件放 List 首行（会随下拉被拉下来）、VStack 把控件放列表外（没有毛玻璃）、`ToolbarItem(.subtitle)`（标题被挤小）
- **页面一律不直接用 `.refreshable`**：列表页 `.listRefreshable`，其余（主页 ScrollView、tab 根页面、Form 页）`.pageRefreshable`（单测 `PullToRefreshUsageTests` R1 拦截）。2026-10-22 用户反馈「长时间加载时内容下拉后已弹回、转圈还没消失、和内容重叠」+ 背景闪烁：实测系统 refreshable 的任务会被页面重绘**取消**（刷新一开始改 isLoading、读库回写、占位条……主页下拉 60ms 即被取消），网络请求随之以「已取消」失败、刷新控件提前收起，内容弹回时转圈还在淡出；数据其实没刷新（「我的」页常驻「刷新失败，展示的是缓存数据」即由此而来），占位条/错误态一闪而过。两个修饰符把动作放进非结构化 Task 并 await 其 value（取消不传给非结构化 Task），刷新控件转到数据真正回来。复现方法：临时在 `CookieClient.send` / `URLSessionTransport.request` 开头加 `Task.sleep` 模拟慢网，`simctl io recordVideo` 录屏逐帧看；只在刷新闭包开头 sleep 复现不出来（取消发生在动作改状态之后）
- **下拉刷新期间不出现第二个转圈、不把内容换掉**：刷新修饰符注入 `isPullRefreshing`，`ListStateOverlay` 据此隐去加载态（覆盖层须挂在刷新修饰符**之前**/内侧，否则读不到，R2 拦截），自绘覆盖层用 `PullRefreshReader { pulling in … }` 包一层，数字占位用 `.refreshPlaceholder(_:)` 代替 `.redacted`（点数字单独刷新、首次加载照常占位）。刷新不先清空旧数据（体测曾先清空成绩，整页闪成「查询中…」叠在刷新控件下），刷新失败也保留旧数据（成绩页曾整页换成错误页）；不要把 List 放在 `Group` 分支里随加载态整体替换（校园网设备页曾切到白底加载页，刷新控件随之消失）；工具栏按钮的转圈只表示提交，不复用加载态（报修页「提交」曾在下拉刷新时也变成转圈）
- 加载/错误/空态：单一稳定 List + `.overlay { ListStateOverlay(…) }`，不要在 Group 里切换整个视图（会重建导航栏，按钮/分段动画被截断）
- iOS 27 空 List 不画 insetGrouped 灰底：状态覆盖层自带 `.stateOverlayBackground()`，且只能挂在「确实在显示」的分支上——对可空内容整体加 frame/background 会渲染整页底色、盖住列表
- **所有非列表状态（加载/失败/空态/未登录）都要铺分组底色**（2026-10-26 用户反馈体测等页「刚开始加载时纯白然后加载实际页面，加载快时不适的闪烁」）：空 List 画的是**白底**而不是透明——在 List 背后垫 `.background(systemGroupedBackground)` 透不出来（实测），所以底色只能放在覆盖层/分支视图上。漏铺时推入转场整页白、数据回来才变灰，加载越快越像闪屏。2026-10-26 修过：体测、考表（自绘覆盖层漏了底色）、第二课堂（绑定检查 `ccylBound == nil` 的白底转圈，转场中 await 约 0.25 秒；现为与活动 tab 同样的灰底「加载中…」）、报修工单详情 / 办事大厅表单 / 我的申请（Group 切换的白底加载页）。担心带底色的覆盖层挡住下拉不必：空 List 本来就拉不动（透明覆盖层下实测同样无反应）
- **首帧就是加载态**：`isLoading` 初值为 false、`.task` 里才置 true 的页面，推入的头几帧会先显示空态/失败态（`.task` 先 await 登录态或别的请求时更长），再跳成加载中。初值写 true，或按「尚未加载完且没出错」判加载中（体测 `isScoreLoading`、校园网设备、报修工单详情、我的申请）。办事大厅表单页曾把「没在加载且没有表单」当失败：`.task` 先 await 地区列表才开始加载表单，推入后先闪「表单加载失败」，现在只在 `loadSchema` 确实失败后显示
- 排查方法：深链 `bugaoshan://open/<Dock id>` 推入（先 `open/campus` 收起）+ `simctl io recordVideo`，ffmpeg 按 `-fps_mode passthrough` 拆帧（录屏是变帧率，只在画面变化时出帧），逐帧取右缘竖条均色分类白 (≥250) / 分组灰 (≈239,239,243)；推入中右缘是新页面中段，有行时会扫到白色卡片，所以只看持续的白底段。志愿四川是网页加载，白底属正常；校历本身就是白底设计
- 分段切换两个不同视图时外层用 `ZStack` 而非 `Group`（Group 会把 safeAreaBar 分发到各分支，分段控件随分支重建、动画被截断）；更好的做法是共用一个 Form/List 按 tab 换分区，各 tab 状态由页面持有的 ObservableObject 保存（参考宿舍报修页）
- **详情页里的操作改了列表上显示的状态，返回时列表要已经是新的**（2026-11-15 用户反馈综测「报名活动后直接返回上一页的活动列表上还是显示未报名，需要刷新一下才显示」）。做法分两种：
  - **只改行的状态**（报名徽标、截止时间、签到要求）→ 详情页回调上一页、**就地改那一行**，不重拉（重拉回到第 1 页，已翻的页和滚动位置都丢）。综测：`QeActivityDetailPage.onSignUpChange` 在进页加载、报名/取消成功、刷新后都报当前报名状态，列表据此改 `signStatus`（详情比列表新，别处报的名也顺带对上）。二课系列详情的「已报名」徽标同理，读 `CcylStore.signedUpActivityIds`（列表 + 未同步的本地变化），只换徽标不增删行
  - **行要增删**（二课「已报名」列表、综测学年五育页、综测首页的五育统计）→ 详情页还开着时**不动列表**，等列表页再次出现时再改：`NavigationLink(destination:)` 所在的行被移走时，它推出的详情页会被一起弹回。二课由 `CcylStore.noteSignUpChange` 记下，「已报名」tab 的 `.task` 里 `syncMineIfChanged`（先移走取消的、再静默重拉；按变化计数判断，拉取途中又有变化不算同步完）；综测首页记 `participationChanged`，回到首页时静默重拉已参与列表；学年页 `onAppear` 移走已取消的行
  - `.task` 在切到该 tab、从推入页返回时都会重跑（2026-11-15 模拟器实测：二课 TabView 里的「已报名」tab、普通导航栈里的综测首页都是），推入下一页时不跑。没验证：交互式右滑返回途中取消时 `.task` 是否已触发（若已触发，列表删行会让详情页被弹回）

## 页面本地快照（`Core/Storage/PageSnapshotCache.swift`）

2026-11-09 用户要求给成绩、计划完成度、体测加本地缓存（此前持久化缓存只有考表和校历，这些页每次进都要等网络）。做法统一，新页面要缓存时照此接：

- 一类数据一个 JSON 文件（Application Support/PageSnapshots/，不进备份），内容是页面的模型（`Codable`）加所属账号与拉取时刻。模型字段变了解不出来就当没有快照。数据量小（几十到几百 KB）才用它；课表、电费采样这类要给小组件用的仍走共享 SQLite
- **首帧就要有内容**：页面在 `.onAppear` 里同步读快照（不放 `init`、不 `await`，理由见 `ui-navigation.md`「导航栏按钮在推入/返回转场中保持稳定」），读到就把「已加载」状态一并置好，不先闪一次加载态。冷启动深链直达三个页面录屏逐帧看过，页面出现的第一帧就有数据
- 然后在 `.task` 里按新旧决定是否后台刷新：有快照时刷新是静默的（不出加载态、不出错误页），成功后写回快照。阈值按接口定——成绩 1 分钟（进页面基本都会核对一次，来回进出不重复请求），计划完成度与体测 30 分钟（教务对计划完成度限流，体测成绩很少变）；下拉刷新不受限
- **会话不可用时保留快照**：`scuSessionReady()` 为 false、或认证类错误且 `isSignedOut` 时，有数据就继续显示，没有才写「未登录」（`needsLogin = !hasData`）。离线、自动登录没成功时因此还能看到上次的数据；`.onScuSignIn` 在显示旧数据时也要重新加载
- **按账号隔离**：登出清空（`AppEnvironment.logout`）；登录到别的账号时丢弃不属于它的快照（`didSignIn`）；读快照时传当前已知的账号（`authBus.username`，可能还没恢复出来）挡掉别人的；刷新前再用 `scuAuth.principal` 核对一次，不一致先清掉界面上的数据
- 后台刷新不要打断用户正在看的东西：不把分段/方案选择重置回第一个（越界才重置），展开状态保留
- 列表末尾用 `SnapshotTimeSection(fetchedAt:isOutdated:)` 注明「更新于 HH:mm」（今天只写时刻，其他日子带日期，北京时间）；这次进页面没能刷新时写「更新于 … · 未能刷新，显示的是上次的数据」。它是只有 footer 的空分区，放在最后一个分区之后；列表为空（被覆盖层盖住）时不放

## SwiftUI / iOS 27 实测坑

- List 行内复合布局里不要用 `Label`（放进 HStack 或 LabeledContent 值位会吞标题、行高暴涨、图标被放大成行图标尺寸）：手排 `Image + Text`，参考 `CcylPages.swift` 的 `CcylInfoRow`；小状态点用 `Circle().frame(width: 8, height: 8)`。整行就是一个 Label 时照常用
- `confirmationDialog` 在 iOS 26+ 是从来源视图弹出的气泡：挂在触发它的按钮上，挂页面根部会指向顶部卡片，或从页底弹出、压住 tab bar（「我的」页退出登录踩过，2026-10-23 连同设置页清除数据、报修撤回、校园网设备下线、无感认证取消一并改到按钮上）。列表里每行一个按钮时，对话框挂在该行按钮上，`isPresented` 用 `Binding(get: { pending?.id == item.id }, set: …)`，或把确认状态下放到行视图里
- List 增删行后，变动处与上一行之间可能漏出一条 1px 页面底色（看着像残留的通栏分隔线，滚动也不消失；重新进页面就没了）：是亚像素取整问题，那一格比应有位置少了一个像素。与动画、编辑态、ForEach 身份、分区 `.id` 都无关（逐一实测排除过）。Dock 设置页让预览、分区页眉与行内容的高度向上取整到整点后消失（`.integralHeight()`，定义在 `App/ListPageSupport.swift`）；分区起点此后仍是 280.667pt，所以起作用的多半是行内容取整。不增删行也会出现：二课详情页「报名时间」的值折成两行后，下一行上方常驻一条通栏线（2026-10-22），`CcylInfoRow` 自带 `.integralHeight()` 后消失。验证方法：`xcrun simctl io booted screenshot` 后逐像素扫分区内是否有整行底色（是 `(242,242,247)` 页面底色就是这个问题，分隔线色是 `(232,232,232)` 且内缩）
- `List(selection:)` 绑 `ObservableObject` 属性的投影（`$store.selectedIds`）时，勾选只改列表自己的显示、不回写 store（二课成绩单底栏计数一直是 0）：改用显式 `Binding(get:set:)`
- 切换选择模式的动画坑（二课成绩单 2026-10-23 逐帧实测）：① 系统编辑态（`editMode` + `List(selection:)`）让行首勾选圈滑入、行变窄，多行标题当场重新折行、跳一下——要稳就别改行宽，在行尾固定宽度的一栏里叠放两种内容只换透明度；② 选择时插入/移除 `safeAreaBar` 会改底部安全区，tab bar 下的滚动边缘模糊在动画结束后才跳到新位置，整条模糊带一闪、底部几行跟着跳，临时操作栏改用 `.overlay(alignment: .bottom)`（不要 `.move(edge: .bottom)` 转场：玻璃按钮滑过 tab bar 的玻璃会糊成一团，用缩放 + 淡入）；③ 给操作栏让滚动余量不能用 `contentMargins`/inset：滚动视图不给 inset 变化做动画，滚到底时退出选择内容会瞬间回弹，改为列表末尾一个只在选择时存在的透明占位行（行的增删列表会带动画）；④ 导航栏按钮标签是纯 `Text` 时换字（选择/完成）走 UIKit 的标题替换，胶囊里的字整个淡出再淡入，改为两段 Text 叠放只换透明度。点按时字变淡几帧是系统玻璃按钮的按下高亮，不是 bug
- **iOS 27.0 模拟器上所有「两侧留边的浮动 sheet」出现时会从左往右漂**（2026-10-23 用户反馈二课「导出到邮箱」弹窗「从偏左一点的地方开始往上的时候向右到达居中位置」，录屏 60fps 逐帧量 sheet 左右边缘）：起始帧宽度已是最终宽度、x≈1pt（应为 8pt 左右的两侧留边），约 0.2 秒内随上升滑回居中。App 里所有 medium/height 检测点的 sheet 都这样（课程详情、校历导出等），**纯 UIKit**（`UIViewController` + `sheetPresentationController.detents = [.medium()]`，不经 SwiftUI）也一样，所以是系统转场，不是页面代码。实测无效：sheet 挂到 TabView 外层、`.presentationPlacement(.center)`（iOS 27 新 API）、`.height()` 检测点、`.formSheet`、`prefersPageSizing = false`、`widthFollowsPreferredContentSizeWhenEdgeAttached`；`preferredTransition = .zoom` 会无视检测点变成全高 sheet。铺满宽度的 large sheet 是笔直上升的、不漂。真机 27.1 上是否同样未验证。用户在意这段漂移的地方改用 large sheet 并补足内容（二课导出到邮箱），当时另一个方案是带输入框的 alert（居中弹出、不漂），用户选了全宽弹窗
- **推入的页面要「进页就滚到某一行」，只在 onAppear 里 `scrollTo` 一次不行**（2026-11-11 校历页实测，三种写法都停在顶端）：推入时滚动视图的容器高度和顶部内缩（导航栏、`safeAreaBar`）分几步才到位（实测 容器 848→698、顶部内缩 0→26→142），每变一次系统都把内容贴回顶端。内容 onAppear 里 `ScrollViewReader.scrollTo`、`ScrollPosition(id:anchor:)` 给初值、等内容高度有值再 `scrollTo` 都会被后面的变化冲掉。做法：`onScrollGeometryChange` 监听 `[内容高度, 容器高度, 顶部内缩]`，每次变化后重新 `scrollTo`，用 `onScrollPhaseChange` 记下用户开始手动滚动后就不再拉回（见 `AcademicCalendarPage`）。这几步都发生在首帧上屏之前，录屏拆帧确认推入转场的第一帧就在目标位置、没有跳动
- 列表行要在箭头左边写一段状态（「我的 → 守护 … 未连接 ›」）：`NavigationLink` 的 label 用 `LabeledContent { 状态 } label: { Label(…) }`。`.badge(Text)` 在 iOS 27 上被排到箭头**右边**（实测）
- `contextMenu` 里要说明某项为什么不可用：`Button {} label: { Label("添加到 Dock", …); Text("Dock 已满，先移除一项") }.disabled(true)`，第二个 Text 显示成副标题。把原因写进标题会折成两行（菜单定宽）
- 与系统灰底控件（如 compact DatePicker）并排的 `.bordered` 按钮不要 `.tint(.primary)`：tint 会把底色染成 primary 低透明度填充、深一档；要黑字就用 `.foregroundStyle(.primary)`
- `ShapeStyle` 没有 `.accent` 成员，用 `Color.accentColor`；tab bar 收起用 `.tabBarMinimizeBehavior`
- 修饰符挂在空视图上不占位：`if let x { Text(x) }` 再 `.frame(width: 34)`，x 为 nil 时整列消失，网格里那一行整体左移。定宽列先垫 `Color.clear.frame(width: w, height: 0)` 再叠内容（校历 `GridColumns.column`）
- `safeAreaBar` 这类按内容定高的顶栏里不要放裸 `Color.clear` 占位：它纵向可伸展，会把顶栏撑满整屏、内容全被压到屏幕底（校历星期表头踩过）
- 判断 App 是否钉选语言要读 App 偏好域（`persistentDomain(forName: bundleId)?["AppleLanguages"]`，见 `AppLanguageOverride`）：`UserDefaults.standard.stringArray(forKey: "AppleLanguages")` 是合并查找，未覆盖时会落到全局域的系统语言列表（如 `zh-Hans-US`），把「跟随系统」误判成钉选；系统每-App 语言设置写的是带地区标识，回显前要归一到 Picker tag。语言页曾因此 + onChange 把 onAppear 的初始化赋值当成用户选择，一进页面就写覆盖并弹「需要重启」——会写存储的 Picker 用自定义 Binding 在 set 里处理，不用 onChange
- **一次性定位不要在授权「未决定」时就调 `requestLocation()`**（2026-11-16 模拟器实测）：系统弹权限框的同时这次请求立刻以 kCLErrorDenied（错误 1）失败，用户随后点「允许」也晚了，首次位置签到必失败。`QeLocationFetcher`（综测、知到共用）现在未决定时只 `requestWhenInUseAuthorization()`，在授权回调里再开始定位，10 秒超时从真正开始定位时算；kCLErrorLocationUnknown（错误 0，室内没信号或模拟器没设位置）给「暂时获取不到位置」，不再把系统英文错误码丢给用户
- **Vision 的条码识别（`DetectBarcodesRequest`）在 27.0 模拟器上直接报 `operationFailed("Failed to create barcode detector.")`**（2026-11-16 单测实测），真机正常；从图片认二维码要退回 CoreImage `CIDetector(ofType: CIDetectorTypeQRCode)`（见 `ZhidaoQRDecoder`），否则模拟器上的单测和截图识别永远是 nil。VisionKit `DataScannerViewController.isSupported` 在模拟器上为 false，扫码页要有无相机时的退路
- **`AsyncImage` + `scaledToFill` 做定尺寸封面，裁切要套在占位视图上**：直接 `AsyncImage{…scaledToFill()}.clipShape(…)` 再由外层 `.frame(w,h)` 定尺寸时，AsyncImage 自身的尺寸是图片填充后的尺寸，竖图会撑高行、宽图溢出格子（知到课程封面 2026-11-16 真实数据实测；只有占位图时看不出来）。写成 `Color.clear.overlay { AsyncImage… }.clipShape(…)`，由 `Color.clear` 吃下外层给的格子（见 `ZhidaoCourseCover`）
- WKWebView 不是 KVC 合规的：绝不能 `setValue(_:forKey:)` 自造属性（通知页曾因此必崩）；`estimatedProgress` 用 `NSKeyValueObservation` 回调直接更新 `@State`
- **选文件不用 SwiftUI `.fileImporter`，用 `.documentPicker(isPresented:contentTypes:onPick:)`**（`App/DocumentPicker.swift`，UIKit `UIDocumentPickerViewController` + `asCopy: true`，回调拿到临时副本、返回后即删）。2026-10-18 用户反馈真机上校园跑导入路线时 .gpx/.kml 高亮却点不中；同一 `.fileImporter` 在 27.0 模拟器「我的 iPhone」里能选，未能本机复现，开发者论坛有同款「只有真 iPhone 点了无反应、回调不触发，换 UIKit 选择器即好」的报告，所以综测附件也一并换掉。另外 iOS 没有系统声明的 GPX/KML 类型，`UTType(filenameExtension:)` 得到的是 `dyn.…` 动态类型（选择器里显示「?」图标），iCloud 云盘等来源对动态类型不可靠：`Info.plist` 以 `UTImportedTypeDeclarations` 补了 `com.topografix.gpx` / `com.google.earth.kml`（其他 GPX 类 App 通用的标识），代码再并上扩展名实际解析到的类型（别的 App 以其他标识抢先声明扩展名时文件按它的类型标记）。新增需要的文件类型照此登记；改动这条链路要真机验证
