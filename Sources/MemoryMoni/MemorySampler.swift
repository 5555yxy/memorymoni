import Foundation
import Darwin

enum MemorySampler {
    static func sample() -> MemoryStats {
        var stats = MemoryStats()
        stats.total = sysctlUInt64("hw.memsize") ?? 0

        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = UInt64(pageSize)

        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, rebound, &count)
            }
        }

        if result == KERN_SUCCESS, page > 0 {
            let internalPages = UInt64(info.internal_page_count)
            let purgeable = UInt64(info.purgeable_count)
            let external = UInt64(info.external_page_count)

            stats.app = internalPages > purgeable ? (internalPages - purgeable) * page : 0
            stats.wired = UInt64(info.wire_count) * page
            stats.compressed = UInt64(info.compressor_page_count) * page
            stats.cached = (external + purgeable) * page
            stats.free = UInt64(info.free_count) * page
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            stats.swapUsed = swap.xsu_used
            stats.swapTotal = swap.xsu_total
        }

        stats.pressure = readPressure() ?? fallbackPressure(for: stats)
        return stats
    }

    // MARK: - 内存压力

    private static func readPressure() -> PressureLevel? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return nil
        }
        switch level {
        case 2: return .warning
        case 4: return .critical
        case 1: return .normal
        default: return nil
        }
    }

    /// 读不到系统压力等级时，按可回收内存占比估算
    private static func fallbackPressure(for stats: MemoryStats) -> PressureLevel {
        guard stats.total > 0 else { return .normal }
        let ratio = Double(stats.reclaimable) / Double(stats.total)
        if ratio < 0.08 { return .critical }
        if ratio < 0.15 { return .warning }
        return .normal
    }

    // MARK: - sysctl

    private static func sysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}
