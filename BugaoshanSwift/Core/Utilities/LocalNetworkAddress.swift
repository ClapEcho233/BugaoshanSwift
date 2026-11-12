import Foundation

/// 本机网络接口的 IPv4 地址（校园网设备页用它认出「本机」：直连校园网时，在线设备列表里
/// IP 与本机某个接口地址相同的那一条就是这台手机；接在自己的路由器后面时对不上，不标）
enum LocalNetworkAddress {

    /// 所有已启用、非回环接口的 IPv4 地址
    static func ipv4Addresses() -> Set<String> {
        var result: Set<String> = []
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return result }
        defer { freeifaddrs(head) }
        var cursor = head
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else {
                continue
            }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                result.insert(String(cString: host))
            }
        }
        return result
    }
}
