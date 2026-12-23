import Foundation
import Darwin

/// 单个网卡的累计收发字节数。
/// 系统只给出 32 位计数，会在 4 GB 处回绕，所以速率要用两次采样的差值按 2^32 取模
struct NetworkCounters: Equatable {
    var received: UInt32 = 0
    var sent: UInt32 = 0
}

/// 当前网速（字节/秒）
struct NetworkRate: Equatable {
    var down: Double = 0
    var up: Double = 0
}

/// 网速采样器：速率 = 两次累计字节数之差 / 间隔时间；第一次只记基准
final class NetworkRateSampler {
    private var last: [String: NetworkCounters] = [:]
    private var lastTime: TimeInterval = 0

    func sample() -> NetworkRate {
        let current = NetworkSampler.sample()
        let now = ProcessInfo.processInfo.systemUptime
        defer {
            last = current
            lastTime = now
        }

        guard !last.isEmpty, now - lastTime > 0.05 else { return NetworkRate() }
        let elapsed = now - lastTime

        var down: Double = 0
        var up: Double = 0
        for (name, counters) in current {
            // 新出现的接口从零开始算会跳出一个假峰值
            guard let previous = last[name] else { continue }
            // 32 位计数器会回绕，差值按 2^32 取模
            down += Double(counters.received &- previous.received)
            up += Double(counters.sent &- previous.sent)
        }
        return NetworkRate(down: down / elapsed, up: up / elapsed)
    }
}

enum NetworkSampler {
    /// 只统计名称以 en 开头的已启用非回环接口（Wi-Fi / 有线），
    /// VPN、桥接等虚拟接口会把同一份流量再算一遍，所以排除
    static func sample() -> [String: NetworkCounters] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let list = head else { return [:] }
        defer { freeifaddrs(list) }

        var result: [String: NetworkCounters] = [:]
        var pointer: UnsafeMutablePointer<ifaddrs>? = list
        while let current = pointer {
            let interface = current.pointee
            pointer = interface.ifa_next

            guard let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_LINK),
                  let raw = interface.ifa_data else { continue }

            let name = String(cString: interface.ifa_name)
            let flags = interface.ifa_flags
            guard name.hasPrefix("en"),
                  flags & UInt32(IFF_UP) != 0,
                  flags & UInt32(IFF_LOOPBACK) == 0 else { continue }

            let data = raw.assumingMemoryBound(to: if_data.self).pointee
            result[name] = NetworkCounters(received: data.ifi_ibytes, sent: data.ifi_obytes)
        }
        return result
    }
}
