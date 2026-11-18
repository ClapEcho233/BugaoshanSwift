import SwiftUI

// MARK: - 知到课堂签到：进行中的签到 + 本人考勤记录
//
// 从课程群聊进来直接有 groupId；从在学课程进来先用 recruitId 查课堂群组。然后取群组内进行中的签到
//（列表只保证 checkId/checkType，状态与截止时间要逐个读详情）+ 本人考勤记录。签到页提交后回调本页
// 就地改那一行；考勤记录等本页再次出现时静默重拉（见 ui-patterns.md「详情页里的操作改了列表上显示的状态」）

/// 课堂签到页的来源
enum ZhidaoClassSource: Equatable {
    /// 在学课程（共享课）：按 recruitId 查课堂群组
    case course(ZhidaoCourse)
    /// 课程群聊（校内课的签到在这里）：直接有 groupId
    case group(ZhidaoChatGroup)

    var knownGroupID: String? {
        if case .group(let group) = self { return group.id }
        return nil
    }
}

struct ZhidaoCoursePage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @ObservedObject var account: ZhidaoAccount
    let source: ZhidaoClassSource

    @State private var groupID: String?
    @State private var signIns: [ZhidaoSignIn] = []
    @State private var history: ZhidaoSignInHistory?
    @State private var hasLoaded = false
    @State private var isLoading = false
    @State private var errorMessage: String?
    /// 签到页提交过：考勤记录会多一条，回到本页时重拉
    @State private var historyIsStale = false

    init(source: ZhidaoClassSource, account: ZhidaoAccount) {
        self.source = source
        self.account = account
    }

    var body: some View {
        List {
            header
            if hasLoaded {
                signInSection
                if let history { historySections(history) }
            }
        }
        .overlay { overlay }
        .listRefreshable { await load() }
        .navigationTitle("课堂签到")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if !hasLoaded {
                await load()
            } else if historyIsStale {
                await reloadHistory()
            }
        }
        .onChange(of: account.signInCount) {
            Task { await load() }
        }
    }

    // MARK: 分区

    private var header: some View {
        Section {
            HStack(spacing: 14) {
                switch source {
                case .course(let course):
                    ZhidaoCourseCover(url: course.imageURL)
                        .frame(width: 84, height: 58)
                    headerText(title: course.name, lines: [course.teacherName, course.schoolName],
                               caption: ZhidaoTimeDisplay.courseRange(start: course.startDate, end: course.endDate))
                case .group(let group):
                    ZhidaoCourseCover(url: group.imageURL)
                        .frame(width: 58, height: 58)
                    headerText(title: group.name, lines: [group.creatorName, group.termName], caption: nil)
                }
            }
            .padding(.vertical, 4)
            .integralHeight()
        }
    }

    private func headerText(title: String, lines: [String?], caption: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(.headline)
            ForEach(Array(lines.compactMap { $0 }.enumerated()), id: \.offset) { index, line in
                Text(verbatim: line)
                    .font(index == 0 ? .subheadline : .footnote)
                    .foregroundStyle(.secondary)
            }
            if let caption {
                Text(verbatim: caption)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var signInSection: some View {
        Section {
            if signIns.isEmpty {
                Text("当前没有进行中的签到")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(signIns) { signIn in
                    NavigationLink {
                        ZhidaoSignInPage(initial: signIn, account: account) { updated in
                            apply(updated)
                        }
                    } label: {
                        ZhidaoSignInRow(signIn: signIn)
                    }
                }
            }
        } header: {
            Text("进行中的签到")
        } footer: {
            Text("老师在知到发起签到后，下拉刷新即可看到。")
        }
    }

    @ViewBuilder
    private func historySections(_ history: ZhidaoSignInHistory) -> some View {
        Section {
            HStack(spacing: 0) {
                CcylStatCell(title: "已签到") {
                    Text(verbatim: history.checkedTimes.map(String.init) ?? "—")
                        .numericChange(history.checkedTimes)
                }
                CcylStatCell(title: "未签到") {
                    Text(verbatim: history.uncheckedTimes.map(String.init) ?? "—")
                        .numericChange(history.uncheckedTimes)
                }
                CcylStatCell(title: "出勤率") {
                    Text(verbatim: history.checkedRate ?? "—")
                }
            }
            .padding(.vertical, 6)
        } header: {
            Text("我的考勤")
        }

        Section {
            if history.records.isEmpty {
                Text("还没有签到记录")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(history.records) { record in
                    ZhidaoRecordRow(record: record)
                }
            }
        } header: {
            Text("签到记录")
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
            // 课程头部分区常驻（列表有行、画得出分组底色），覆盖层透明
            ListStateOverlay(
                isLoading: !hasLoaded && errorMessage == nil,
                errorMessage: hasLoaded ? nil : errorMessage,
                opaque: false
            ) {
                Task { await load() }
            }
        }
    }

    // MARK: 加载

    private func load() async {
        guard account.isSignedIn, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        if !hasLoaded { errorMessage = nil }
        let client = environment.zhidao
        do {
            let groupID: String
            if let known = self.groupID ?? source.knownGroupID {
                groupID = known
            } else if case .course(let course) = source {
                groupID = try await client.groupID(for: course)
            } else {
                return
            }
            async let pending = Self.pendingWithDetails(groupID: groupID, client: client)
            async let history = client.signInHistory(groupID: groupID)
            let (newSignIns, newHistory) = try await (pending, history)
            self.groupID = groupID
            signIns = newSignIns
            self.history = newHistory
            historyIsStale = false
            errorMessage = nil
            hasLoaded = true
        } catch is CancellationError {
        } catch {
            if !account.needsLogin(after: error) {
                // 已有数据时刷新失败保留旧数据，只在首次加载失败时显示错误页
                errorMessage = error.localizedDescription
            }
        }
    }

    private func reloadHistory() async {
        guard let groupID, account.isSignedIn else { return }
        do {
            history = try await environment.zhidao.signInHistory(groupID: groupID)
            historyIsStale = false
        } catch {
            _ = account.needsLogin(after: error)
        }
    }

    /// 列表元素只有 checkId/checkType，逐个读详情拿状态、截止时间（通常只有一两个）。
    /// 某个详情读失败时保留列表里的原始项，不让一条拖垮整页
    private static func pendingWithDetails(groupID: String, client: ZhidaoClient) async throws -> [ZhidaoSignIn] {
        let list = try await client.pendingSignIns(groupID: groupID)
        return try await withThrowingTaskGroup(of: (Int, ZhidaoSignIn).self) { group in
            for (index, item) in list.enumerated() {
                group.addTask {
                    do {
                        return (index, try await client.signInDetail(checkID: item.id))
                    } catch ZhidaoError.loginRequired {
                        throw ZhidaoError.loginRequired
                    } catch {
                        return (index, item)
                    }
                }
            }
            var result = list
            for try await (index, detail) in group { result[index] = detail }
            return result
        }
    }

    /// 签到页读到新详情或提交成功：就地换掉那一行，不重拉（滚动位置、行身份都保留）
    private func apply(_ updated: ZhidaoSignIn) {
        guard let index = signIns.firstIndex(where: { $0.id == updated.id }) else { return }
        if signIns[index].status != updated.status { historyIsStale = true }
        signIns[index] = updated
    }
}

/// 进行中的签到行：类型图标 + 类型名 + 截止时间 / 签到时间 + 状态徽标
struct ZhidaoSignInRow: View {
    let signIn: ZhidaoSignIn

    var body: some View {
        HStack(spacing: 12) {
            ZhidaoKindIcon(kind: signIn.kind, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(signIn.kind.title)
                    .font(.body.weight(.medium))
                if let detail = detailText {
                    detail
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 8)
            if let state = signIn.state {
                CcylBadge(Text(state.title), tint: state.tint)
            }
        }
        .padding(.vertical, 2)
        .integralHeight()
    }

    private var detailText: Text? {
        if signIn.state == .signed, let checkedAt = signIn.checkedAt {
            let time = ZhidaoTimeDisplay.dayTime(checkedAt)
            return Text("签到于 \(time)")
        }
        if let endsAt = signIn.endsAt {
            let time = ZhidaoTimeDisplay.dayTime(endsAt)
            return Text("\(time) 截止")
        }
        if let createdAt = signIn.createdAt {
            let time = ZhidaoTimeDisplay.dayTime(createdAt)
            return Text("\(time) 发起")
        }
        return nil
    }
}

/// 考勤记录行：类型 + 签到时间 + 老师改状态的原因；行尾「已签到 / 未签到」
struct ZhidaoRecordRow: View {
    let record: ZhidaoSignInRecord

    private var kind: ZhidaoSignInKind? { record.type.map(ZhidaoSignInKind.init(type:)) }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                // 没有类型时按「其他签到」显示（标题即「签到」）
                Text((kind ?? .other(0)).title)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            Spacer(minLength: 8)
            if let state = record.state {
                Text(state.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(state.tint)
            }
        }
        .integralHeight()
    }

    private var subtitle: String? {
        let parts = [record.checkedAt.map { ZhidaoTimeDisplay.dayTime($0) }, record.reason, record.remark]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// 签到类型图标块（同校园页磁贴语言）
struct ZhidaoKindIcon: View {
    let kind: ZhidaoSignInKind
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: kind.icon)
            .font(size > 44 ? .title2.weight(.medium) : .body.weight(.medium))
            .foregroundStyle(kind.tint)
            .frame(width: size, height: size)
            .background(kind.tint.opacity(0.14), in: .rect(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}
