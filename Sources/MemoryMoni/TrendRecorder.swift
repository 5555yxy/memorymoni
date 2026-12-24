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

/// 长时历史里的一个点：真实时间（Unix 秒）和聚合后的数值
struct LongPoint {
    let time: TimeInterval
    let value: Double
}

/// 长时历史：每 2 秒聚合成一个点，保留 1 小时，按真实时间取窗口。
/// 半小时、一小时窗口用它：点数少，画起来和 60 秒窗口一样轻；
/// 带时间戳，睡眠或卡顿留下的空洞不会被画成假数据
final class LongHistory {
    /// 每个点的间隔
    static let bucketInterval: TimeInterval = 2
    /// 保留的点数：1 小时
    static let capacity = 1800

    /// 正在攒的一格
    private struct Bucket {
        var start: TimeInterval = 0
        var last: TimeInterval = 0
        var sum: Double = 0
        var peak: Double = 0
        var count: Int = 0
    }

    private var points: [TrendRecorder.Series: [LongPoint]] = [:]
    private var buckets: [TrendRecorder.Series: Bucket] = [:]

    /// 记一个采样：按时间归进当前格，格满 2 秒就结算成一个点
    func record(series: TrendRecorder.Series, time: TimeInterval, value: Double) {
        var bucket = buckets[series] ?? Bucket()
        if bucket.count > 0, time - bucket.start >= Self.bucketInterval {
            append(series: series, time: bucket.last, value: aggregate(series: series, bucket: bucket))
            bucket = Bucket()
        }
        if bucket.count == 0 { bucket.start = time }
        bucket.last = time
        bucket.sum += value
        bucket.peak = max(bucket.peak, value)
        bucket.count += 1
        buckets[series] = bucket
    }

    /// 最近 window 秒的点，从旧到新。按时间分格压到至多 maxPoints 个点：
    /// 磁盘和网络取每格峰值，其余取平均；空格不补点，留在图上就是一段空洞。
    /// 返回每个点的时间和数值
    func values(for series: TrendRecorder.Series, window: TimeInterval, maxPoints: Int, now: TimeInterval) -> (times: [Double], values: [Double]) {
        let cutoff = now - window
        let recent = (points[series] ?? []).filter { $0.time >= cutoff }
        guard !recent.isEmpty, maxPoints > 0 else { return ([], []) }

        let span = window / Double(maxPoints)
        let prefersPeak = series.prefersPeak
        var times: [Double] = []
        var values: [Double] = []
        times.reserveCapacity(maxPoints)
        values.reserveCapacity(maxPoints)

        var index = -1
        var sum: Double = 0
        var peak: Double = 0
        var count = 0
        var last: TimeInterval = 0
        for point in recent {
            let slot = min(max(Int((point.time - cutoff) / span), 0), maxPoints - 1)
            if slot != index {
                if count > 0 {
                    times.append(last)
                    values.append(prefersPeak ? peak : sum / Double(count))
                }
                index = slot
                sum = 0
                peak = 0
                count = 0
            }
            sum += point.value
            peak = max(peak, point.value)
            count += 1
            last = point.time
        }
        if count > 0 {
            times.append(last)
            values.append(prefersPeak ? peak : sum / Double(count))
        }
        return (times, values)
    }

    private func append(series: TrendRecorder.Series, time: TimeInterval, value: Double) {
        // 原地改字典里的数组：拷出来再写回会让每次追加都整段复制一遍
        points[series, default: []].append(LongPoint(time: time, value: value))
        if points[series]!.count > Self.capacity {
            points[series]!.removeFirst()
        }
    }

    private func aggregate(series: TrendRecorder.Series, bucket: Bucket) -> Double {
        series.prefersPeak ? bucket.peak : bucket.sum / Double(bucket.count)
    }
}

extension TrendRecorder.Series {
    /// 长时历史里这一条是否取每格峰值：磁盘和网络有突发，取平均会被抹平
    var prefersPeak: Bool {
        switch self {
        case .diskRead, .diskWrite, .netDown, .netUp: return true
        case .memory, .cpu, .gpu, .fan, .power, .memoryApp, .memoryWired, .memoryCompressed: return false
        }
    }
}

/// 趋势记录：按固定间隔采样内存、CPU、GPU、磁盘读写与网速，存进环形缓冲。
/// 界面仍然每秒刷新一次，这里只负责把点攒下来
final class TrendRecorder {
    /// 采样间隔：越密，短窗口的折线越有形状
    static let sampleInterval: TimeInterval = 0.2
    /// 快缓冲能覆盖的最长窗口：60 秒以内的窗口用它
    static let fastWindow: TimeInterval = 60
    /// 最长窗口（60 秒）对应的点数
    static let capacity = 300

    /// 一条趋势线
    enum Series {
        case memory, cpu, gpu, diskRead, diskWrite, netDown, netUp, fan, power
        /// 内存的三个分段：内存图背景按它们画堆叠面积
        case memoryApp, memoryWired, memoryCompressed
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
        var fan: [Double] = []
        var power: [Double] = []
        var memoryApp: [Double] = []
        var memoryWired: [Double] = []
        var memoryCompressed: [Double] = []
    }

    private let memory = TrendSeries(capacity: capacity)
    private let cpu = TrendSeries(capacity: capacity)
    private let gpu = TrendSeries(capacity: capacity)
    private let diskRead = TrendSeries(capacity: capacity)
    private let diskWrite = TrendSeries(capacity: capacity)
    private let netDown = TrendSeries(capacity: capacity)
    private let netUp = TrendSeries(capacity: capacity)
    private let fan = TrendSeries(capacity: capacity)
    private let power = TrendSeries(capacity: capacity)
    private let memoryApp = TrendSeries(capacity: capacity)
    private let memoryWired = TrendSeries(capacity: capacity)
    private let memoryCompressed = TrendSeries(capacity: capacity)

    /// 长时历史：半小时、一小时窗口用
    let longHistory = LongHistory()

    /// 拖动窗口期间置为 true：各图表暂停重画，界面保持不动
    var isPaused = false

    // 独立于界面显示用的那一套采样器：两边各自记基准，互不干扰
    private let systemSampler = SystemSampler()
    private let diskSampler = DiskSampler()
    private let networkSampler = NetworkRateSampler()

    private var timer: Timer?

    /// 最近一次采样的各核心占用，供每核心视图按采样频率直接读
    private(set) var coreUsage: [Double] = []
    /// 风扇转速上限（rpm）：采样时从系统读，风扇曲线按它换算成绝对高度
    private(set) var fanLimit: Double = 6800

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
        sample(at: Date().timeIntervalSince1970)
    }

    /// 记一个时间点的采样：快缓冲和长时历史各记一份。时间由调用方给，自测时可以喂任意时刻
    func sample(at time: TimeInterval) {
        let stats = MemorySampler.sample()
        let memoryUsed = Double(stats.used)
        memory.append(memoryUsed)
        longHistory.record(series: .memory, time: time, value: memoryUsed)
        // 三个分段和总量一起记：内存图背景按它们画堆叠面积
        let app = Double(stats.app)
        let wired = Double(stats.wired)
        let compressed = Double(stats.compressed)
        memoryApp.append(app)
        memoryWired.append(wired)
        memoryCompressed.append(compressed)
        longHistory.record(series: .memoryApp, time: time, value: app)
        longHistory.record(series: .memoryWired, time: time, value: wired)
        longHistory.record(series: .memoryCompressed, time: time, value: compressed)

        let system = systemSampler.sample()
        coreUsage = system.coreUsage
        let cpuUsage = system.cpuUsage ?? 0
        let gpuUsage = system.gpuUsage ?? 0
        cpu.append(cpuUsage)
        gpu.append(gpuUsage)
        longHistory.record(series: .cpu, time: time, value: cpuUsage)
        longHistory.record(series: .gpu, time: time, value: gpuUsage)

        let disk = diskSampler.sample()
        let read = disk?.read ?? 0
        let write = disk?.write ?? 0
        diskRead.append(read)
        diskWrite.append(write)
        longHistory.record(series: .diskRead, time: time, value: read)
        longHistory.record(series: .diskWrite, time: time, value: write)

        let network = networkSampler.sample()
        netDown.append(network.down)
        netUp.append(network.up)
        longHistory.record(series: .netDown, time: time, value: network.down)
        longHistory.record(series: .netUp, time: time, value: network.up)

        // 风扇和功耗是瞬时值，直接记；上限读不到时沿用上一次的值
        let fanSpeed = system.fanSpeed ?? 0
        let systemPower = system.systemPower ?? 0
        fan.append(fanSpeed)
        power.append(systemPower)
        longHistory.record(series: .fan, time: time, value: fanSpeed)
        longHistory.record(series: .power, time: time, value: systemPower)
        if let limit = system.fanLimit, limit > 0 { fanLimit = limit }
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
        case .fan: return fan.values(limit: limit)
        case .power: return power.values(limit: limit)
        case .memoryApp: return memoryApp.values(limit: limit)
        case .memoryWired: return memoryWired.values(limit: limit)
        case .memoryCompressed: return memoryCompressed.values(limit: limit)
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
            netUp: netUp.values(limit: limit),
            fan: fan.values(limit: limit),
            power: power.values(limit: limit),
            memoryApp: memoryApp.values(limit: limit),
            memoryWired: memoryWired.values(limit: limit),
            memoryCompressed: memoryCompressed.values(limit: limit)
        )
    }
}
