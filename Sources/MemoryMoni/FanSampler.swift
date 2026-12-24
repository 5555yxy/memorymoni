import Foundation
import IOKit

/// 一个风扇的读数：实际转速和目标转速（rpm）
struct FanReading: Equatable {
    let speed: Double
    let target: Double
}

/// 风扇转速和整机功耗。系统没有公开接口，这里按开源工具 Stats（exelban/stats）的做法调用 AppleSMC 用户客户端：
/// 调用编号固定为 2，读键信息和读键值两个命令放在结构的 command 字段里。只读，不写任何键
final class FanSampler {
    private enum Command: UInt8 {
        case readBytes = 5
        case readKeyInfo = 9
    }

    /// AppleSMC 用户客户端的输入输出结构：字段顺序和类型必须和驱动里的一致
    private struct KeyData {
        typealias Bytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                           UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                           UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                           UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                           UInt8, UInt8, UInt8, UInt8)

        struct Version {
            var major: CUnsignedChar = 0
            var minor: CUnsignedChar = 0
            var build: CUnsignedChar = 0
            var reserved: CUnsignedChar = 0
            var release: CUnsignedShort = 0
        }

        struct LimitData {
            var version: UInt16 = 0
            var length: UInt16 = 0
            var cpuPLimit: UInt32 = 0
            var gpuPLimit: UInt32 = 0
            var memPLimit: UInt32 = 0
        }

        struct KeyInfo {
            var dataSize: IOByteCount32 = 0
            var dataType: UInt32 = 0
            var dataAttributes: UInt8 = 0
        }

        var key: UInt32 = 0
        var version = Version()
        var limitData = LimitData()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: Bytes = (UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                            UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                            UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                            UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                            UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
                            UInt8(0), UInt8(0))
    }

    private var connection: io_connect_t = 0

    init() {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSMC"), &iterator) == kIOReturnSuccess else { return }
        let device = IOIteratorNext(iterator)
        IOObjectRelease(iterator)
        guard device != 0 else { return }
        let opened = IOServiceOpen(device, mach_task_self_, 0, &connection)
        IOObjectRelease(device)
        if opened != kIOReturnSuccess { connection = 0 }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    /// 转速最快的风扇（rpm）；没有风扇或读不到时为 nil
    func fastest() -> Double? {
        guard connection != 0, let count = value("FNum") else { return nil }
        var fastest: Double?
        for index in 0..<Int(count) {
            guard let speed = value("F\(index)Ac") else { continue }
            fastest = max(fastest ?? speed, speed)
        }
        return fastest
    }

    /// 整机功耗（瓦）：PSTR 键给的就是当前这一刻的功率；读不到时为 nil
    func power() -> Double? {
        value("PSTR")
    }

    /// 每个风扇的实际转速和目标转速，按风扇编号排；读不到的风扇跳过
    func fans() -> [FanReading] {
        guard let count = value("FNum") else { return [] }
        var result: [FanReading] = []
        for index in 0..<Int(count) {
            guard let speed = value("F\(index)Ac") else { continue }
            result.append(FanReading(speed: speed, target: value("F\(index)Tg") ?? speed))
        }
        return result
    }

    /// 电池温度（°C）；读不到时为 nil
    func batteryTemperature() -> Double? {
        value("TB0T") ?? value("TB1T")
    }

    /// 风扇转速上限（rpm）：每个风扇的 F?Mx 里最大的那个；只读一次，读不到时为 nil
    private lazy var limit: Double? = {
        guard let count = value("FNum") else { return nil }
        var best: Double?
        for index in 0..<Int(count) {
            guard let maximum = value("F\(index)Mx") else { continue }
            best = max(best ?? maximum, maximum)
        }
        return best
    }()

    func fanLimit() -> Double? { limit }

    /// 读一个键的数值；键不存在（驱动返回 0x84）或类型不认识时为 nil
    private func value(_ key: String) -> Double? {
        guard let read = read(key) else { return nil }
        switch read.type {
        case "flt " where read.bytes.count >= 4:
            return Double(read.bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: Float.self) })
        case "fpe2" where read.bytes.count >= 2:
            return Double((Int(read.bytes[0]) << 6) + (Int(read.bytes[1]) >> 2))
        case "ui8 " where read.bytes.count >= 1:
            return Double(read.bytes[0])
        default:
            return nil
        }
    }

    private func read(_ key: String) -> (type: String, bytes: [UInt8])? {
        var input = KeyData()
        var output = KeyData()
        input.key = Self.fourCharacterCode(key)
        input.command = Command.readKeyInfo.rawValue
        guard call(&input, &output) == kIOReturnSuccess, output.result == 0 else { return nil }
        // 读键值会把输出结构里的键信息覆盖掉，类型要先存下来
        let keyInfo = output.keyInfo
        input.keyInfo.dataSize = keyInfo.dataSize
        input.command = Command.readBytes.rawValue
        guard call(&input, &output) == kIOReturnSuccess, output.result == 0 else { return nil }
        let bytes = withUnsafeBytes(of: output.bytes) { Array($0) }
        return (Self.fourCharacterString(keyInfo.dataType), bytes)
    }

    private func call(_ input: inout KeyData, _ output: inout KeyData) -> kern_return_t {
        let size = MemoryLayout<KeyData>.stride
        var outputSize = size
        return IOConnectCallStructMethod(connection, 2, &input, size, &output, &outputSize)
    }

    /// 四个字符的键名转成 32 位整数
    private static func fourCharacterCode(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    /// 32 位整数还原成四个字符的类型名，例如 "flt "
    private static func fourCharacterString(_ value: UInt32) -> String {
        let characters = [24, 16, 8, 0].compactMap { shift -> Character? in
            let code = UInt8((value >> UInt32(shift)) & 0xff)
            return code > 0 ? Character(UnicodeScalar(code)) : nil
        }
        return String(characters)
    }
}
