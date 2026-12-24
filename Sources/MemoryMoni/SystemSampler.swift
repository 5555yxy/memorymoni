import Foundation
import Darwin
import IOKit
import CoreVideo
import os.lock

/// CPU 与 GPU 占用
struct SystemStats: Equatable {
    /// CPU 占用（0…1），所有核心平均；读不到时为 nil
    var cpuUsage: Double?
    /// GPU 占用（0…1）；读不到时为 nil
    var gpuUsage: Double?
    /// 每个逻辑核心的占用（0…1），下标就是逻辑核心编号；还没有基准时为空
    var coreUsage: [Double] = []
    /// GPU 细分：渲染器利用率（0…1）；读不到时为 nil
    var gpuRenderer: Double?
    /// GPU 细分：分块器利用率（0…1）；读不到时为 nil
    var gpuTiler: Double?
    /// GPU 显存已用（字节）；读不到时为 nil
    var gpuMemoryInUse: UInt64?
    /// GPU 显存已分配（字节）；读不到时为 nil
    var gpuMemoryAllocated: UInt64?
    /// 启用的 GPU 核心数（静态）；读不到时为 nil
    var gpuCoreCount: Int?
    /// GPU 型号（如 Apple M2 Pro，静态）；读不到时为 nil
    var gpuModel: String?
    /// 屏幕刷新帧率（每秒帧数）；没在统计时为 nil
    var fps: Double?
    /// 转速最快的风扇（rpm）；读不到时为 nil
    var fanSpeed: Double?
    /// 整机功耗（瓦）；读不到时为 nil
    var systemPower: Double?
    /// 风扇转速上限（rpm，静态）；读不到时为 nil
    var fanLimit: Double?
    /// 每个风扇的实际转速和目标转速（rpm）
    var fans: [FanReading] = []
    /// 电池温度（°C）；读不到时为 nil
    var batteryTemperature: Double?
}

/// 核心拓扑：哪些逻辑核心是性能核、哪些是能效核。
/// Apple 芯片上逻辑核心的编号顺序不固定（有的机器能效核排在前面），
/// 所以从设备树逐核读类型，不能只按数量切；读不到类型时全部按性能核处理
enum CoreTopology {
    static let performance: [Int] = kinds.performance
    static let efficiency: [Int] = kinds.efficiency

    private static let kinds: (performance: [Int], efficiency: [Int]) = {
        let total = max(sysctlInt("hw.ncpu") ?? 0, 0)
        if let map = deviceTreeKinds() {
            let performance = (0..<total).filter { map[$0] == true }
            let efficiency = (0..<total).filter { map[$0] == false }
            if !performance.isEmpty || !efficiency.isEmpty {
                return (performance, efficiency)
            }
        }
        return (Array(0..<total), [])
    }()

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }

    /// 设备树里每个 cpu 节点的逻辑核心编号与类型：true 性能核，false 能效核
    private static func deviceTreeKinds() -> [Int: Bool]? {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }

        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(root, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var kinds: [Int: Bool] = [:]
        while true {
            let child = IOIteratorNext(iterator)
            if child == 0 { break }
            defer { IOObjectRelease(child) }

            guard let idData = property(child, "cpu-id") as? Data, idData.count >= 4,
                  let typeData = property(child, "cluster-type") as? Data, let type = typeData.first else { continue }
            // 两个属性都是小端数据：cpu-id 是 4 字节整数，cluster-type 是带结尾零的 "P" 或 "E"
            let bytes = idData.prefix(4).map { UInt32($0) }
            let id = Int(bytes[0] | bytes[1] << 8 | bytes[2] << 16 | bytes[3] << 24)
            if type == UInt8(ascii: "P") {
                kinds[id] = true
            } else if type == UInt8(ascii: "E") {
                kinds[id] = false
            }
        }
        return kinds.isEmpty ? nil : kinds
    }

    private static func property(_ entry: io_registry_entry_t, _ name: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}

/// 屏幕刷新帧率：统计显示链接每秒回调多少次。公开接口，ProMotion 屏会随内容在 24…120 之间变化
private final class FrameRateSampler {
    private var link: CVDisplayLink?
    private var lock = os_unfair_lock()
    private var frames: Int64 = 0
    private var lastFrames: Int64 = 0
    private var lastTime: TimeInterval = 0

    /// 开或关：只有要看帧率时才让显示链接跑
    func setTracking(_ enabled: Bool) {
        if enabled {
            guard link == nil else { return }
            var created: CVDisplayLink?
            guard CVDisplayLinkCreateWithActiveCGDisplays(&created) == kCVReturnSuccess, let created else { return }
            CVDisplayLinkSetOutputCallback(created, frameRateCallback, Unmanaged.passUnretained(self).toOpaque())
            CVDisplayLinkStart(created)
            link = created
        } else {
            guard let link else { return }
            CVDisplayLinkStop(link)
            self.link = nil
            lastFrames = 0
            lastTime = 0
        }
    }

    /// 两次调用之间的帧率；没在跟踪或还没有基准时返回 nil
    func sample() -> Double? {
        guard link != nil else { return nil }
        os_unfair_lock_lock(&lock)
        let current = frames
        os_unfair_lock_unlock(&lock)
        let now = ProcessInfo.processInfo.systemUptime
        defer {
            lastFrames = current
            lastTime = now
        }
        guard lastTime > 0, now > lastTime else { return nil }
        return Double(current - lastFrames) / (now - lastTime)
    }

    /// 显示链接的回调在它自己的线程上：只做一次自增
    func bump() {
        os_unfair_lock_lock(&lock)
        frames += 1
        os_unfair_lock_unlock(&lock)
    }
}

/// 显示链接回调：context 是 FrameRateSampler 的指针
private func frameRateCallback(_ displayLink: CVDisplayLink, _ inNow: UnsafePointer<CVTimeStamp>, _ inOutputTime: UnsafePointer<CVTimeStamp>, _ flagsIn: CVOptionFlags, _ flagsOut: UnsafeMutablePointer<CVOptionFlags>, _ context: UnsafeMutableRawPointer?) -> CVReturn {
    guard let context else { return kCVReturnSuccess }
    Unmanaged<FrameRateSampler>.fromOpaque(context).takeUnretainedValue().bump()
    return kCVReturnSuccess
}

/// 采样 CPU 与 GPU 占用。
/// CPU 占用要靠两次累计计数的差值，所以采样器要记住上一次的计数
final class SystemSampler {
    private var lastTicks: [CPUTicks] = []
    private let accelerators: [io_service_t]
    private let gpuCoreCount: Int?
    private let gpuModel: String?
    private let frameRate = FrameRateSampler()
    private let fanSampler = FanSampler()

    init() {
        var iterator: io_iterator_t = 0
        var services: [io_service_t] = []
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS {
            while true {
                let service = IOIteratorNext(iterator)
                if service == 0 { break }
                services.append(service)
            }
            IOObjectRelease(iterator)
        }
        accelerators = services
        gpuCoreCount = services.first.flatMap(Self.enabledCores)
        gpuModel = services.first.flatMap { service in
            IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
        }
    }

    deinit {
        for service in accelerators { IOObjectRelease(service) }
    }

    /// 要不要统计屏幕刷新帧率：只有 GPU 详情显示时才开
    func setFrameRateTracking(_ enabled: Bool) {
        frameRate.setTracking(enabled)
    }

    func sample() -> SystemStats {
        let cpu = sampleCPU()
        let gpu = sampleGPU()
        return SystemStats(
            cpuUsage: cpu.total,
            gpuUsage: gpu.usage,
            coreUsage: cpu.cores,
            gpuRenderer: gpu.renderer,
            gpuTiler: gpu.tiler,
            gpuMemoryInUse: gpu.memoryInUse,
            gpuMemoryAllocated: gpu.memoryAllocated,
            gpuCoreCount: gpuCoreCount,
            gpuModel: gpuModel,
            fps: frameRate.sample(),
            fanSpeed: fanSampler.fastest(),
            systemPower: fanSampler.power(),
            fanLimit: fanSampler.fanLimit(),
            fans: fanSampler.fans(),
            batteryTemperature: fanSampler.batteryTemperature()
        )
    }

    // MARK: - CPU

    private struct CPUTicks {
        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0

        var busy: UInt64 { user &+ system &+ nice }
        var total: UInt64 { busy &+ idle }
    }

    /// 第一次采样只记基准，返回 nil
    private func sampleCPU() -> (total: Double?, cores: [Double]) {
        guard let current = Self.cpuTicks() else { return (nil, []) }
        defer { lastTicks = current }
        guard lastTicks.count == current.count else { return (nil, []) }

        var busySum: UInt64 = 0
        var totalSum: UInt64 = 0
        var cores: [Double] = []
        cores.reserveCapacity(current.count)
        for (now, last) in zip(current, lastTicks) {
            // 计数器是 32 位的，会回绕，差值按 2^32 取模
            let busy = (now.busy &- last.busy) & 0xFFFF_FFFF
            let total = (now.total &- last.total) & 0xFFFF_FFFF
            busySum &+= busy
            totalSum &+= total
            cores.append(total > 0 ? min(max(Double(busy) / Double(total), 0), 1) : 0)
        }
        guard totalSum > 0 else { return (nil, cores) }
        return (min(max(Double(busySum) / Double(totalSum), 0), 1), cores)
    }

    /// 每个逻辑核心的累计计数，下标就是逻辑核心编号
    private static func cpuTicks() -> [CPUTicks]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.size))
        }

        return (0..<Int(cpuCount)).map { core in
            let base = core * Int(CPU_STATE_MAX)
            return CPUTicks(
                user: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)])),
                system: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)])),
                idle: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)])),
                nice: UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            )
        }
    }

    // MARK: - GPU

    /// 显卡驱动统计里的一次读数
    private struct GPUStats {
        var usage: Double?
        var renderer: Double?
        var tiler: Double?
        var memoryInUse: UInt64?
        var memoryAllocated: UInt64?
    }

    /// 显卡驱动统计里的瞬时数据，多块显卡取利用率最高的那个
    private func sampleGPU() -> GPUStats {
        var best = GPUStats()
        for service in accelerators {
            guard let statistics = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let percent = statistics["Device Utilization %"] as? NSNumber else { continue }
            let usage = min(max(percent.doubleValue / 100, 0), 1)
            guard usage >= (best.usage ?? 0) else { continue }
            best.usage = usage
            best.renderer = Self.ratio(statistics["Renderer Utilization %"])
            best.tiler = Self.ratio(statistics["Tiler Utilization %"])
            best.memoryInUse = (statistics["In use system memory"] as? NSNumber)?.uint64Value
            best.memoryAllocated = (statistics["Alloc system memory"] as? NSNumber)?.uint64Value
        }
        return best
    }

    private static func ratio(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber else { return nil }
        return min(max(number.doubleValue / 100, 0), 1)
    }

    /// 启用的 GPU 核心数：驱动配置里每组核心一个掩码，数一数掩码里有多少个 1；没有掩码就用物理核心数
    private static func enabledCores(_ service: io_service_t) -> Int? {
        guard let config = IORegistryEntryCreateCFProperty(service, "GPUConfigurationVariable" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else { return nil }
        if let masks = config["core_mask_list"] as? [NSNumber] {
            let enabled = masks.reduce(0) { $0 + $1.uint64Value.nonzeroBitCount }
            if enabled > 0 { return enabled }
        }
        return (config["num_cores"] as? NSNumber)?.intValue
    }
}
