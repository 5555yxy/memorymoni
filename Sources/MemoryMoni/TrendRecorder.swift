import Foundation

/// 一条趋势线：固定容量的环形缓冲，旧采样被新采样顶掉
final class TrendSeries {
    private let capacity: Int
    private var storage: [Double]
    private var head = 0
    private var count = 0

    init(capacity: Int) {
        self.capacity = capacity
        storage = Array(repeating: 0, count: capacity)
    }

    func append(_ value: Double) {
        storage[head] = value
        head = (head + 1) % capacity
        count = min(count + 1, capacity)
    }

    /// 最近 limit 个采样，从旧到新；不足 limit 个时返回已有的全部
    func values(limit: Int) -> [Double] {
        let n = min(limit, count)
        guard n > 0 else { return [] }
        let start = (head - n + capacity) % capacity
        return (0..<n).map { storage[(start + $0) % capacity] }
    }
}

/// 趋势记录：按固定间隔采样内存、CPU、GPU、磁盘读写与网速，存进环形缓冲。
/// 界面仍然每秒刷新一次，这里只负责把点攒下来
final class TrendRecorder {
    /// 采样间隔：越密，短窗口的折线越有形状
    static let sampleInterval: TimeInterval = 0.2
    /// 最长窗口（60 秒）对应的点数
    static let capacity = 300

    /// 一条趋势线
    enum Series {
        case memory, cpu, gpu, diskRead, diskWrite, netDown, netUp
    }

    /// 一张趋势图要用的历史采样，从旧到新
    struct Snapshot: Equatable {
        var memory: [Double] = []
        var cpu: [Double] = []
        var gpu: [Double] = []
        var diskRead: [Double] = []
        var diskWrite: [Double] = []
        var netDown: [Double] = []
        var netUp: [Double] = []
    }

    private let memory = TrendSeries(capacity: capacity)
    private let cpu = TrendSeries(capacity: capacity)
    private let gpu = TrendSeries(capacity: capacity)
    private let diskRead = TrendSeries(capacity: capacity)
    private let diskWrite = TrendSeries(capacity: capacity)
    private let netDown = TrendSeries(capacity: capacity)
    private let netUp = TrendSeries(capacity: capacity)

    // 独立于界面显示用的那一套采样器：两边各自记基准，互不干扰
    private let systemSampler = SystemSampler()
    private let diskSampler = DiskSampler()
    private let networkSampler = NetworkRateSampler()

    private var timer: Timer?

    /// 最近一次采样的各核心占用，供每核心视图按采样频率直接读
    private(set) var coreUsage: [Double] = []

    func start() {
        guard timer == nil else { return }
        // 先记一个基准点，速率类指标要两次读数才能算出来
        sample()
        let timer = Timer(timeInterval: Self.sampleInterval, repeats: true) { [weak self] _ in
            self?.sample()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func sample() {
        memory.append(Double(MemorySampler.sample().used))

        let system = systemSampler.sample()
        coreUsage = system.coreUsage
        cpu.append(system.cpuUsage ?? 0)
        gpu.append(system.gpuUsage ?? 0)

        let disk = diskSampler.sample()
        diskRead.append(disk?.read ?? 0)
        diskWrite.append(disk?.write ?? 0)

        let network = networkSampler.sample()
        netDown.append(network.down)
        netUp.append(network.up)
    }

    /// 窗口时长对应的采样点数
    static func pointCount(for window: TimeInterval) -> Int {
        max(2, Int((window / sampleInterval).rounded()))
    }

    /// 取某一条最近 limit 个采样，从旧到新。折线图按采样频率直接来读
    func values(for series: Series, limit: Int) -> [Double] {
        switch series {
        case .memory: return memory.values(limit: limit)
        case .cpu: return cpu.values(limit: limit)
        case .gpu: return gpu.values(limit: limit)
        case .diskRead: return diskRead.values(limit: limit)
        case .diskWrite: return diskWrite.values(limit: limit)
        case .netDown: return netDown.values(limit: limit)
        case .netUp: return netUp.values(limit: limit)
        }
    }

    /// 取最近 window 秒的采样
    func snapshot(window: TimeInterval) -> Snapshot {
        let limit = Self.pointCount(for: window)
        return Snapshot(
            memory: memory.values(limit: limit),
            cpu: cpu.values(limit: limit),
            gpu: gpu.values(limit: limit),
            diskRead: diskRead.values(limit: limit),
            diskWrite: diskWrite.values(limit: limit),
            netDown: netDown.values(limit: limit),
            netUp: netUp.values(limit: limit)
        )
    }
}
