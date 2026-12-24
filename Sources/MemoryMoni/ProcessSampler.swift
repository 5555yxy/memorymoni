import AppKit
import Darwin

/// 一个进程的排行数值：内存是字节，CPU 是百分比（100 = 一个核），磁盘是每秒读写字节合计
struct RawProcess {
    let pid: pid_t
    let value: Double
    let path: String?
    /// 取不到路径时用的显示名（网络排行用 nettop 给的进程名）
    let name: String?
}

/// 进程排行：每次扫一遍全部进程，按内存、CPU 或磁盘读写排出最高的若干个。
/// CPU 和磁盘要两次扫描做差分，所以采样器记着上一次的计数；只在同一个串行队列上用。
/// 系统进程（root）读不到，排行里只有当前用户自己的进程
final class ProcessSampler {
    /// 排行依据。gpu 只用于显示：GPU 进程排行另有采样器，不参与这里的扫描
    enum Metric: String {
        case memory, cpu, disk, network, gpu
    }

    /// 一个进程这一轮的累计计数
    private struct Sample {
        let footprint: UInt64
        let cpuTime: UInt64
        let read: UInt64
        let write: UInt64
    }

    private var previous: [pid_t: Sample] = [:]
    private var previousTime: UInt64 = 0
    /// Mach 绝对时间换算成纳秒的系数
    private let timebase: (numer: Double, denom: Double)

    init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        timebase = (Double(info.numer), Double(info.denom))
    }

    /// 全部进程的排行数值，按数值从高到低排（纯数值部分，可在后台线程调用）。
    /// 调用方按软件合并后再取前几名；CPU 和磁盘第一次扫描没有基准，返回空列表
    func top(_ metric: Metric) -> [RawProcess] {
        let now = mach_absolute_time()
        let hasBaseline = previousTime != 0
        // 两次扫描之间的时间：CPU 百分比和磁盘速率都按它换算
        let elapsed = hasBaseline ? nanoseconds(now - previousTime) : 0
        let current = scan()

        // CPU 和磁盘要差分：第一次扫描没有基准，这一轮只记计数
        if metric != .memory, elapsed <= 0 {
            previous = current
            previousTime = now
            return []
        }

        var rows: [(pid: pid_t, value: Double, footprint: UInt64)] = []
        rows.reserveCapacity(current.count)
        for (pid, sample) in current {
            let value: Double
            switch metric {
            case .memory:
                value = Double(sample.footprint)
            case .cpu:
                // 没有上一轮计数（进程刚启动、计数回退）就按 0 算，照样列出来
                if let before = previous[pid], sample.cpuTime >= before.cpuTime {
                    value = nanoseconds(sample.cpuTime - before.cpuTime) / elapsed * 100
                } else {
                    value = 0
                }
            case .disk:
                if let before = previous[pid], sample.read >= before.read, sample.write >= before.write {
                    value = Double(sample.read - before.read + sample.write - before.write) / (elapsed / 1_000_000_000)
                } else {
                    value = 0
                }
            case .network:
                // 网络排行不走这条扫描：由 NetworkProcessSampler 取数
                continue
            case .gpu:
                // GPU 排行不走这条扫描：由 GPUProcessSampler 取数
                continue
            }
            rows.append((pid, value, sample.footprint))
        }

        previous = current
        previousTime = now

        // 数值相同的（多半是 0）按内存占用排：列表条数固定，不会每次都换一批进程
        rows.sort { $0.value != $1.value ? $0.value > $1.value : $0.footprint > $1.footprint }
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return rows.map { row in
            var path: String?
            let length = pathBuffer.withUnsafeMutableBytes { raw -> Int32 in
                proc_pidpath(row.pid, raw.baseAddress!, UInt32(raw.count))
            }
            if length > 0 { path = String(cString: pathBuffer) }
            return RawProcess(pid: row.pid, value: row.value, path: path, name: nil)
        }
    }

    /// 读一遍全部进程的累计计数
    private func scan() -> [pid_t: Sample] {
        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return [:] }

        var pids = [pid_t](repeating: 0, count: Int(estimated) + 32)
        let bytes = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let count = pids.withUnsafeMutableBytes { raw -> Int32 in
            proc_listallpids(raw.baseAddress, bytes)
        }
        guard count > 0 else { return [:] }

        var result: [pid_t: Sample] = [:]
        result.reserveCapacity(Int(count))
        for index in 0..<Int(count) {
            let pid = pids[index]
            guard pid > 0 else { continue }

            var usage = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: Optional<rusage_info_t>.self, capacity: 1) { rebound in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
                }
            } == 0
            guard ok, usage.ri_phys_footprint > 0 else { continue }
            result[pid] = Sample(
                footprint: usage.ri_phys_footprint,
                cpuTime: usage.ri_user_time &+ usage.ri_system_time,
                read: usage.ri_diskio_bytesread,
                write: usage.ri_diskio_byteswritten
            )
        }
        return result
    }

    private func nanoseconds(_ value: UInt64) -> Double {
        Double(value) * timebase.numer / timebase.denom
    }

    /// 一个进程属于哪个软件：同一个 .app 包里的进程（主程序、助手、框架）算同一个软件，
    /// 其余按可执行文件名算。返回软件名和取图标用的路径（应用包或可执行文件）
    static func software(pid: pid_t, path: String?, fallback: String? = nil) -> (name: String, iconPath: String?) {
        if let path, !path.isEmpty {
            // 取最外层的 .app 包：/Applications/Foo.app/Contents/Frameworks/Bar.app/… 算 Foo
            var components: [Substring] = []
            for component in path.split(separator: "/") {
                components.append(component)
                if component.hasSuffix(".app") {
                    return (String(component.dropLast(4)), "/" + components.joined(separator: "/"))
                }
            }
            let name = String(path.split(separator: "/").last ?? "")
            return (name.isEmpty ? "pid \(pid)" : name, path)
        }

        var buffer = [CChar](repeating: 0, count: 256)
        let length = buffer.withUnsafeMutableBytes { raw -> Int32 in
            proc_name(pid, raw.baseAddress!, UInt32(raw.count))
        }
        if length > 0 { return (String(cString: buffer), nil) }
        if let fallback, !fallback.isEmpty { return (fallback, nil) }
        return ("pid \(pid)", nil)
    }

    static func icon(for path: String?) -> NSImage? {
        guard let path, !path.isEmpty else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        return icon
    }
}

/// 网络占用排行：系统没有公开接口能给出每个进程的网络字节数，只有系统自带的 nettop 能给。
/// nettop 单次采样只要几十毫秒，所以每秒跑一次单次采样，和上一次的结果做差分；
/// 不用它自带的两次采样（要等满 1 秒、耗约 1.4 核·秒）。只在网络排行显示时才运行，不显示时完全不占 CPU
final class NetworkProcessSampler {
    /// 一次采样：时间和每个进程的累计收发字节
    struct Sample {
        var time: TimeInterval = 0
        var bytes: [pid_t: (in: UInt64, out: UInt64)] = [:]
        var names: [pid_t: String] = [:]
    }

    private var task: Process?
    /// 上一次采样：和新一次做差分算出速率
    private var previous: Sample?

    /// 全部进程的网络占用（每秒收发字节合计），按数值从高到低排。只能在同一个串行队列上用；
    /// 第一次只有基准，返回空列表
    func top() -> [RawProcess] {
        guard let output = run(), var current = Self.parse(output).last else { return [] }
        // 用系统运行时间算间隔：nettop 给的是当天秒数，跨天会回绕
        current.time = ProcessInfo.processInfo.systemUptime
        defer { previous = current }
        guard let previous else { return [] }
        let seconds = max(current.time - previous.time, 0.1)

        var rows: [(pid: pid_t, value: Double, name: String)] = []
        for (pid, now) in current.bytes {
            guard let before = previous.bytes[pid] else { continue }
            let deltaIn = now.in >= before.in ? now.in - before.in : 0
            let deltaOut = now.out >= before.out ? now.out - before.out : 0
            rows.append((pid, Double(deltaIn + deltaOut) / seconds, current.names[pid] ?? ""))
        }
        rows.sort { $0.value != $1.value ? $0.value > $1.value : $0.name < $1.name }

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        return rows.map { row in
            var path: String?
            let length = pathBuffer.withUnsafeMutableBytes { raw -> Int32 in
                proc_pidpath(row.pid, raw.baseAddress!, UInt32(raw.count))
            }
            if length > 0 { path = String(cString: pathBuffer) }
            return RawProcess(pid: row.pid, value: row.value, path: path, name: row.name)
        }
    }

    /// 中止正在进行的取数，并丢掉基准：下次显示时重新开始算
    func stop() {
        task?.terminate()
        task = nil
        previous = nil
    }

    /// 跑一次 nettop：每进程汇总、CSV、单次采样、不解析地址
    private func run() -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        task.arguments = ["-P", "-L", "1", "-x", "-n"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            return nil
        }
        self.task = task
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        self.task = nil
        return String(data: data, encoding: .utf8)
    }

    /// 解析 CSV：每次采样以一行 time 开头的表头开始，之后每行是一个进程
    static func parse(_ text: String) -> [Sample] {
        var samples: [Sample] = []
        var current: Sample?
        for line in text.split(separator: "\n") {
            if line.hasPrefix("time,") {
                if let current { samples.append(current) }
                current = Sample()
                continue
            }
            guard current != nil else { continue }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count > 5, let seconds = secondsOfDay(String(fields[0])) else { continue }
            if current?.time == 0 { current?.time = seconds }
            // 第二列是「进程名.pid」，进程名可能被截成 16 个字符
            let label = String(fields[1])
            guard let dot = label.lastIndex(of: "."), let pid = pid_t(label[label.index(after: dot)...]) else { continue }
            current?.bytes[pid] = (UInt64(fields[4]) ?? 0, UInt64(fields[5]) ?? 0)
            current?.names[pid] = String(label[label.startIndex..<dot])
        }
        if let current { samples.append(current) }
        return samples
    }

    /// "14:38:59.047456" → 当天秒数
    static func secondsOfDay(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":")
        guard parts.count == 3, let hours = Double(parts[0]), let minutes = Double(parts[1]), let seconds = Double(parts[2]) else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }
}
