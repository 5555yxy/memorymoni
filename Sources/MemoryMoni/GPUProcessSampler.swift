import Foundation
import IOKit

/// 每个进程的 GPU 占用：显卡驱动的每个用户客户端都记着累计的 GPU 时间，
/// 两次读数之差除以间隔，就是这段时间里它占用 GPU 的比例。读的是 IOKit 属性，不启动任何子进程
final class GPUProcessSampler {
    /// 一个用户客户端：所属进程和它累计用掉的 GPU 时间（纳秒）
    private struct Client {
        let pid: pid_t
        let name: String
        let gpuTime: UInt64
    }

    private var previous: (time: UInt64, clients: [UInt64: Client])?

    /// 全部进程的 GPU 占用（百分比，100 = 占满），按数值从高到低排。
    /// 第一次只有基准，返回空列表；只能在同一个串行队列上用
    func top() -> [RawProcess] {
        guard let current = read() else { return [] }
        defer { previous = current }
        guard let previous, current.time > previous.time else { return [] }
        let elapsed = Double(current.time - previous.time)

        var rows: [(pid: pid_t, value: Double, name: String)] = []
        for (id, client) in current.clients {
            // 客户端换了进程或计数回退（驱动重置）就跳过这一轮
            guard let before = previous.clients[id], before.pid == client.pid, client.gpuTime >= before.gpuTime else { continue }
            rows.append((client.pid, Double(client.gpuTime - before.gpuTime) / elapsed * 100, client.name))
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

    /// 丢掉基准：停止显示后重新开始时用
    func reset() {
        previous = nil
    }

    /// 读一遍显卡驱动下所有用户客户端的累计 GPU 时间
    private func read() -> (time: UInt64, clients: [UInt64: Client])? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var clients: [UInt64: Client] = [:]
        var accelerator = IOIteratorNext(iterator)
        while accelerator != 0 {
            var children: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS {
                var child = IOIteratorNext(children)
                while child != 0 {
                    var properties: Unmanaged<CFMutableDictionary>?
                    var id: UInt64 = 0
                    if IORegistryEntryGetRegistryEntryID(child, &id) == KERN_SUCCESS,
                       IORegistryEntryCreateCFProperties(child, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                       let entries = properties?.takeRetainedValue() as? [String: Any],
                       let client = Self.client(from: entries) {
                        clients[id] = client
                    }
                    IOObjectRelease(child)
                    child = IOIteratorNext(children)
                }
                IOObjectRelease(children)
            }
            IOObjectRelease(accelerator)
            accelerator = IOIteratorNext(iterator)
        }
        return (DispatchTime.now().uptimeNanoseconds, clients)
    }

    /// 用户客户端的属性里：创建者是「pid 123, 进程名」，AppUsage 里每一项是一段队列的累计 GPU 时间
    private static func client(from properties: [String: Any]) -> Client? {
        guard let creator = properties["IOUserClientCreator"] as? String, creator.hasPrefix("pid "),
              let queues = properties["AppUsage"] as? [[String: Any]] else { return nil }
        let parts = creator.dropFirst(4).split(separator: ",", maxSplits: 1)
        guard let first = parts.first, let pid = pid_t(first.trimmingCharacters(in: .whitespaces)), pid > 0 else { return nil }
        let times = queues.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.uint64Value }
        guard !times.isEmpty else { return nil }
        let name = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
        return Client(pid: pid, name: name, gpuTime: times.reduce(0, +))
    }
}
