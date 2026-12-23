import AppKit
import Darwin

/// 进程内存占用（phys_footprint，与活动监视器口径一致）
struct RawProcess {
    let pid: pid_t
    let footprint: UInt64
    let path: String?
}

enum ProcessSampler {
    /// 取内存占用最高的若干进程（纯数值部分，可在后台线程调用）
    static func top(limit: Int) -> [RawProcess] {
        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: Int(estimated) + 32)
        let bytes = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let count = pids.withUnsafeMutableBytes { raw -> Int32 in
            proc_listallpids(raw.baseAddress, bytes)
        }
        guard count > 0 else { return [] }

        var result: [RawProcess] = []
        result.reserveCapacity(Int(count))

        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))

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

            var path: String?
            let length = pathBuffer.withUnsafeMutableBytes { raw -> Int32 in
                proc_pidpath(pid, raw.baseAddress!, UInt32(raw.count))
            }
            if length > 0 {
                path = String(cString: pathBuffer)
            }

            result.append(RawProcess(pid: pid, footprint: usage.ri_phys_footprint, path: path))
        }

        result.sort { $0.footprint > $1.footprint }
        return Array(result.prefix(limit))
    }

    /// 进程显示名：.app 取应用名，其余取可执行文件名
    static func displayName(pid: pid_t, path: String?) -> String {
        if let path, !path.isEmpty {
            if path.hasSuffix(".app") || path.contains(".app/") {
                return FileManager.default.displayName(atPath: path)
            }
            return URL(fileURLWithPath: path).lastPathComponent
        }

        var buffer = [CChar](repeating: 0, count: 256)
        let length = buffer.withUnsafeMutableBytes { raw -> Int32 in
            proc_name(pid, raw.baseAddress!, UInt32(raw.count))
        }
        return length > 0 ? String(cString: buffer) : "pid (pid)"
    }

    static func icon(for path: String?) -> NSImage? {
        guard let path, !path.isEmpty else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: path)
        return icon
    }
}
