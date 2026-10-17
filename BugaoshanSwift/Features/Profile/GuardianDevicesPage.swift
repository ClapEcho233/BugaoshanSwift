import SwiftUI

/// 已连接设备（守护 → 服务器 → 已连接设备）：同一学号的每台设备各持独立连接凭证，
/// 这里列出未过期的设备，左滑移除其他设备（移除本机等同断开连接，在上级页操作）
struct GuardianDevicesPage: View {
    @ObservedObject var guardian: GuardianManager

    @State private var devices: [GuardianClient.DeviceSession] = []
    @State private var loading = true
    @State private var loadError: String?
    @State private var actionError: String?

    var body: some View {
        List {
            if !devices.isEmpty {
                Section {
                    ForEach(sortedDevices) { device in
                        row(device)
                            .swipeActions {
                                if !isCurrent(device) {
                                    Button("移除", role: .destructive) {
                                        revoke(device)
                                    }
                                }
                            }
                    }
                } footer: {
                    Text("每台设备各自持有独立的连接密钥，有效期 90 天，到期前用本机保存的统一认证密码自动续期。左滑可移除其他设备，被移除的设备需重新验证统一认证密码才能连接。")
                }
            }
        }
        .overlay {
            ListStateOverlay(
                isLoading: loading && devices.isEmpty,
                errorMessage: devices.isEmpty ? loadError : nil,
                isEmpty: !loading && loadError == nil && devices.isEmpty,
                emptyTitle: "没有已连接的设备",
                emptyIcon: "iphone.slash"
            ) {
                Task { await load() }
            }
        }
        .navigationTitle("已连接设备")
        .navigationBarTitleDisplayMode(.inline)
        .listRefreshable {
            await load()
        }
        .alert("操作失败", isPresented: .init(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(verbatim: actionError ?? "")
        }
        .task {
            await load()
        }
    }

    /// 本机置顶，其余按连接时间从新到旧
    private var sortedDevices: [GuardianClient.DeviceSession] {
        devices.sorted { a, b in
            if isCurrent(a) != isCurrent(b) { return isCurrent(a) }
            return a.createdAt > b.createdAt
        }
    }

    private func isCurrent(_ device: GuardianClient.DeviceSession) -> Bool {
        device.deviceId == guardian.session?.deviceId
    }

    private func row(_ device: GuardianClient.DeviceSession) -> some View {
        HStack(spacing: 12) {
            Image(systemName: isCurrent(device) ? "iphone" : "iphone.gen1")
                .font(.title2)
                .foregroundStyle(isCurrent(device) ? Color.accentColor : Color.secondary)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                if isCurrent(device) {
                    Text("本机")
                } else {
                    Text("其他设备")
                }
                Text("连接于 \(Self.day(device.createdAt)) · 有效至 \(Self.day(device.expiresAt))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// 毫秒 → 2026年10月17日（北京时间）
    private static func day(_ ms: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
            .formatted(.dateTime.year().month().day().beijingTime)
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            devices = try await guardian.listDevices()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func revoke(_ device: GuardianClient.DeviceSession) {
        Task {
            do {
                try await guardian.revokeDevice(device.deviceId)
                devices.removeAll { $0.deviceId == device.deviceId }
            } catch {
                actionError = error.localizedDescription
            }
        }
    }
}
