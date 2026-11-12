import SwiftUI

/// 校园网设备页（对应 network_device_page.dart）：在线设备列表 + 一键下线
struct NetworkDevicePage: View {
    @EnvironmentObject private var environment: AppEnvironment

    @State private var devices: [WfwApiService.NetworkDevice] = []
    /// 初值 true：首次查询前显示加载中，而不是先闪一帧「当前无在线设备」
    @State private var isLoading = true
    @State private var needsLogin = false
    @State private var errorMessage: String?
    @State private var offliningDeviceId: String?
    @State private var confirmOffline: WfwApiService.NetworkDevice?
    /// 本机各网络接口的 IPv4 地址：在线设备的 IP 与其中之一相同就是这台手机
    @State private var localAddresses: Set<String> = []

    private var api: WfwApiService {
        WfwApiService(auth: environment.wfwAuth)
    }

    var body: some View {
        // 单一稳定列表 + 状态覆盖层：下拉刷新途中不把列表整个换成加载页
        //（刷新控件随列表一起消失、页面底色在分组灰与白之间闪）
        deviceList
            .overlay {
                if needsLogin {
                    ScuLoginRequiredView("请先登录统一身份认证后查看在线设备")
                } else {
                    ListStateOverlay(
                        isLoading: isLoading && devices.isEmpty,
                        errorMessage: devices.isEmpty ? errorMessage : nil
                    ) { Task { await load() } }
                }
            }
            .navigationTitle("校园网设备")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                if devices.isEmpty {
                    await load()
                }
            }
            .onScuSignIn {
                if needsLogin { await load() }
            }
            .pageRefreshable {
                await load()
            }
    }

    private var deviceList: some View {
        List {
            if devices.isEmpty {
                ContentUnavailableView("当前无在线设备", systemImage: "wifi.router")
                    .listRowBackground(Color.clear)
            }
            ForEach(devices) { device in
                HStack(spacing: 12) {
                    Image(systemName: deviceIcon(device))
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(device.ip)
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                            if localAddresses.contains(device.ip) {
                                Text("本机")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.14), in: .capsule)
                            }
                        }
                        if !device.mac.isEmpty {
                            Text("MAC \(device.mac)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !device.location.isEmpty {
                            Text(device.location)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if offliningDeviceId == device.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Button {
                            confirmOffline = device
                        } label: {
                            Text("下线")
                                .font(.footnote)
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                        // 挂在该行按钮上，气泡从按钮弹出
                        .confirmationDialog(
                            "下线 \(device.ip)？",
                            isPresented: Binding(
                                get: { confirmOffline?.id == device.id },
                                set: { if !$0 { confirmOffline = nil } }
                            ),
                            titleVisibility: .visible
                        ) {
                            Button("下线", role: .destructive) {
                                confirmOffline = nil
                                Task { await offline(device) }
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .listStyle(.insetGrouped)
    }

    private func deviceIcon(_ device: WfwApiService.NetworkDevice) -> String {
        let raw = device.raw
        let terminalType = SafeJSON.string(raw["terminalType"] ?? raw["deviceType"]).lowercased()
        if terminalType.contains("pc") || terminalType.contains("computer") {
            return "desktopcomputer"
        }
        if terminalType.contains("pad") {
            return "ipad"
        }
        return "iphone"
    }

    private func load() async {
        guard await environment.scuSessionReady() else {
            needsLogin = true
            return
        }
        needsLogin = false
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        // 每次查询重取：换了网络（Wi-Fi ↔ 蜂窝）本机地址会变
        localAddresses = LocalNetworkAddress.ipv4Addresses()
        do {
            devices = try await api.fetchNetworkDevices()
            errorMessage = nil
        } catch let error as SCUError where error.isUnauthenticated {
            // 统一认证仍可用（子系统 SSO 被拒等）时显示错误、可重试，不写「未登录」
            if await environment.isSignedOut(after: error) {
                needsLogin = true
            } else {
                errorMessage = error.localizedDescription
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func offline(_ device: WfwApiService.NetworkDevice) async {
        offliningDeviceId = device.id
        defer { offliningDeviceId = nil }
        do {
            try await api.offlineDevice(deviceId: device.deviceId, ip: device.ip)
            Haptics.success()
            await load()
        } catch {
            Haptics.failure()
            errorMessage = error.localizedDescription
        }
    }
}
