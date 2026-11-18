import Foundation

/// 前端唯一入口：独立账号，不挂 ScuAuth/AuthBus，不参加学校认证预热。
/// 首次调用按需从 Keychain 恢复；不会在 App 启动或测试宿主里自动联网。
actor ZhidaoClient {
    static let sessionStorageKey = "zhidao_session_v1"
    static let deviceStorageKey = "zhidao_device_id_v1"

    private let secure: any SecureStore
    private let api: ZhidaoAPI
    private var session: ZhidaoSession?
    private var restored = false
    private var restoreTask: Task<String?, Never>?
    private var deviceTask: Task<String, Never>?
    private var generation = 0
    private var loginTask: Task<ZhidaoSession, Error>?
    private var loginInput: ZhidaoLoginInput?
    private var loginID: UUID?
    private var persistenceTask: Task<Void, Never>?
    private var submitting: Set<String> = []

    init(secure: any SecureStore = KeychainStore(), api: ZhidaoAPI = ZhidaoAPI()) {
        self.secure = secure
        self.api = api
    }

    /// 仅恢复本机会话，不验证联网有效性；收到明确 HTTP 401 后清除此会话，要求重新登录。
    func restoreSession() async -> ZhidaoSession? {
        if restored { return session }
        let snapshot = generation
        let task: Task<String?, Never>
        if let restoreTask { task = restoreTask }
        else {
            let secure = self.secure
            task = Task { await secure.read(Self.sessionStorageKey) }
            restoreTask = task
        }
        let raw = await task.value
        guard generation == snapshot, !restored else { return session }
        restored = true
        if let raw, let value = try? JSONDecoder().decode(ZhidaoSession.self, from: Data(raw.utf8)),
           !value.userID.isEmpty, !value.uuid.isEmpty, !value.authorization.isEmpty {
            session = value
        }
        return session
    }

    /// 同一输入的并发登录共用一个请求；另一组输入必须等本次结束或先 logout 取消。
    @discardableResult
    func login(_ input: ZhidaoLoginInput) async throws -> ZhidaoSession {
        guard input.isValid else { throw ZhidaoError.invalidInput }
        if let task = loginTask {
            guard loginInput == input else { throw ZhidaoError.busy }
            return try await task.value
        }
        generation += 1
        let snapshot = generation
        let id = UUID()
        restored = true
        session = nil
        loginInput = input
        loginID = id
        let deletion = persist(nil)
        let task = Task {
            await deletion.value
            return try await self.performLogin(input, generation: snapshot)
        }
        loginTask = task
        defer {
            if loginID == id {
                loginTask = nil
                loginInput = nil
                loginID = nil
            }
        }
        return try await task.value
    }

    /// 本地退出，不调用官方设备解绑/远程退出；设备 ID 保留，避免每次登录换设备。
    func logout() async {
        generation += 1
        restored = true
        session = nil
        loginTask?.cancel()
        loginTask = nil
        loginInput = nil
        loginID = nil
        await persist(nil).value
    }

    func courses() async throws -> [ZhidaoCourse] {
        try await withSession { [api] in try await api.courses(session: $0) }
    }

    /// 原生「学习」页的课程（知识图谱课、AI 课等）；不含在学课程（共享课）
    func studyList() async throws -> [ZhidaoStudyCourse] {
        try await withSession { [api] in try await api.studyList(session: $0) }
    }

    /// 学生所在的课程群聊；老师在群里发起的签到按 groupId 查
    func chatGroups() async throws -> [ZhidaoChatGroup] {
        try await withSession { [api] in try await api.chatGroups(session: $0) }
    }

    func groupID(for course: ZhidaoCourse) async throws -> String {
        try await withSession { [api] in try await api.groupID(recruitID: course.recruitID, session: $0) }
    }

    func pendingSignIns(groupID: String) async throws -> [ZhidaoSignIn] {
        try await withSession { [api] in try await api.pendingSignIns(groupID: groupID, session: $0) }
    }

    func signInDetail(checkID: String) async throws -> ZhidaoSignIn {
        try await withSession { [api] in try await api.signInDetail(checkID: checkID, session: $0) }
    }

    func signInHistory(groupID: String) async throws -> ZhidaoSignInHistory {
        try await withSession { [api] in try await api.signInHistory(groupID: groupID, session: $0) }
    }

    /// 解析用户本人扫到的二维码；只读，不提交。票据交给 `submitSignIn(.qrCode)` 时再核对是否属于该签到
    func resolveQRCode(_ content: String) async throws -> ZhidaoQRSignTicket {
        try await withSession { [api] in try await api.resolveQRCode(content, session: $0) }
    }

    /// 提交前重新读详情，核对状态/类型；同一账号下同一签到不允许并发提交。
    /// 手势只透传用户输入；定位只透传现场坐标，不从服务端给出的中心点合成。
    func submitSignIn(checkID: String, evidence: ZhidaoSignInEvidence) async throws -> ZhidaoSignInReceipt {
        try await withSession { [self, api] session in
            try await self.performSignIn(checkID: checkID, evidence: evidence, session: session, api: api)
        }
    }

    private func performSignIn(checkID: String, evidence: ZhidaoSignInEvidence,
                               session: ZhidaoSession, api: ZhidaoAPI) async throws -> ZhidaoSignInReceipt {
        guard self.session == session else { throw ZhidaoError.sessionChanged }
        let snapshot = generation
        let key = "\(snapshot):\(checkID)"
        guard submitting.insert(key).inserted else { throw ZhidaoError.busy }
        defer { submitting.remove(key) }
        let detail = try await api.signInDetail(checkID: checkID, session: session)
        guard generation == snapshot else { throw ZhidaoError.sessionChanged }
        guard detail.id == checkID, detail.canSubmit else { throw ZhidaoError.signInUnavailable }
        if let endsAt = detail.endsAt, let serverTime = detail.serverTime, endsAt <= serverTime {
            throw ZhidaoError.signInUnavailable
        }
        switch evidence {
        case .location where detail.type != 1, .gesture where detail.type != 2, .qrCode where detail.type != 3:
            throw ZhidaoError.signInUnavailable
        case .qrCode(let ticket) where ticket.checkID != checkID:
            throw ZhidaoError.qrCodeMismatch
        default: break
        }
        return try await api.submitSignIn(checkID: checkID, evidence: evidence, session: session)
    }

    private func performLogin(_ input: ZhidaoLoginInput, generation snapshot: Int) async throws -> ZhidaoSession {
        let device = await deviceID()
        try Task.checkCancellation()
        guard generation == snapshot else { throw ZhidaoError.sessionChanged }
        let value = try await api.login(input, deviceID: device)
        try Task.checkCancellation()
        guard generation == snapshot else { throw ZhidaoError.sessionChanged }
        session = value
        await persist(value).value
        guard generation == snapshot else { throw ZhidaoError.sessionChanged }
        return value
    }

    private func deviceID() async -> String {
        if let deviceTask { return await deviceTask.value }
        let secure = self.secure
        let task = Task {
            if let value = await secure.read(Self.deviceStorageKey),
               value.hasPrefix("FDN-"), UUID(uuidString: String(value.dropFirst(4))) != nil {
                return value
            }
            let value = "FDN-" + UUID().uuidString.uppercased()
            await secure.write(Self.deviceStorageKey, value)
            return value
        }
        deviceTask = task
        return await task.value
    }

    private func withSession<Value: Sendable>(
        _ operation: @Sendable (ZhidaoSession) async throws -> Value
    ) async throws -> Value {
        guard let value = await restoreSession() else { throw ZhidaoError.loginRequired }
        guard session == value else { throw ZhidaoError.sessionChanged }
        let snapshot = generation
        do {
            let result = try await operation(value)
            guard generation == snapshot else { throw ZhidaoError.sessionChanged }
            return result
        } catch {
            guard generation == snapshot else { throw ZhidaoError.sessionChanged }
            // 403 是权限/站点拒绝，不推断成密码失效；不自动重登或重放签到。
            if error as? ZhidaoError == .loginRequired {
                generation += 1
                session = nil
                await persist(nil).value
                guard generation == snapshot + 1 else { throw ZhidaoError.sessionChanged }
            }
            throw error
        }
    }

    /// Keychain 写入按发起顺序串行，防止慢登录的写入在 logout 删除之后落盘。
    private func persist(_ value: ZhidaoSession?) -> Task<Void, Never> {
        let previous = persistenceTask
        let secure = self.secure
        let encoded = value.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) }
        let task = Task {
            await previous?.value
            if let encoded { await secure.write(Self.sessionStorageKey, encoded) }
            else { await secure.delete(Self.sessionStorageKey) }
        }
        persistenceTask = task
        return task
    }
}
