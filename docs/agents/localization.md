# 字符串目录与本地化

`AGENTS.md` 的分册：`Localizable.xcstrings` 的维护规则。新增或改动任何界面文案、错误文案前先读。

## 字符串目录（`BugaoshanSwift/Localizable.xcstrings`）

- 源语言 zh-Hans、键为中文原文，另有 en 翻译；编译器（`SWIFT_EMIT_LOC_STRINGS`）只提取「字面量直接处于本地化位置」的键，每个 stale 条目在 Xcode 里算一个 warning
- **stale ≠ 没用**：运行时 `LocalizedStringKey(变量)` / `NSLocalizedString(变量)` 查的键编译器看不到，会被标 stale，删掉则英文界面回退中文。这类键必须标 `"extractionState" : "manual"`（Xcode 不会把 manual 标 stale）。当前动态键来源：`DockRegistry.all` 标签、tab bar 短名 `shortLabel`（完成度/教室/校园网/无感/电费/报修/志愿）与 `campusSections` 分组名（AppConfig）、Dock 设置页「页面」分组名、星期列头「一…日」（CourseGrid / 校历）、`QeFiveEduType.label` 及其拼接键「X成绩」（`QeReportPages.swift` 维度分段/报告页）、`serviceAppCatalog` 的 title/desc、主题色 `presets` 名；新增这类数据源时要在目录里手动登记并标 manual
- 其余 stale 条目（源码已不再引用，或只以普通 `String` 赋值、经 `Text(String)` verbatim 展示）直接删除。判定依据用编译器产物而非 grep：DerivedData 里 `BugaoshanSwift.build/Objects-normal/arm64/*.stringsdata` 的 `key` 集合即实际提取集合（**stringsdata 是 JSON，直接解析**，别按二进制描；Intermediates 会残留已删文件/旧版源码的 stringsdata，把真 stale 误判为「仍被引用」——它只能证明「有引用」，判定「不再引用」需再过一道源码 grep/IDE 索引复核）
- **查漏翻按「每一处字面量」查，不按键查**：目录里有某个键，只说明某处在本地化位置用了它，同一句文案在别处赋给 `String` 变量（toast、`errorMessage`、`?? "兜底"`、`statusText` 等）照样 verbatim（2026-10-20 查出 60 多处，如综测「报名成功」）。stringsdata 每条记录带 `location.startingLine/startingColumn`（列号 1 起算、按 **UTF-8 字节**计，同行前面有中文时与字符列不同），拿源码里每个中文字面量的（行, 字节列）去比，对不上的就是没被提取的。剩下的逐条甄别：与服务端值比较/当请求参数、解析用的分隔符、服务端表单 schema、日历/ICS 导出内容、日志保持原样；`TextFunnelLocalizationTests` 只管 `Text(…)` 形态，拦不住这类 String 赋值漏斗。另外，动态值拼进 String 再 verbatim 显示（如 `parts.append(type.label)`）字面量审计也查不到，要用 `String(localized: String.LocalizationValue(x))`
- **错误文案在抛出处本地化**：`SCUError`/`CcylError`/`GuardianError` 等错误的消息、`errorDescription`、服务层 `fallback:` 兜底一律写 `String(localized:)`（2026-10-20 已覆盖 Core/ 与各 `*ApiService`，UI 直接展示 `localizedDescription`）；zhhq、session/save、xkxx 等协议标识原样留在键里、译文照抄。服务端返回的 msg 不翻译。解析占位值（考表的「未知」「无」等）会进考表缓存、镜像给小组件，还被拿来比较（`IcsBuilder` 的 `tip != "无"`），不能在解析层本地化，要做只能在展示层映射。`GuardianTests`（`transportHint`）与 `CookieClientTests`（重定向上限）断言的是这些文案的中文子串，测试要在 zh-Hans 模拟器上跑
- **`String(localized:)` 不得嵌套在字符串插值里**（如 `Text(verbatim: "\(…String(localized: "到期时间")…)")`）：编译器提取正常（stringsdata 有记录、构建不报 stale），但 Xcode 目录的实时引用索引解析不到，会误报 “References to this key could not be found”。要先提成局部变量/计算属性再拼接
- 目录编辑器还有一类校验 warning **不进构建日志**，只在打开 xcstrings / Issue Navigator 里显形：某语言值被自动规范化为位置说明符（`%1$@ · %2$lld`）后，同键其他语言也必须用位置说明符，否则报 “Missing position specifier”。零 warning 交付前建议在 Xcode 里打开一次目录目视确认
- 手改 xcstrings 要保持 Xcode 格式（2 空格缩进、`" : "` 分隔、空对象写成 `{` 空行 `}`、文件末尾无换行），否则 Xcode 下次保存会整文件重排
- **同一句中文、英文要分开时用独立键 + `defaultValue`**（2026-12-15 选课首次用到）：「选课」既是页面标题 / Dock 标签 / 通知分区名（Course Selection），又是搜索页的动作按钮（Enroll）。按钮改用 `LocalizedStringResource("course_select.action", defaultValue: "选课")`，目录里该键的 zh-Hans 值是「选课」、en 是「Enroll」；不要为了区分去改中文文案。只在确实冲突时这样做，其余照旧以中文原文为键
