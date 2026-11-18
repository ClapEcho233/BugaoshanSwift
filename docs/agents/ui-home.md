# UI 约定：主页

`AGENTS.md` 的分册（用户已拍板，不要推翻；被否决的方案都写在条目里）。改 `Features/Home/` 前先读。

## 主页（`Features/Home/`）

- 主页是默认首个 tab（用户拍板）。2026-10-15 参照用户设计稿重做，**主页不走原生 List，用自绘卡片做仪表盘式布局**（用户拍板：「主页可以不局限于完全的原生 iOS UI，不然怎么做都很丑」——insetGrouped 列表版本迭代了四轮都被评为丑：64pt 大字时刻、悬空主视觉、四行余额、两列/一行数字网格、首行堆叠 + 时间列混排都试过）。其他页面仍按 `ui-patterns.md`「原生化」约定。结构（`HomePage.swift` 页面壳 + `HomeCards.swift` 组件）：
  - `ScrollView` + `VStack`，页面底 `systemGroupedBackground`、卡片 `secondarySystemGroupedBackground` 圆角 24（continuous），水平 16pt；大标题是**日期**（「10月15日 周四」，`.padding(.top, 10)` 与「校园」「我的」页标题同高），副标题「第 N 周 / 未开学 / 放假中」；分区标题 title3 粗体，右侧可带「全部 >」。卡内可点行用 `HomeRowButtonStyle`（按下浅灰底）；ScrollView 里直接 NavigationLink，不再需要 List 那套 `navigationDestination` 绕法
  - **课程卡片**（一张白卡，用户明确要求「正在上课」与「之后」不能拆成两块）：**不铺大色块、不用浓渐变**（主题色渐变色块版被评为「太丑、太 AI」），主题色只做小面积强调。上半是此刻那件事：主题色浅底状态标签「正在上课 / 下一节」+ 右侧灰色倒计时 → **课程自身颜色的竖条** + 课名 title2 粗体（下一节多一行起止时刻）+ 地点 · 教师 → 上课中为主题色细进度条（两端标起止时刻）。下半「之后」**有课时恒常显示**：日历式时间轴（左列起止时刻、课程色竖条、课名 + 地点，两节之间 ≥30 分钟的空档写在后一节上方），没有了也保留并写「今天之后没有课了」（用户要求占位）。**已下课的课不展示；「之后」只有今天的课**（用户否决过末行「明天 13:50 起 · 共 N 节」预告）。最后一节课后：上半「今天的课已上完」（主题色浅底圆形图标），明天有课时下半单独标「明天第一节」一行（不叫「之后」），明天也没课则上半注明「明天也没有课」、无下半；学期外上半为开学倒计时；没有课表时是导入引导。编排逻辑在 `HomeAgenda`（focus + later + tomorrowFirst，有单测）。设备不在东八区时卡片下方提示「时间均为北京时间」
  - 课名/教师展示去噪：`Course.homeDisplayName` 去掉 JwxtParser 拼的「 (01)」课序号（只认空格 + 两位以上数字，手动录入的「大学英语(2)」保留）；`homeDisplayTeacher` 去掉教务标主讲教师的「*」，多位教师（通识课常见五六位）只显示第一位加「等」。只在主页展示层处理，存储不变
  - 近期考试（**有则显示**，最多 3 场，多了标题右侧「全部 N 场」）与校历两条最近事件同一行样式：日历式日期块（上月份、下日期，`HomeDateBadge`；考试三天内橙色、否则主题色，校历按事件类型色同校历页）+ 名称 + 详情 + 尾部倒计时
  - 余额是 **2×2 小卡片**（图标圆底 + ¥ 金额圆体粗体 + 名称；校园卡靛蓝、网费绿、照明橙、空调蓝，后两者与电费页一致）。**点卡片只刷新这一项**（用户要求「点哪个数字刷新哪个」，「我的」页标签行同理）：刷新中金额显示占位条（`.refreshPlaceholder`；下拉刷新时不占位，见 `ui-patterns.md`「列表页骨架」），校园卡/网费走 `AppEnvironment.refreshProfileLabel`（接口一次返回全部标签，`ProfileLabelsStore.focusedNames` 只让被点项显示占位、其余静默更新），电费按类型 `refreshingElectricity`；**电费卡只有右上角箭头进电费页**（用户否决整卡跳转），箭头是叠在刷新按钮上的独立 NavigationLink，余额告警时角标与箭头并排；空调卡的箭头打开时电费页直接展示空调（`BalanceQueryPage(initialType:)`）。校园卡/网费取「我的」页标签（`ProfileLabelsStore`，仅内存，登录后拉取），照明/空调取本地最新电费采样（`getLatestBalanceRecord`）；校园卡/电费 <10 元、网费为 0 金额标红并挂「余额不足 / 已用完」红角标；电费读数超 3 小时在网格下方注明「电费读数更新于 N 小时前」。电费最新读数超 1 小时且已登录时自动实时查询（下拉强制），采样落库走与电费页共用的 `ElectricitySampler`（守护云端新鲜时不落库，所以主页内存读数与库里取较新的）；房间绑定用 `RoomBinding.stored()` 读电费页同键 UserDefaults
  - **每次改主页后必须截五个时段给用户看**（用户要求）：第一节课前 / 某节课上 / 下课时 / 最后一节课上 / 最后一节课后。Debug 构建内置模拟场景 `HomeMockScenario`（`#if DEBUG`，启动参数 `-HomeMockScenario before|during|break|last|after`，固定课表 + 固定时刻 2026-10-15，只在内存替换课表、不写数据库；电费读数新旧仍按真实时间判断）：先 `xcode_RunProject` 装好当前代码，再跑 `scripts/home_screenshots.sh <输出目录>` 自动截 `home-<场景>.png`（结束时恢复正常启动），自查后用 SendUserFile 发给用户。深色模式用 `xcrun simctl ui booted appearance dark/light`
- 余额卡金额与课程卡倒计时在数值变化时逐位滚动（`.numericChange`），点余额卡刷新按结果给成功/失败触感（2026-11-11，口径见 `ui-patterns.md`「交互反馈」）；静态样子没有变化，五个时段的截图与之前一致
- 老用户的 dock 已持久化：`AppConfig.migratedDockIds` 借 `dock_home_migrated` 标记一次性把 `home` 插到最前，之后用户在 Dock 设置里移除主页不会被加回（随后统一过 `DockRegistry.sanitized`，见 `ui-navigation.md`「Dock 自定义」）
- 考表缓存 `ExamScheduleStore`（`AppEnvironment.examSchedule`，UserDefaults `home_exam_cache_v1`）：冷启动即显示，已登录且距上次拉取超 30 分钟才后台刷新（下拉强制）；按账号隔离、登出清空、失败保留旧数据；考表页加载成功也写入它
- 教学周归属用 `ScheduleConfig.teachingWeek(of:)`（见 `architecture.md`「关键移植约束」），保证主页「今天的课」与课表网格、日历导出、小组件同一天
- **主页卡片可隐藏、可排序**（2026-11-18，「我的 → 主页卡片」，`HomeLayoutSettingsPage`）：日期标题与课程卡片固定在最上、不可隐藏；近期考试 / 余额 / 校历三个分区可开关、可拖动排序（`AppConfig.homeSectionOrder` + `hiddenHomeSections`，`HomeSection.sanitizedOrder` 归一化），余额里四项可单独关（`hiddenHomeBalanceKinds`，剩奇数项时沿用两列网格，末张占半宽）。默认顺序与全部显示即原来的样子。余额分区或照明/空调卡片关掉后，主页不再自动查询对应的电费（`HomePage.visibleElectricityTypes`）；校园卡/网费来自「我的」页标签，照常拉取。主页本身仍不加长按菜单
- 「课程样式 → 主页也显示背景图」打开时，课表背景图（同一套不透明度、模糊、裁切位置）铺在主页底色之上，默认关

