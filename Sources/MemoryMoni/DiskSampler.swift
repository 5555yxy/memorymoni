import Foundation
import IOKit

/// 内置固态硬盘的读写速率（字节/秒）
struct DiskRate: Equatable {
    var read: Double = 0
    var write: Double = 0
}

/// 采样内置固态硬盘的读写速率。
/// 块存储驱动给出的读写字节数是开机以来的累计值，速率要用两次读数的差值
final class DiskSampler {
    private let drivers: [io_registry_entry_t]
    private var last: (read: UInt64, write: UInt64)?
    private var lastTime: TimeInterval = 0

    init() {
        drivers = Self.findInternalDrivers()
    }

    deinit {
        for driver in drivers { IOObjectRelease(driver) }
    }

    /// 没有内置固态硬盘时返回 nil
    func sample() -> DiskRate? {
        guard !drivers.isEmpty else { return nil }

        var read: UInt64 = 0
        var write: UInt64 = 0
        for driver in drivers {
            // IOKit 的统计键在 Swift 里没有导出常量，直接用头文件里的字符串值
            guard let statistics = IORegistryEntryCreateCFProperty(driver, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else { continue }
            read &+= (statistics["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write &+= (statistics["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }

        let now = ProcessInfo.processInfo.systemUptime
        defer {
            last = (read, write)
            lastTime = now
        }
        // 第一次只有基准；累计值被清零（驱动重新加载）时这一拍按 0 算
        guard let last, now - lastTime > 0.05, read >= last.read, write >= last.write else {
            return DiskRate()
        }
        let elapsed = now - lastTime
        return DiskRate(read: Double(read - last.read) / elapsed, write: Double(write - last.write) / elapsed)
    }

    // MARK: - 找出内置固态硬盘

    /// 外接总线：链路里出现这些类名就说明是外置盘
    private static let externalBuses = ["USB", "Thunderbolt", "FireWire"]

    private static func findInternalDrivers() -> [io_registry_entry_t] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var result: [io_registry_entry_t] = []
        while true {
            let driver = IOIteratorNext(iterator)
            if driver == 0 { break }
            if isInternal(driver) {
                result.append(driver)
            } else {
                IOObjectRelease(driver)
            }
        }
        return result
    }

    /// 内置固态硬盘：块设备挂在 NVMe 控制器下面，且整条链路里没有外接总线
    private static func isInternal(_ driver: io_registry_entry_t) -> Bool {
        var isNVMe = false
        var current = driver
        var ownsCurrent = false
        defer { if ownsCurrent { IOObjectRelease(current) } }

        // 往上走十几层足够走到平台设备这一级
        for _ in 0..<12 {
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            if ownsCurrent { IOObjectRelease(current) }
            current = parent
            ownsCurrent = true

            let name = className(current)
            if name.contains("NVMe") { isNVMe = true }
            if externalBuses.contains(where: { name.contains($0) }) { return false }
        }
        return isNVMe
    }

    private static func className(_ entry: io_registry_entry_t) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        IOObjectGetClass(entry, &buffer)
        return String(cString: buffer)
    }
}
