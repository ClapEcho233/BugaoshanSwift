import Foundation
import Combine
import SwiftUI

/// 手动 DI 容器（对应 lib/injection/injector.dart 的注册顺序）：
/// SharedPreferences → ScuAuth → 子系统认证 → AuthCoordinator → API 服务 → Provider。
/// 显式构造，保持与 Dart 版相同的依赖图与初始化顺序。
@MainActor
final class AppEnvironment: ObservableObject {

    let config: AppConfig
    let authBus: AuthBus
    let database: DatabaseService
    let authLogger: AuthLogger

    // L3 根认证
    let scuAuth: ScuAuth
    // L2 子系统
    let zhjwAuth: SsoRelayAuth
    let wfwAuth: WfwAuth
    let payappAuth: SsoRelayAuth
    let fitnessAuth: SsoRelayAuth
    let ccylAuth: CcylAuth
    let zhhqAuth: ZhhqAuth
    let serviceAuth: SsoRelayAuth
    let newserviceAuth: SsoRelayAuth
    let qeAuth: XscQeAuth
    let authCoordinator: AuthCoordinator
    /// 二课自动签到签退（依赖 ccylAuth；并随 bootstrap 恢复轮询）
    let ccylAutoSign: CcylAutoSignManager
    /// 我的页个人信息标签（图书借阅量/校园卡余额/网费余额；随 fetchUserInfo 刷新）
    let profileLabels = ProfileLabelsStore()
    /// 考表缓存（主页「近期考试」与考表页共用；持久化，登出清空）
    let examSchedule = ExamScheduleStore(onChange: WidgetUpdateService.publishExams)
    /// 成绩 / 计划完成度 / 体测的本地快照（进页面先显示上次的数据；登出清空）
    let pageSnapshots = PageSnapshotCache()
    /// 电费守护（服务端同步 + 低额推送；未开启时全部行为不变）
    let guardian: GuardianManager
    /// 本机抢课（选课页的队列、间隔与日志；App 级，离开选课页照常跑；登出清空）
    let courseGrab: CourseGrabCenter
    /// 跨 tab 跳转：推送点击、小组件、主页「去导入」等要打开的页面（MainTabView 消费后清空）
    @Published var pendingRoute: AppRoute?

    /// 启动错误（构造/恢复失败时降级页展示）
    @Published var startupError: String?
    /// bootstrap 是否已执行（幂等保护：init 触发 + RootView task 兑底不双跑）
    private var didBootstrap = false
    /// init 里起跑的启动序列：页面经 scuSessionReady() 等其中的会话恢复落地
    private var bootstrapTask: Task<Void, Never>?
    /// 进行中的统一认证会话恢复（冷启动、网络失败后按需重试共用；MainActor 上串行即 single-flight）
    private var sessionResumeTask: Task<Void, Never>?
    /// 上次会话恢复结束的时刻：网络失败后按需重试的冷却起点
    private var lastSessionResumeAt: Date?
    private static let sessionRetryCooldown: TimeInterval = 15

    func clearStartupError() {
        startupError = nil
    }

    init() {
        let logger = AuthLogger.shared
        logger.i("App", "boot: AppEnvironment.init")
        let bus = AuthBus()
        let defaults = UserDefaultsStore()
        let secure = KeychainStore()

        let ocr: @Sendable ([UInt8]) async -> String? = { bytes in
            // ddddocr CoreML 优先，旧质心模型回退
            if let r = DdddOcrRecognizer.recognize(imageData: Data(bytes)), !r.isEmpty {
                return r
            }
            guard let model = ScuOcrLite.loadBundledModel() else { return nil }
            var result: String?
            do {
                result = try ScuOcrLite.recognize(imageData: Data(bytes), model: model)
            } catch {
                result = nil
            }
            return result
        }

        let scuAuth = ScuAuth(
            secure: secure,
            defaults: defaults,
            log: logger,
            ocr: ocr,
            bus: bus
        )
        let zhjwAuth = SubsystemAuthFactory.zhjw(scuAuth: scuAuth, bus: bus)
        let wfwAuth = WfwAuth(scuAuth: scuAuth, bus: bus)
        let payappAuth = SubsystemAuthFactory.payapp(scuAuth: scuAuth, wfwAuth: wfwAuth, bus: bus)
        let fitnessAuth = SubsystemAuthFactory.fitness(scuAuth: scuAuth, bus: bus)
        let ccylAuth = CcylAuth(scuAuth: scuAuth, secure: secure, bus: bus)
        let zhhqAuth = ZhhqAuth(scuAuth: scuAuth, secure: secure, bus: bus)
        let serviceAuth = SubsystemAuthFactory.service(scuAuth: scuAuth, bus: bus)
        let newserviceAuth = SubsystemAuthFactory.newservice(scuAuth: scuAuth, bus: bus)
        let qeAuth = XscQeAuth(scuAuth: scuAuth, secure: secure, bus: bus)
        let coordinator = AuthCoordinator(
            modules: [zhjwAuth, wfwAuth, payappAuth, fitnessAuth, ccylAuth, zhhqAuth, serviceAuth, newserviceAuth, qeAuth],
            log: logger
        )

        self.config = AppConfig()
        self.authBus = bus
        self.database = DatabaseService(log: logger)
        self.authLogger = logger
        self.scuAuth = scuAuth
        self.zhjwAuth = zhjwAuth
        self.wfwAuth = wfwAuth
        self.payappAuth = payappAuth
        self.fitnessAuth = fitnessAuth
        self.ccylAuth = ccylAuth
        self.zhhqAuth = zhhqAuth
        self.serviceAuth = serviceAuth
        self.newserviceAuth = newserviceAuth
        self.qeAuth = qeAuth
        self.authCoordinator = coordinator
        // 守护连接用本机保存的同学号统一认证密码免输/续期（未勾选「记住密码」时为 nil，连接页改为手输）
        let guardian = GuardianManager(secure: secure, defaults: UserDefaults.standard) { [scuAuth] studentId in
            guard let saved = await scuAuth.getSavedCredentials(), saved.username == studentId else { return nil }
            return saved.password
        }
        self.guardian = guardian
        self.ccylAutoSign = CcylAutoSignManager(
            api: CcylApiService(auth: ccylAuth),
            defaults: defaults
        )
        // 与 pageSnapshots 同一目录（无状态，另建一个实例免得在 init 里提前读 self）；守护服务器抢课走 guardian
        self.courseGrab = CourseGrabCenter.live(zhjwAuth: zhjwAuth, cache: PageSnapshotCache(), guardian: guardian)

        // 会话过期 → AuthBus 供根视图弹提示
        Task { [weak bus] in
            await scuAuth.setOnSessionExpired { [weak bus] in
                guard let bus else { return }
                await MainActor.run { bus.sessionExpiredTrigger += 1 }
            }
        }

        // 启动序列尽早起跑：与首帧渲染/场景建立重叠执行（DB 打开 + 认证恢复
        // 均为 IO 型等待，不占主线程）；依赖构造顺序不变，仅前移触发时机。
        // RootView.task 仍兑底调用（幂等，见 didBootstrap）。
        // 单测宿主里不起跑：测试不发真实请求，也不该动模拟器里的真实登录态
        if !AppRuntime.isHostingUnitTests {
            bootstrapTask = Task { await self.bootstrap() }
        }
    }

    /// 启动序列（DB 打开 + 认证恢复）；失败降级。幂等：重复调用直接返回。
    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        authLogger.i("App", "boot: bootstrap start")
        do {
            try await database.open()
            authLogger.i("App", "boot: db opened")
            publishWidgetData()
            await scuAuth.restoreFromStorage()
            await ccylAuth.restoreFromStorage()
            await zhhqAuth.restoreFromStorage()
            await qeAuth.restoreFromStorage()
            authLogger.i("App", "boot: auth restored")
            // token 过期/缺失时续期或自动登录（几百毫秒到数秒），页面在此期间显示「正在登录…」。
            // 二课自动签到放在其后：它要用统一认证，提前起跑会与这里的自动登录各登一次
            await resumeScuSession()
            await ccylAutoSign.startIfNeeded()
        } catch {
            didBootstrap = false   // 允许降级页重试
            authBus.isRestoringSession = false
            startupError = String(localized: "启动失败：\(error.localizedDescription)")
            authLogger.e("App", "bootstrap failed: \(error)")
        }
    }

    // MARK: - 统一认证会话恢复与页面登录门

    /// 恢复统一认证会话（single-flight）：已可用直接返回；本机留着 token 时先用它重新 session/save
    /// （不要密码、不走验证码），不行再凭据 + OCR 自动登录（需开启自动登录）。
    /// 期间 authBus.isRestoringSession 为 true，页面显示「正在登录…」而不是「未登录」
    private func resumeScuSession() async {
        if let task = sessionResumeTask {
            await task.value
            return
        }
        let task = Task { await self.performSessionResume() }
        sessionResumeTask = task
        await task.value
        sessionResumeTask = nil
        lastSessionResumeAt = Date()
    }

    private func performSessionResume() async {
        authBus.isRestoringSession = true
        let signedIn = await signInFromStoredSession()
        // ScuAuth 经异步跳转回写 scuState：先按 actor 当前状态同步一次再撤掉「正在登录」，
        // 免得两者之间露出一帧「未登录」
        authBus.scuState = await scuAuth.state
        authBus.isRestoringSession = false
        if signedIn {
            didSignIn()
        }
    }

    private func signInFromStoredSession() async -> Bool {
        if await scuAuth.isReady { return true }
        let autoLoginEnabled = await scuAuth.isAutoLoginEnabled
        if await scuAuth.hasStoredToken {
            guard autoLoginEnabled else {
                return await scuAuth.revalidateStoredToken()
            }
            // 与运行中 TTL 过期同一条续期路径（single-flight）：先用现有 token 重新绑定，失败再凭据自动登录
            Self.warmUpOcr()
            do {
                return try await scuAuth.refresh()
            } catch {
                authLogger.w("App", "session resume: refresh failed: \(error)")
                return false
            }
        }
        // 没有 token → 自动登录重建会话（对应 Dart HomePage._attemptAutoLogin），否则整个 app 未登录
        guard autoLoginEnabled else { return false }
        Self.warmUpOcr()
        do {
            return try await scuAuth.autoLogin()
        } catch {
            authLogger.w("App", "session resume: autoLogin failed: \(error)")
            return false
        }
    }

    /// OCR 模型预热与验证码网络请求并行，模型首次加载不叠加在登录路径上
    private static func warmUpOcr() {
        Task.detached(priority: .utility) { DdddOcrRecognizer.warmUp() }
    }

    /// 统一认证登录成功后（冷启动恢复、自动登录、登录页登录）：预热子系统、拉取用户资料、恢复二课自动签到
    func didSignIn() {
        // 登录到了别的账号（会话过期后在登录页换号，不经登出）：丢弃上一个账号的页面快照
        Task {
            let principal = await self.scuAuth.principal
            self.pageSnapshots.removeSnapshots(notOwnedBy: principal)
            self.courseGrab.accountChanged(to: principal)
        }
        authCoordinator.warmUpAllInBackground()
        Task { await self.fetchUserInfo() }
        Task { await self.ccylAutoSign.startIfNeeded() }
    }

    /// 页面加载前的登录门：等冷启动的会话恢复（续期/自动登录）落地再判断，返回统一认证是否可用。
    /// 2026-11-06 用户反馈：冷启动时 token 过了 1 小时 TTL 要自动登录，这期间进综测，页面当场判
    /// 「未登录」，而且只在 .task 里加载一次，自动登录完成也不刷新；去「我的」页看是已登录，回来才正常。
    /// 上次续期因网络失败（离线、超时、网关 5xx）没成功时按需再试一次（15 秒冷却）
    func scuSessionReady() async -> Bool {
        await bootstrapTask?.value
        if let task = sessionResumeTask {
            await task.value
        }
        if await scuAuth.isReady { return true }
        await retryStalledSessionResume()
        return await scuAuth.isReady
    }

    /// 续期因网络失败没成功时再试（页面需要登录、App 回到前台时调用）。密码被拒、验证码连续识别失败、
    /// 主动登出都不再试：错误密码反复尝试可能触发风控
    func retryStalledSessionResume() async {
        guard sessionResumeTask == nil, startupError == nil, didBootstrap else { return }
        guard !(await scuAuth.isReady), await scuAuth.lastRenewalFailure == .network else { return }
        if let last = lastSessionResumeAt, Date().timeIntervalSince(last) < Self.sessionRetryCooldown {
            return
        }
        authLogger.i("App", "session resume: retrying after network failure")
        await resumeScuSession()
    }

    /// 加载失败是认证类错误时，是否该显示「未登录」：只有统一认证本身不可用才算。
    /// 子系统 SSO 被拒、子站会话重建失败而统一认证仍可用时显示错误、可重试——
    /// 否则页面写「未登录」，「我的」页却是已登录
    func isSignedOut(after error: Error) async -> Bool {
        guard let error = error as? SCUError, error.isUnauthenticated else { return false }
        return !(await scuAuth.isReady)
    }

    /// 把小组件要用、又不在共享数据库里的数据同步到 App Group（升级前的考表缓存、电费房间
    /// 从未镜像过；校历取缓存或内置版本）。之后各数据源变化时自行同步，见 WidgetUpdateService
    private func publishWidgetData() {
        examSchedule.publishCurrent()
        RoomBinding.publishToWidgets(RoomBinding.stored())
        Task.detached(priority: .utility) {
            // 不走 loadCalendar：那会顺带发一次远程更新请求（主页/校历页加载时已有）
            let service = AcademicCalendarService()
            if let calendar = await service.cachedCalendar() ?? AcademicCalendarService.loadBundled() {
                WidgetUpdateService.publishAcademicCalendar(calendar)
            }
        }
    }

    /// 登出：清全部子系统 + UI 缓存；守护连接属于该学号，一并断开（吊销本机凭证）
    func logout() async {
        await guardian.disconnect()
        await authCoordinator.invalidateAll()
        await ccylAuth.logout()
        await qeAuth.invalidateSession()
        await scuAuth.logout()
        profileLabels.clear()
        examSchedule.clear()
        courseGrab.reset()
        pageSnapshots.removeAll()
        QeReportDetailCache.removeAll()
    }

    /// wfw 资料抓取 → AuthBus.realname/username + UserDefaults 缓存（冷启动立即可显示）；
    /// 个人信息标签并行刷新（对应 Dart _attemptFetch 的 Future.wait）
    func fetchUserInfo() async {
        guard await scuAuth.isReady else { return }
        let defaults = UserDefaults.standard
        // 冷启动先回填缓存
        if authBus.realname == nil {
            authBus.realname = defaults.string(forKey: StorageKeys.scuUserRealname)
        }
        let service = WfwApiService(auth: wfwAuth, log: authLogger)
        let owner = await scuAuth.principal
        async let labelsRefresh: Void = profileLabels.refresh(using: service, owner: owner)
        do {
            let profile = try await service.fetchUserProfile()
            authBus.realname = profile.realname.isEmpty ? authBus.realname : profile.realname
            if !profile.number.isEmpty {
                defaults.set(profile.number, forKey: StorageKeys.scuUserNumber)
                if authBus.username == nil {
                    authBus.username = profile.number
                }
            }
            if !profile.realname.isEmpty {
                defaults.set(profile.realname, forKey: StorageKeys.scuUserRealname)
            }
        } catch {
            authLogger.d("App", "fetchUserInfo failed: \(error)")
        }
        await labelsRefresh
    }

    /// 点击单个标签数字（我的页标签行、主页余额卡）：只重拉标签，且只有这一项显示占位
    func refreshProfileLabel(_ name: String) async {
        guard await scuAuth.isReady else { return }
        let service = WfwApiService(auth: wfwAuth, log: authLogger)
        let owner = await scuAuth.principal
        await profileLabels.refresh(name, using: service, owner: owner)
    }
}
