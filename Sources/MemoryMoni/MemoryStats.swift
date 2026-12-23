import Foundation

/// 系统内存压力等级（对应 kern.memorystatus_vm_pressure_level）
enum PressureLevel: Int {
    case normal = 1
    case warning = 2
    case critical = 4

    var label: String {
        switch self {
        case .normal: return "正常"
        case .warning: return "偏高"
        case .critical: return "紧张"
        }
    }
}

/// 一次采样的内存快照，口径与「活动监视器 → 内存」一致
struct MemoryStats: Equatable {
    var total: UInt64 = 0
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    var free: UInt64 = 0
    var swapUsed: UInt64 = 0
    var swapTotal: UInt64 = 0
    var pressure: PressureLevel = .normal

    /// 已使用内存 = App 内存 + 联动内存 + 压缩内存
    var used: UInt64 { app &+ wired &+ compressed }

    var usedRatio: Double {
        guard total > 0 else { return 0 }
        return min(1, Double(used) / Double(total))
    }

    /// 可回收的内存：缓存文件 + 空闲页
    var reclaimable: UInt64 { cached &+ free }

    /// 剩余空间 = 总量 - 已使用（含可回收的缓存与空闲页）
    var remaining: UInt64 { total > used ? total &- used : 0 }

    var remainingRatio: Double {
        guard total > 0 else { return 0 }
        return min(1, Double(remaining) / Double(total))
    }
}

enum ByteFormat {
    /// 内存类数值按二进制口径换算（1 GB = 2³⁰ 字节），
    /// 和「关于本机」「活动监视器」一致：32 GiB 的机器显示 32 GB
    private static let bytesPerGB: Double = 1_073_741_824

    static func gb(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / bytesPerGB)
    }

    /// 显存这类小数值：不到 1 GB 时用 MB，保留一位小数
    static func memory(_ bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / bytesPerGB
        if gigabytes < 1 {
            return String(format: "%.1f MB", Double(bytes) / 1_048_576)
        }
        return String(format: "%.1f GB", gigabytes)
    }

    /// 不带单位的数值，保留一位小数
    static func number(_ bytes: UInt64) -> String {
        String(format: "%.1f", Double(bytes) / bytesPerGB)
    }

    /// 总量通常为整数 GB
    static func whole(_ bytes: UInt64) -> String {
        String(format: "%.0f", Double(bytes) / bytesPerGB)
    }

    /// 网速的数值与单位分开返回，界面可以把单位固定对齐
    static func rateValue(_ bytesPerSecond: Double) -> String {
        let (value, _) = rateParts(bytesPerSecond)
        return String(format: value < 100 ? "%.1f" : "%.0f", value)
    }

    static func rateUnit(_ bytesPerSecond: Double) -> String {
        rateParts(bytesPerSecond).unit
    }

    /// 百分比数值（不带 %），读不到时显示占位横线
    static func percent(_ ratio: Double?) -> String {
        guard let ratio else { return "—" }
        return String(Int((min(max(ratio, 0), 1) * 100).rounded()))
    }

    private static func rateParts(_ bytesPerSecond: Double) -> (value: Double, unit: String) {
        let kilobytes = max(0, bytesPerSecond) / 1024
        if kilobytes < 1024 { return (kilobytes, "KB/s") }
        let megabytes = kilobytes / 1024
        if megabytes < 1024 { return (megabytes, "MB/s") }
        return (megabytes / 1024, "GB/s")
    }
}
