import SwiftUI
import CoreLocation

// MARK: - 知到签到详情与提交
//
// 支持原生学生端的三种：type=1 位置（本人现场定位，WGS-84 → BD-09）、type=2 手势（用户本人画的轨迹）、
// type=3 二维码（用户本人扫老师投屏的动态码，服务端解析出 signId + expireTime）。
// 只在用户点按底部按钮（或扫到码）时提交一次；提交前后端会重读详情核对状态与类型。网络错误时结果不确定：
// 先重读详情确认，不自动重放。不取老师坐标或老师手势代填（后端也不暴露）

struct ZhidaoSignInPage: View {
    @EnvironmentObject private var environment: AppEnvironment
    @ObservedObject var account: ZhidaoAccount
    /// 读到新详情、提交有了结果时回调课程页，就地改那一行
    let onUpdate: (ZhidaoSignIn) -> Void

    @State private var detail: ZhidaoSignIn
    @State private var isRefreshing = false
    @State private var refreshError: String?
    /// 服务器时间 - 本机时间（读详情时记下），倒计时按服务器口径
    @State private var serverOffset: TimeInterval = 0
    @State private var gesture = ZhidaoGesturePath()
    @State private var isSubmitting = false
    @State private var outcome: Outcome?
    @State private var showsScanner = false

    init(initial: ZhidaoSignIn, account: ZhidaoAccount, onUpdate: @escaping (ZhidaoSignIn) -> Void) {
        _detail = State(initialValue: initial)
        self.account = account
        self.onUpdate = onUpdate
    }

    enum Outcome: Equatable {
        /// 服务端回的 resultMessage（不翻译）
        case success(String?)
        case failure(String)
        /// 网络失败、重读详情也没看到已签到：不确定有没有签上
        case uncertain

        var title: Text {
            switch self {
            case .success: Text("签到成功")
            case .failure: Text("签到失败")
            case .uncertain: Text("没能确认签到结果")
            }
        }

        var message: Text? {
            switch self {
            case .success(let message): message.map { Text(verbatim: $0) }
            case .failure(let message): Text(verbatim: message)
            case .uncertain: Text("网络出了问题，暂时看不到这次签到是否成功。请稍后下拉刷新查看状态，确认没签上再重新提交。")
            }
        }
    }

    private var kind: ZhidaoSignInKind { detail.kind }

    var body: some View {
        List {
            headerSection
            infoSection
            actionSections
        }
        .overlay {
            if account.state == .signedOut {
                ZhidaoLoginRequiredView(account: account)
            }
        }
        .listRefreshable { await refresh() }
        .safeAreaBar(edge: .bottom) { bottomBar }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .onChange(of: account.signInCount) {
            Task { await refresh() }
        }
        .sheet(isPresented: $showsScanner) {
            ZhidaoQRScannerSheet { content in
                showsScanner = false
                Task { await submit(scannedCode: content) }
            }
        }
        .alert(
            outcome?.title ?? Text(verbatim: ""),
            isPresented: Binding(get: { outcome != nil }, set: { if !$0 { outcome = nil } }),
            presenting: outcome
        ) { _ in
            Button("好", role: .cancel) {}
        } message: { outcome in
            if let message = outcome.message { message }
        }
    }

    // MARK: 分区

    private var headerSection: some View {
        Section {
            HStack(spacing: 14) {
                ZhidaoKindIcon(kind: kind, size: 52)
                VStack(alignment: .leading, spacing: 6) {
                    Text(kind.title)
                        .font(.title3.weight(.semibold))
                    HStack(spacing: 6) {
                        if let state = detail.state {
                            CcylBadge(Text(state.title), tint: state.tint)
                        }
                        if isRefreshing {
                            ProgressView().controlSize(.mini)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .integralHeight()
        } footer: {
            if let refreshError {
                Text("未能刷新：\(refreshError)")
            }
        }
    }

    private var infoSection: some View {
        Section {
            if let createdAt = detail.createdAt {
                CcylInfoRow("发起时间", icon: "clock", value: ZhidaoTimeDisplay.dayTime(createdAt))
            }
            if let endsAt = detail.endsAt {
                CcylInfoRow("截止时间", icon: "hourglass") {
                    if detail.state == .open {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let remaining = endsAt.timeIntervalSince(context.date.addingTimeInterval(serverOffset))
                            if remaining > 0 {
                                let countdown = ZhidaoTimeDisplay.countdown(remaining)
                                Text("\(ZhidaoTimeDisplay.dayTime(endsAt)) · 剩余 \(countdown)")
                                    .monospacedDigit()
                            } else {
                                Text("\(ZhidaoTimeDisplay.dayTime(endsAt)) · 已截止")
                            }
                        }
                    } else {
                        Text(verbatim: ZhidaoTimeDisplay.dayTime(endsAt))
                    }
                }
            }
            if detail.state == .signed, let checkedAt = detail.checkedAt {
                CcylInfoRow("签到时间", icon: "checkmark.circle", value: ZhidaoTimeDisplay.dayTime(checkedAt))
            }
            if kind == .location {
                if let location = detail.locationName {
                    CcylInfoRow("签到地点", icon: "mappin.and.ellipse", value: location)
                }
                if let range = detail.rangeMetres, range > 0 {
                    CcylInfoRow("签到范围", icon: "scope") {
                        Text("\(Int(range.rounded())) 米内")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var actionSections: some View {
        if detail.canSubmit {
            switch kind {
            case .gesture:
                Section {
                    ZhidaoGesturePad(path: $gesture, isDisabled: isSubmitting)
                        .frame(height: 300)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                } header: {
                    HStack {
                        Text("绘制签到手势")
                        Spacer()
                        Button("重画") { gesture.reset() }
                            .font(.subheadline)
                            .disabled(gesture.points.isEmpty || isSubmitting)
                    }
                } footer: {
                    Text("画出老师公布的手势，至少连接 4 个点，再点「提交签到」。手势不对时知到会拒绝。")
                }
            case .location:
                Section {
                } footer: {
                    Text("点「定位并签到」时获取一次你当前的位置，换算成知到使用的百度坐标后提交，不会保存位置。需要在老师设定的签到范围内。")
                }
            case .qrCode:
                Section {
                } footer: {
                    Text("点「扫码签到」后对准老师投屏上的签到二维码，扫到即提交。动态二维码隔几秒就换，打开扫码页后尽快对准；也可以从相册选二维码截图，但截图里的码可能已经过期。")
                }
            case .other:
                EmptyView()
            }
        } else if detail.state == .open, case .other = kind {
            Section {
            } footer: {
                Text("这种签到暂不支持，请在知到 App 中完成。")
            }
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        // canSubmit 已限定定位、手势、二维码三种
        if detail.canSubmit {
            let endsAt = detail.endsAt ?? .distantFuture
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let expired = endsAt <= context.date.addingTimeInterval(serverOffset)
                CcylPrimaryActionButton(
                    isLoading: isSubmitting,
                    isDestructive: false,
                    isDisabled: expired || (kind == .gesture && !gesture.isComplete),
                    action: primaryAction
                ) {
                    if expired {
                        Text("签到已截止")
                    } else if kind == .location {
                        Text("定位并签到")
                    } else if kind == .qrCode {
                        Text("扫码签到")
                    } else {
                        Text("提交签到")
                    }
                }
            }
        }
    }

    /// 二维码签到先开扫码页，扫到后才提交；其余直接提交
    private func primaryAction() {
        if kind == .qrCode {
            showsScanner = true
        } else {
            Task { await submit() }
        }
    }

    // MARK: 动作

    private func refresh() async {
        guard account.isSignedIn, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let requestedAt = Date()
            let latest = try await environment.zhidao.signInDetail(checkID: detail.id)
            if let serverTime = latest.serverTime {
                // 取请求发出与回来的中点作本机时刻
                serverOffset = serverTime.timeIntervalSince(requestedAt.addingTimeInterval(Date().timeIntervalSince(requestedAt) / 2))
            }
            if latest.status != detail.status || latest.type != detail.type { gesture.reset() }
            detail = latest
            refreshError = nil
            onUpdate(latest)
        } catch is CancellationError {
        } catch {
            if !account.needsLogin(after: error) {
                refreshError = error.localizedDescription
            }
        }
    }

    /// `scannedCode`：二维码签到时扫码页交回的原文
    private func submit(scannedCode: String? = nil) async {
        guard !isSubmitting, detail.canSubmit else { return }
        isSubmitting = true
        defer { isSubmitting = false }

        let evidence: ZhidaoSignInEvidence
        switch kind {
        case .gesture:
            guard gesture.isComplete else { return }
            evidence = .gesture(gesture.string)
        case .location:
            do {
                let location = try await QeLocationFetcher.shared.requestOnce()
                evidence = .location(ZhidaoGeo.bd09(fromWGS84: location.coordinate))
            } catch {
                Haptics.failure()
                outcome = .failure(error.localizedDescription)
                return
            }
        case .qrCode:
            guard let scannedCode else { return }
            // 解析只读不提交：失败（不是签到码、已过期、网络）都还没签，结果是确定的
            do {
                evidence = .qrCode(try await environment.zhidao.resolveQRCode(scannedCode))
            } catch is CancellationError {
                return
            } catch {
                if account.needsLogin(after: error) { return }
                Haptics.failure()
                outcome = .failure(error.localizedDescription)
                return
            }
        case .other:
            return
        }

        do {
            let receipt = try await environment.zhidao.submitSignIn(checkID: detail.id, evidence: evidence)
            Haptics.success()
            outcome = .success(receipt.message)
            await refresh()
        } catch ZhidaoError.network {
            // 结果不确定：先重读详情确认，不自动重放
            await refresh()
            if detail.state == .signed {
                Haptics.success()
                outcome = .success(nil)
            } else {
                Haptics.failure()
                outcome = .uncertain
            }
        } catch is CancellationError {
        } catch {
            if account.needsLogin(after: error) { return }
            Haptics.failure()
            outcome = .failure(error.localizedDescription)
            if kind == .gesture { gesture.reset() }
            if error as? ZhidaoError == .signInUnavailable { await refresh() }
        }
    }
}

// MARK: - 手势九宫格

/// 3×3 手势盘：按住划过各点连线（同原生 PCGestureUnlock 的点号与补中间点规则，见 `ZhidaoGesturePath`）。
/// 重新按下即重画
struct ZhidaoGesturePad: View {
    @Binding var path: ZhidaoGesturePath
    var isDisabled = false

    @State private var dragLocation: CGPoint?
    @State private var isDrawing = false
    /// 每连上一个点 +1，只用来触发选中触感（重画时不触发）
    @State private var connectTicks = 0

    var body: some View {
        GeometryReader { geometry in
            let layout = Layout(size: geometry.size)
            ZStack {
                Path { line in
                    let points = path.points.map { layout.center(of: $0) }
                    guard let first = points.first else { return }
                    line.move(to: first)
                    for point in points.dropFirst() { line.addLine(to: point) }
                    if isDrawing, let dragLocation { line.addLine(to: dragLocation) }
                }
                .stroke(Color.accentColor.opacity(0.55), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))

                ForEach(1...9, id: \.self) { point in
                    dot(selected: path.contains(point), radius: layout.radius)
                        .position(layout.center(of: point))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !isDisabled else { return }
                        if !isDrawing {
                            isDrawing = true
                            path.reset()
                        }
                        dragLocation = value.location
                        if let point = layout.point(at: value.location) {
                            let before = path.points.count
                            path.append(point)
                            if path.points.count > before { connectTicks += 1 }
                        }
                    }
                    .onEnded { _ in
                        isDrawing = false
                        dragLocation = nil
                    }
            )
        }
        .selectionFeedback(trigger: connectTicks)
        .opacity(isDisabled ? 0.5 : 1)
        .accessibilityElement()
        .accessibilityLabel(Text("签到手势"))
        .accessibilityValue(path.points.isEmpty ? Text("未绘制") : Text("已连接 \(path.points.count) 个点"))
    }

    private func dot(selected: Bool, radius: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(selected ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill))
            Circle()
                .strokeBorder(selected ? Color.accentColor : Color(.separator), lineWidth: selected ? 2 : 1)
            Circle()
                .fill(selected ? Color.accentColor : Color(.tertiaryLabel))
                .frame(width: radius * 0.55, height: radius * 0.55)
        }
        .frame(width: radius * 2, height: radius * 2)
        .animation(.snappy(duration: 0.15), value: selected)
    }

    /// 九宫格几何：居中的正方形，按行 1–9
    private struct Layout {
        let origin: CGPoint
        let side: CGFloat

        init(size: CGSize) {
            side = min(size.width, size.height)
            origin = CGPoint(x: (size.width - side) / 2, y: (size.height - side) / 2)
        }

        var radius: CGFloat { side / 6 * 0.46 }

        func center(of point: Int) -> CGPoint {
            let index = point - 1
            return CGPoint(
                x: origin.x + side * CGFloat(index % 3 * 2 + 1) / 6,
                y: origin.y + side * CGFloat(index / 3 * 2 + 1) / 6
            )
        }

        /// 手指落在某点的感应圈内（比画出的圆稍大）
        func point(at location: CGPoint) -> Int? {
            (1...9).first { point in
                let center = center(of: point)
                return hypot(center.x - location.x, center.y - location.y) <= radius * 1.15
            }
        }
    }
}
