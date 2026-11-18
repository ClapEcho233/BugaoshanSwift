import SwiftUI
import Combine

// MARK: - 知到：登录门 + 在学课程
//
// 知到是独立账号（`AppEnvironment.zhidao`，不挂统一认证、不用 ScuSessionGate）。页面模式同其他列表页：
// 登录门 → 加载 → 错误重试 → 数据，下拉刷新失败保留旧数据。协议与边界见 docs/notes/zhidao-integration.md

/// 页面级登录状态：根页面持有，推入的课程页、签到页共用——任一页遇到 401 都回到登录门，
/// 在任一页重新登录后，各页据 `signInCount` 自动重新加载
@MainActor
final class ZhidaoAccount: ObservableObject {
    enum State: Equatable {
        /// 读 Keychain 恢复会话（不联网）
        case restoring
        case signedOut
        case signedIn
    }

    @Published private(set) var state: State = .restoring
    /// 每次登录成功 +1
    @Published private(set) var signInCount = 0

    var isSignedIn: Bool { state == .signedIn }

    func restore(using client: ZhidaoClient) async {
        let session = await client.restoreSession()
        state = session == nil ? .signedOut : .signedIn
    }

    func didSignIn() {
        state = .signedIn
        signInCount += 1
    }

    func logout(using client: ZhidaoClient) async {
        await client.logout()
        state = .signedOut
    }

    /// 错误是登录失效（HTTP 401，后端已清掉本机会话）时切到登录门并返回 true，页面不再显示错误页
    func needsLogin(after error: Error) -> Bool {
        guard error as? ZhidaoError == .loginRequired else { return false }
        state = .signedOut
        return true
    }
}

struct ZhidaoPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @StateObject private var account = ZhidaoAccount()

    @State private var studyCourses: [ZhidaoStudyCourse] = []
    @State private var groups: [ZhidaoChatGroup] = []
    @State private var courses: [ZhidaoCourse] = []
    @State private var hasLoaded = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    /// 三份列表只有部分拉到时，失败的原因写在列表末尾
    @State private var partialError: String?
    @State private var confirmsLogout = false

    private var isEmpty: Bool { studyCourses.isEmpty && groups.isEmpty && courses.isEmpty }

    var body: some View {
        List {
            if !studyCourses.isEmpty {
                Section {
                    ForEach(studyCourses) { course in
                        ZhidaoStudyCourseRow(course: course)
                    }
                } header: {
                    Text("我的课程")
                } footer: {
                    Text("知识图谱课上课时的互动和签到在知到 App 的课堂页里进行，暂时还不能在这里完成。")
                }
            }
            if !groups.isEmpty {
                Section {
                    ForEach(groups) { group in
                        NavigationLink {
                            ZhidaoCoursePage(source: .group(group), account: account)
                        } label: {
                            ZhidaoGroupRow(group: group)
                        }
                    }
                } header: {
                    Text("课程群聊")
                } footer: {
                    Text("老师在课程群聊里发起的签到在这里查看和完成。")
                }
            }
            if !courses.isEmpty {
                Section {
                    ForEach(courses) { course in
                        NavigationLink {
                            ZhidaoCoursePage(source: .course(course), account: account)
                        } label: {
                            ZhidaoCourseRow(course: course)
                        }
                    }
                } header: {
                    Text("在学课程")
                }
            }
            if !isEmpty {
                Section {
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let partialError {
                            Text("有一部分没能加载：\(partialError)")
                        }
                        Text("知到账号与统一身份认证相互独立，退出统一认证不会退出知到。")
                    }
                }
            }
        }
        .overlay { overlay }
        .listRefreshable { await load() }
        .navigationTitle("知到")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 常驻，未登录时置灰（导航栏按钮推入时就确定，见 ui-navigation.md）
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("退出知到", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        confirmsLogout = true
                    }
                } label: {
                    Label("更多", systemImage: "ellipsis")
                }
                .disabled(!account.isSignedIn)
                .confirmationDialog("退出知到？", isPresented: $confirmsLogout, titleVisibility: .visible) {
                    Button("退出", role: .destructive) {
                        Task { await logout() }
                    }
                } message: {
                    Text("只退出本机的知到登录，统一身份认证不受影响。")
                }
            }
        }
        .task {
            guard !hasLoaded else { return }
            await account.restore(using: environment.zhidao)
            if account.isSignedIn { await load() }
        }
        .onChange(of: account.signInCount) {
            Task { await load() }
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch account.state {
        case .restoring:
            ProgressView("加载中…").stateOverlayBackground()
        case .signedOut:
            ZhidaoLoginRequiredView(account: account)
        case .signedIn:
            ListStateOverlay(
                isLoading: isLoading || (!hasLoaded && errorMessage == nil),
                errorMessage: isEmpty ? errorMessage : nil,
                isEmpty: hasLoaded && isEmpty && errorMessage == nil,
                emptyTitle: "暂无课程",
                emptyIcon: "books.vertical",
                emptyDescription: "在知到加入的课程、课程群聊会显示在这里。"
            ) {
                Task { await load() }
            }
        }
    }

    private func load() async {
        guard account.isSignedIn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        // 没有数据时重试：错误页先换回加载中
        if isEmpty { errorMessage = nil }
        let client = environment.zhidao
        // 「学习」页课程（知识图谱课等）、课程群聊、在学课程（共享课）各拉一份，互不拖累
        async let studyResult = Self.capture { try await client.studyList() }
        async let groupsResult = Self.capture { try await client.chatGroups() }
        async let coursesResult = Self.capture { try await client.courses() }
        let (newStudy, newGroups, newCourses) = await (studyResult, groupsResult, coursesResult)
        let failures = [newStudy.failure, newGroups.failure, newCourses.failure].compactMap { $0 }
        if failures.contains(where: { $0 is CancellationError }) { return }
        if failures.contains(where: { account.needsLogin(after: $0) }) {
            studyCourses = []
            groups = []
            courses = []
            hasLoaded = false
            errorMessage = nil
            partialError = nil
            return
        }
        if failures.count == 3 {
            // 都失败：有旧数据时保留，没有才显示错误页
            errorMessage = failures[0].localizedDescription
            return
        }
        if let value = newStudy.value { studyCourses = value }
        if let value = newGroups.value { groups = value }
        if let value = newCourses.value { courses = value }
        partialError = failures.first?.localizedDescription
        errorMessage = nil
        hasLoaded = true
    }

    private static func capture<Value: Sendable>(
        _ operation: @Sendable () async throws -> Value
    ) async -> Result<Value, any Error> {
        do { return .success(try await operation()) } catch { return .failure(error) }
    }

    private func logout() async {
        await account.logout(using: environment.zhidao)
        studyCourses = []
        groups = []
        courses = []
        partialError = nil
        hasLoaded = false
        errorMessage = nil
    }
}

/// 课程行：封面 + 课程名 + 教师·学校 + 起止日期
struct ZhidaoCourseRow: View {
    let course: ZhidaoCourse

    private var subtitle: String {
        [course.teacherName, course.schoolName].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            ZhidaoCourseCover(url: course.imageURL)
                .frame(width: 64, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: course.name)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let range = ZhidaoTimeDisplay.courseRange(start: course.startDate, end: course.endDate) {
                    Text(verbatim: range)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
        .integralHeight()
    }
}

/// 「学习」页课程行：封面 + 课程名 + 班级·老师（知识图谱课没有这两项）。暂不可点
struct ZhidaoStudyCourseRow: View {
    let course: ZhidaoStudyCourse

    private var subtitle: String {
        [course.className, course.teacherName].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            ZhidaoCourseCover(url: course.imageURL)
                .frame(width: 64, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: course.name)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if course.type == 7 {
                    Text("知识图谱课")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
        .integralHeight()
    }
}

/// 课程群聊行：群头像 + 群名 + 建群老师·学期
struct ZhidaoGroupRow: View {
    let group: ZhidaoChatGroup

    private var subtitle: String {
        [group.creatorName, group.termName].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            ZhidaoCourseCover(url: group.imageURL)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                if group.name.isEmpty {
                    Text("未命名群聊")
                        .font(.body.weight(.medium))
                } else {
                    Text(verbatim: group.name)
                        .font(.body.weight(.medium))
                        .lineLimit(2)
                }
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
        .integralHeight()
    }
}

/// 课程封面（加载失败或没有时是知到磁贴同款的图标块）
struct ZhidaoCourseCover: View {
    let url: URL?

    /// ATS 不放行 http，封面地址是 http 时按 https 取（取不到就显示图标块）
    private var secureURL: URL? {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if components.scheme == "http" { components.scheme = "https" }
        return components.scheme == "https" ? components.url : nil
    }

    var body: some View {
        // 先占住调用方给的格子，图片叠在上面按格子裁切：直接对 AsyncImage 裁切时它的尺寸是图片
        // 填充后的尺寸，竖图会撑高行、宽图会溢出格子（真实封面实测）
        Color.clear
            .overlay {
                AsyncImage(url: secureURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .accessibilityHidden(true)
    }

    private var placeholder: some View {
        let accent = (DockRegistry.item(id: "zhidao")?.accent ?? 0xFF6FAF4B).argbColor
        return Image(systemName: "tree")
            .font(.title3)
            .foregroundStyle(accent)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(accent.opacity(0.14))
    }
}

/// 「未登录知到」占位 + 登录 sheet。自带分组底色（用作列表覆盖层时列表无行、是白底）
struct ZhidaoLoginRequiredView: View {
    @ObservedObject var account: ZhidaoAccount
    @State private var showsLogin = false

    var body: some View {
        ContentUnavailableView {
            Label("未登录知到", systemImage: "person.badge.key")
        } description: {
            Text("知到账号与统一身份认证相互独立，需要单独登录。")
        } actions: {
            Button("登录") { showsLogin = true }
                .buttonStyle(.borderedProminent)
        }
        .stateOverlayBackground()
        .sheet(isPresented: $showsLogin) {
            NavigationStack {
                ZhidaoLoginPage {
                    account.didSignIn()
                }
            }
        }
    }
}

private extension Result {
    var value: Success? { try? get() }
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
