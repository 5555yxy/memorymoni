import AppKit
import SwiftUI

// MARK: - 配色

enum MemorySegment: CaseIterable, Identifiable {
    case app, wired, compressed, cached, free

    var id: Self { self }

    var nsColor: NSColor {
        switch self {
        case .app: return NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1)
        case .wired: return NSColor(srgbRed: 0.75, green: 0.35, blue: 0.95, alpha: 1)
        case .compressed: return NSColor(srgbRed: 1.00, green: 0.62, blue: 0.04, alpha: 1)
        case .cached: return NSColor(srgbRed: 0.56, green: 0.56, blue: 0.58, alpha: 0.8)
        case .free: return NSColor.labelColor.withAlphaComponent(0.13)
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    func value(of stats: MemoryStats) -> UInt64 {
        switch self {
        case .app: return stats.app
        case .wired: return stats.wired
        case .compressed: return stats.compressed
        case .cached: return stats.cached
        case .free: return stats.free
        }
    }
}

enum Palette {
    static let warning = Color(red: 1.00, green: 0.62, blue: 0.04)
    static let critical = Color(red: 1.00, green: 0.27, blue: 0.23)

    // 趋势图配色
    static let cpu = Color(nsColor: .systemTeal)
    static let gpu = Color(nsColor: .systemPurple)
    static let diskRead = Color(nsColor: .systemOrange)
    static let diskWrite = Color(nsColor: .systemPink)
    static let netDown = Color(nsColor: .systemIndigo)
    static let netUp = Color(nsColor: .systemGreen)
    /// 每核心视图里能效核的柱子
    static let coreEfficiency = Color(nsColor: .systemGreen)
    /// 风扇转速曲线：用内存曲线换下来的蓝色
    static let fan = MemorySegment.app.color
    /// 整机功耗曲线
    static let power = Color(nsColor: .systemYellow)
    /// 所有趋势图区域的底色：稍深的灰，占比更容易看清，各卡片保持一致
    static let chartBackdrop = Color.black.opacity(0.07)
}

// MARK: - 主视图

/// 界面尺寸。AppDelegate 用同一组常量算窗口位置，界面和窗口不会错位
enum HUDMetrics {
    static let padding: CGFloat = 9
    static let ringSize: CGFloat = 70
    static let detailWidth: CGFloat = 182
    static let detailSpacing: CGFloat = 14
    /// 小锁徽章的直径，以及它和圆环的间距。
    /// 间距要盖过圆环到圆球边缘的那圈留白，收起态小锁才整个落在圆球外侧
    static let lockSize: CGFloat = 18
    static let lockSpacing: CGFloat = 14

    /// 收起态圆形悬浮球的边长
    static var ringBox: CGFloat { ringSize + padding * 2 }
    /// 展开态圆环左边留给小锁的那一列
    static var lockColumn: CGFloat { lockSize + lockSpacing }
    /// 展开态内容宽度：小锁 + 圆环 + 图例
    static var expandedWidth: CGFloat { contentWidth(detail: detailWidth) }
    /// 详细页宽度可变时的展开态内容宽度：小锁 + 圆环 + 间隔 + 详细页
    static func contentWidth(detail: CGFloat) -> CGFloat { lockColumn + ringSize + detailSpacing + detail }

    /// 横条面板：内容宽 149（展开面板内容宽度的一半），横条内容高 30
    static let barWidth: CGFloat = 149
    static let barHeight: CGFloat = 30
    /// 横条面板收起态窗口的宽高（含四周留白）
    static var barWindowWidth: CGFloat { barWidth + padding * 2 }
    static var barWindowHeight: CGFloat { barHeight + padding * 2 }
    /// 横条面板的圆角：收起和展开一致，展开时不会跳变
    static let barCornerRadius: CGFloat = 8
}

struct HUDView: View {
    @ObservedObject var vm: MemoryViewModel

    var body: some View {
        Group {
            if vm.hudStyle == .bar {
                BarHUDView(vm: vm)
            } else {
                ringLayout
            }
        }
    }

    /// 圆环面板：收起态是一颗圆球，展开时详情在圆环一侧，下面是趋势图和进程列表
    private var ringLayout: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 0) {
                // 靠右时详情放到圆环左边，圆环留在原位
                if vm.isExpanded, vm.expandsLeft {
                    details
                        .transition(.opacity)
                    gap(HUDMetrics.detailSpacing)
                }

                // 小锁只在展开面板里显示
                if vm.isExpanded {
                    lockBadge
                        .transition(.opacity)
                    gap(HUDMetrics.lockSpacing)
                }

                ringColumn

                if vm.isExpanded, !vm.expandsLeft {
                    gap(HUDMetrics.detailSpacing)
                    details
                        .transition(.opacity)
                }
            }

            if vm.isExpanded {
                trendSection
                    .transition(.opacity)
            }

            if vm.isExpanded, vm.processMetric != nil || vm.showsGPUDetail || vm.showsFanPowerDetail {
                Group {
                    if vm.showsFanPowerDetail {
                        FanPowerPanel(stats: vm.system, recorder: vm.trendRecorder, window: vm.trendWindow)
                            .frame(width: HUDMetrics.contentWidth(detail: vm.ringDetailWidth))
                    } else if vm.showsGPUDetail {
                        GPUDetailPanel(stats: vm.system, processes: vm.gpuProcesses)
                            .frame(width: HUDMetrics.contentWidth(detail: vm.ringDetailWidth))
                    } else {
                        processSection
                    }
                }
                .transition(.opacity)
            }
        }
        .padding(HUDMetrics.padding)
        .fixedSize()
    }

    private func gap(_ width: CGFloat) -> some View {
        Color.clear.frame(width: width, height: 1)
    }

    // MARK: 圆环与指标

    /// 圆环下面不再放当前值：展开态的数字都在趋势卡片上
    private var ringColumn: some View {
        RingView(stats: vm.stats)
            .frame(width: HUDMetrics.ringSize, height: HUDMetrics.ringSize)
    }

    /// 小锁在圆环左边，垂直居中
    private var lockBadge: some View {
        LockBadge(locked: vm.isLocked)
            .frame(width: HUDMetrics.lockSize, height: HUDMetrics.ringSize, alignment: .center)
    }

    // MARK: 图例

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text("剩余 \(ByteFormat.number(vm.stats.remaining)) / \(ByteFormat.whole(vm.stats.total)) GB")
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Spacer(minLength: 6)
                PressurePill(level: vm.stats.pressure)
            }
            .frame(height: 18)

            // 六项排成两列三行，整块高度和右边的圆环差不多
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    LegendItem(color: MemorySegment.app.color, name: "应用", value: ByteFormat.gb(vm.stats.app))
                    LegendItem(color: MemorySegment.compressed.color, name: "压缩", value: ByteFormat.gb(vm.stats.compressed))
                    LegendItem(color: MemorySegment.free.color, name: "空闲", value: ByteFormat.gb(vm.stats.free))
                }
                VStack(alignment: .leading, spacing: 3) {
                    LegendItem(color: MemorySegment.wired.color, name: "联动", value: ByteFormat.gb(vm.stats.wired))
                    LegendItem(color: MemorySegment.cached.color, name: "缓存", value: ByteFormat.gb(vm.stats.cached))
                    LegendItem(color: .clear, name: "交换区", value: ByteFormat.gb(vm.stats.swapUsed))
                }
            }
        }
        .frame(width: vm.ringDetailWidth)
    }

    // MARK: 进程

    private var processSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("占用最高")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text(processMetricTitle(vm.processMetric ?? .memory))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            ForEach(vm.processes) { process in
                ProcessRow(process: process, metric: vm.processMetric ?? .memory)
            }
        }
        .frame(width: HUDMetrics.contentWidth(detail: vm.ringDetailWidth))
    }

    // MARK: 趋势

    /// 四行小图：内存占满一行，CPU/GPU、磁盘读/写、网络上下行各占半行
    private var trendSection: some View {
        VStack(spacing: 6) {
            TrendCard(
                label: "内存",
                value: ByteFormat.gb(vm.stats.used),
                recorder: vm.trendRecorder,
                series: .memory,
                window: vm.trendWindow,
                range: 0...Double(max(vm.stats.total, 1)),
                color: MemorySegment.compressed.color,
                chartHeight: 36,
                liveFormat: { ByteFormat.gb(UInt64($0)) },
                bands: [
                    TrendBand(series: .memoryApp, color: MemorySegment.app.nsColor),
                    TrendBand(series: .memoryWired, color: MemorySegment.wired.nsColor),
                    TrendBand(series: .memoryCompressed, color: MemorySegment.compressed.nsColor)
                ],
                action: { vm.toggleProcessMetric(.memory) },
                selected: vm.processMetric == .memory
            )
            FanPowerCard(fanValue: fanText, powerValue: powerText, recorder: vm.trendRecorder, window: vm.trendWindow, action: { vm.showsFanPowerDetail.toggle() }, selected: vm.showsFanPowerDetail)
            HStack(spacing: 6) {
                cpuCard
                GPUTrendCard(vm: vm)
            }
            DualTrendCard(label: "磁盘", upValue: rateText(vm.disk?.read), downValue: rateText(vm.disk?.write), recorder: vm.trendRecorder, upSeries: .diskRead, downSeries: .diskWrite, window: vm.trendWindow, upColor: Palette.diskRead, downColor: Palette.diskWrite, upPrefix: "读 ", downPrefix: "写 ", action: { vm.toggleProcessMetric(.disk) }, selected: vm.processMetric == .disk)
            DualTrendCard(label: "网络", upValue: rateText(vm.network.up), downValue: rateText(vm.network.down), recorder: vm.trendRecorder, upSeries: .netUp, downSeries: .netDown, window: vm.trendWindow, upColor: Palette.netUp, downColor: Palette.netDown, action: { vm.toggleProcessMetric(.network) }, selected: vm.processMetric == .network)
        }
        .frame(width: HUDMetrics.contentWidth(detail: vm.ringDetailWidth))
        .transition(.opacity)
    }

    /// CPU 卡片：总占用或每个核心，由右键菜单切换
    private var cpuCard: some View {
        CPUTrendCard(vm: vm)
    }

    /// 风扇转速（rpm）：读不到时显示占位横线
    private var fanText: String {
        vm.system.fanSpeed.map { String(format: "%.0f", $0) } ?? "—"
    }

    /// 整机功耗：读不到时显示占位横线
    private var powerText: String {
        vm.system.systemPower.map { String(format: "%.1f W", $0) } ?? "—"
    }

    private func percentText(_ ratio: Double?) -> String {
        ratio.map { ByteFormat.percent($0) + "%" } ?? "—"
    }

}

// MARK: - 横条面板

/// 横条面板：收起态是一条横条（上边剩余内存和压力，下边彩色内存占用条），
/// 向下展开一条窄的详细页；向下空间不够时详细页改到横条上方
struct BarHUDView: View {
    @ObservedObject var vm: MemoryViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if vm.isExpanded, vm.expandsUp {
                detailPage
            }
            bar
            if vm.isExpanded, !vm.expandsUp {
                detailPage
            }
        }
        .padding(HUDMetrics.padding)
        // 收起态窗口始终是横条那么宽：详细页调宽只影响展开态，缩略面板大小不变
        .frame(width: vm.isExpanded ? max(HUDMetrics.barWindowWidth, vm.barDetailWidth + HUDMetrics.padding * 2) : HUDMetrics.barWindowWidth)
    }

    /// 收起态的横条
    private var bar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("剩余 \(ByteFormat.number(vm.stats.remaining)) GB · \(Int((vm.stats.remainingRatio * 100).rounded()))%")
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                PressurePill(level: vm.stats.pressure)
            }
            .frame(height: 18)

            MemoryBar(stats: vm.stats)
                .frame(height: 8)
        }
        // 展开时横条跟着详细页一起变宽；收起态始终是原来的宽度，缩略图大小不变
        .frame(width: vm.isExpanded ? max(HUDMetrics.barWidth, vm.barDetailWidth) : HUDMetrics.barWidth, height: HUDMetrics.barHeight, alignment: .top)
    }

    /// 窄条详细页：内容比可用空间高时可滚动
    private var detailPage: some View {
        ScrollView(.vertical) {
            detailContent
                .frame(width: vm.barDetailWidth, alignment: .leading)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: BarDetailHeightKey.self, value: proxy.size.height)
                    }
                )
        }
        .scrollIndicators(.hidden)
        .frame(width: vm.barDetailWidth, height: vm.barDetailHeight)
        .onPreferenceChange(BarDetailHeightKey.self) { vm.setBarContentHeight($0) }
    }

    /// 详细页内容：内存分段、内存趋势、CPU、GPU、磁盘、网络、进程列表，单列排下来
    private var detailContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("内存")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                LockBadge(locked: vm.isLocked)
            }
            .frame(height: HUDMetrics.lockSize)

            VStack(alignment: .leading, spacing: 3) {
                LegendItem(color: MemorySegment.app.color, name: "应用", value: ByteFormat.gb(vm.stats.app))
                LegendItem(color: MemorySegment.wired.color, name: "联动", value: ByteFormat.gb(vm.stats.wired))
                LegendItem(color: MemorySegment.compressed.color, name: "压缩", value: ByteFormat.gb(vm.stats.compressed))
                LegendItem(color: MemorySegment.cached.color, name: "缓存", value: ByteFormat.gb(vm.stats.cached))
                LegendItem(color: MemorySegment.free.color, name: "空闲", value: ByteFormat.gb(vm.stats.free))
                LegendItem(color: .clear, name: "交换区", value: ByteFormat.gb(vm.stats.swapUsed))
            }

            TrendCard(
                label: "内存",
                value: ByteFormat.gb(vm.stats.used),
                recorder: vm.trendRecorder,
                series: .memory,
                window: vm.trendWindow,
                range: 0...Double(max(vm.stats.total, 1)),
                color: MemorySegment.compressed.color,
                chartHeight: 36,
                liveFormat: { ByteFormat.gb(UInt64($0)) },
                bands: [
                    TrendBand(series: .memoryApp, color: MemorySegment.app.nsColor),
                    TrendBand(series: .memoryWired, color: MemorySegment.wired.nsColor),
                    TrendBand(series: .memoryCompressed, color: MemorySegment.compressed.nsColor)
                ],
                action: { vm.toggleProcessMetric(.memory) },
                selected: vm.processMetric == .memory
            )

            FanPowerCard(fanValue: fanText, powerValue: powerText, recorder: vm.trendRecorder, window: vm.trendWindow, action: { vm.showsFanPowerDetail.toggle() }, selected: vm.showsFanPowerDetail)
            CPUTrendCard(vm: vm)
            GPUTrendCard(vm: vm)
            DualTrendCard(label: "磁盘", upValue: rateText(vm.disk?.read), downValue: rateText(vm.disk?.write), recorder: vm.trendRecorder, upSeries: .diskRead, downSeries: .diskWrite, window: vm.trendWindow, upColor: Palette.diskRead, downColor: Palette.diskWrite, valueWidth: 54, valueSize: 8, upPrefix: "读 ", downPrefix: "写 ", action: { vm.toggleProcessMetric(.disk) }, selected: vm.processMetric == .disk, headerSpacing: 4)
            DualTrendCard(label: "网络", upValue: rateText(vm.network.up), downValue: rateText(vm.network.down), recorder: vm.trendRecorder, upSeries: .netUp, downSeries: .netDown, window: vm.trendWindow, upColor: Palette.netUp, downColor: Palette.netDown, valueWidth: 54, valueSize: 8, action: { vm.toggleProcessMetric(.network) }, selected: vm.processMetric == .network, headerSpacing: 4)

            if vm.showsFanPowerDetail {
                FanPowerPanel(stats: vm.system, recorder: vm.trendRecorder, window: vm.trendWindow)
            } else if vm.showsGPUDetail {
                GPUDetailPanel(stats: vm.system, processes: vm.gpuProcesses, compact: true)
            } else if vm.processMetric != nil {
                processList
            }
        }
    }

    private var processList: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("占用最高")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text(processMetricTitle(vm.processMetric ?? .memory))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            ForEach(vm.processes) { process in
                ProcessRow(process: process, metric: vm.processMetric ?? .memory, compact: true)
            }
        }
    }

    /// 风扇转速（rpm）：读不到时显示占位横线
    private var fanText: String {
        vm.system.fanSpeed.map { String(format: "%.0f", $0) } ?? "—"
    }

    /// 整机功耗：读不到时显示占位横线
    private var powerText: String {
        vm.system.systemPower.map { String(format: "%.1f W", $0) } ?? "—"
    }

    private func percentText(_ ratio: Double?) -> String {
        ratio.map { ByteFormat.percent($0) + "%" } ?? "—"
    }

    private func rateText(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond else { return "—" }
        return ByteFormat.rateValue(bytesPerSecond) + " " + ByteFormat.rateUnit(bytesPerSecond)
    }
}

/// 进程列表右侧的指标名
private func processMetricTitle(_ metric: ProcessSampler.Metric) -> String {
    switch metric {
    case .memory: return "内存占用"
    case .cpu: return "CPU 占用"
    case .disk: return "磁盘读写"
    case .network: return "网络占用"
    case .gpu: return "GPU 占用"
    }
}

/// CPU 卡片：显示总占用还是每个核心由右键菜单切换；点卡片把进程列表切到 CPU 排行。圆环面板和横条面板共用
struct CPUTrendCard: View {
    @ObservedObject var vm: MemoryViewModel

    var body: some View {
        TrendCard(
            label: vm.cpuShowsCores ? "CPU 核心" : "CPU",
            value: vm.system.cpuUsage.map { ByteFormat.percent($0) + "%" } ?? "—",
            recorder: vm.trendRecorder,
            series: .cpu,
            window: vm.trendWindow,
            range: 0...1,
            color: Palette.cpu,
            chartHeight: 18,
            liveFormat: { ByteFormat.percent($0) + "%" },
            customChart: vm.cpuShowsCores ? AnyView(CoreBars(recorder: vm.trendRecorder)) : nil,
            action: { vm.toggleProcessMetric(.cpu) },
            selected: vm.processMetric == .cpu
        )
    }
}

/// GPU 卡片：点一下在底部显示或收起 GPU 详情。圆环面板和横条面板共用
struct GPUTrendCard: View {
    @ObservedObject var vm: MemoryViewModel

    var body: some View {
        TrendCard(
            label: "GPU",
            value: vm.system.gpuUsage.map { ByteFormat.percent($0) + "%" } ?? "—",
            recorder: vm.trendRecorder,
            series: .gpu,
            window: vm.trendWindow,
            range: 0...1,
            color: Palette.gpu,
            chartHeight: 18,
            liveFormat: { ByteFormat.percent($0) + "%" },
            action: { vm.showsGPUDetail.toggle() },
            selected: vm.showsGPUDetail
        )
    }

}

/// GPU 详情：点 GPU 卡片后在底部显示。渲染器和分块器两个计算单元各自的利用率，以及显存已用 / 已分配
struct GPUDetailPanel: View {
    let stats: SystemStats
    /// GPU 占用最高的软件
    var processes: [ProcItem] = []
    /// 窄面板：进程数放到数值下面一行
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("GPU 详情")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 6)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            meter("渲染", ratio: stats.gpuRenderer, text: percentText(stats.gpuRenderer))
            meter("分块", ratio: stats.gpuTiler, text: percentText(stats.gpuTiler))
            meter("显存", ratio: memoryRatio, text: memoryText)
            meter("帧率", ratio: fpsRatio, text: fpsText)

            if !processes.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("占用最高")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Text("GPU 占用")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    ForEach(processes) { process in
                        ProcessRow(process: process, metric: .gpu, compact: compact)
                    }
                }
                .padding(.top, 3)
            }
        }
    }

    /// 标题右边的说明：型号和启用的核心数，读不到的不写
    private var subtitle: String {
        var parts: [String] = []
        if let model = stats.gpuModel, !model.isEmpty { parts.append(model) }
        if let cores = stats.gpuCoreCount { parts.append("\(cores) 核") }
        return parts.joined(separator: " · ")
    }

    private var memoryRatio: Double? {
        guard let used = stats.gpuMemoryInUse, let allocated = stats.gpuMemoryAllocated, allocated > 0 else { return nil }
        return Double(used) / Double(allocated)
    }

    private var memoryText: String {
        guard let used = stats.gpuMemoryInUse else { return "—" }
        return ByteFormat.memory(used)
    }

    /// 帧率条按每秒 120 帧满格
    private var fpsRatio: Double? {
        stats.fps.map { $0 / 120 }
    }

    private var fpsText: String {
        guard let fps = stats.fps else { return "—" }
        return String(format: "%.0f FPS", fps)
    }

    private func percentText(_ ratio: Double?) -> String {
        guard let ratio else { return "—" }
        return ByteFormat.percent(ratio) + "%"
    }

    /// 一行指标：左边名字，中间一条按比例填充的横条，右边数值
    private func meter(_ name: String, ratio: Double?, text: String) -> some View {
        HStack(spacing: 7) {
            Text(name)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .leading)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Palette.chartBackdrop)
                    Capsule()
                        .fill(Palette.gpu)
                        .frame(width: proxy.size.width * min(max(ratio ?? 0, 0), 1))
                }
            }
            .frame(height: 6)

            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 76, alignment: .trailing)
        }
        .frame(height: 14)
    }
}

/// 详细页内容的高度：量出来交给窗口层决定窗口多高
private struct BarDetailHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 彩色内存占用条：每类内存一个矩形，按比例排满整条，两端圆角
private struct MemoryBar: NSViewRepresentable {
    let stats: MemoryStats

    func makeNSView(context: Context) -> MemoryBarView {
        MemoryBarView()
    }

    func updateNSView(_ view: MemoryBarView, context: Context) {
        view.update(values: MemorySegment.allCases.map { $0.value(of: stats) }, total: stats.total)
    }
}

private final class MemoryBarView: NSView {
    private let shapes: [CAShapeLayer]
    private var ranges: [(start: Double, end: Double)]

    override init(frame frameRect: NSRect) {
        shapes = MemorySegment.allCases.map { _ in
            let shape = CAShapeLayer()
            shape.fillColor = nil
            return shape
        }
        ranges = Array(repeating: (start: 0.0, end: 0.0), count: shapes.count)
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerRadius = 3
        shapes.forEach { layer?.addSublayer($0) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var values: [UInt64] = []
    private var total: UInt64 = 0

    func update(values: [UInt64], total: UInt64) {
        self.values = values
        self.total = total
        apply(animated: true)
    }

    override func layout() {
        super.layout()
        apply(animated: false)
    }

    /// 按当前数值和尺寸重画各段。视图还没排版、尺寸为 0 时先跳过，等 layout 再画
    private func apply(animated: Bool) {
        let width = bounds.width
        guard width > 1, bounds.height > 0.5 else { return }

        var colors: [CGColor] = []
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colors = MemorySegment.allCases.map(\.nsColor.cgColor)
        }
        // 段与段之间留 1pt 的缝
        let gap = 1 / Double(width)

        var cursor = 0.0
        for (index, shape) in shapes.enumerated() {
            let fraction = index < values.count && total > 0 ? Double(values[index]) / Double(total) : 0
            var start = cursor + gap / 2
            var end = cursor + fraction - gap / 2
            if fraction <= gap {
                // 太短的段不留缝
                start = cursor
                end = cursor + fraction
            }
            cursor += fraction

            let old = ranges[index]
            let changed = abs(old.start - start) > 0.0005 || abs(old.end - end) > 0.0005
            ranges[index] = (start, end)

            let path = path(start: start, end: end)
            if animated, changed, let from = shape.presentation()?.path ?? shape.path {
                let animation = CABasicAnimation(keyPath: "path")
                animation.fromValue = from
                animation.toValue = path
                animation.duration = 0.6
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                shape.add(animation, forKey: "path")
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shape.fillColor = colors[index]
            shape.frame = bounds
            shape.path = path
            CATransaction.commit()
        }
    }

    private func path(start: Double, end: Double) -> CGPath {
        let path = CGMutablePath()
        path.addRect(CGRect(
            x: start * bounds.width,
            y: 0,
            width: max(0, (end - start) * bounds.width),
            height: bounds.height
        ))
        return path
    }
}

// MARK: - 圆环

/// 圆环上按比例显示各类内存的分布，环内显示已用百分比和数值
struct RingView: View {
    let stats: MemoryStats

    private var valueColor: Color {
        switch stats.pressure {
        case .normal: return .primary
        case .warning: return Palette.warning
        case .critical: return Palette.critical
        }
    }

    var body: some View {
        ZStack {
            DistributionRing(stats: stats, lineWidth: 7)

            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(ByteFormat.number(stats.remaining))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                    Text("GB")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)

                Text("剩余 \(Int((stats.remainingRatio * 100).rounded()))%")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(valueColor)
            .frame(width: 48)
        }
    }
}

/// 每段内存是一个整圆路径上的 strokeStart/strokeEnd 区间，
/// 变化时用 CoreAnimation 原生动画过渡，刷新时不逐帧重绘
private struct DistributionRing: NSViewRepresentable {
    let stats: MemoryStats
    let lineWidth: CGFloat

    func makeNSView(context: Context) -> DistributionRingView {
        DistributionRingView(lineWidth: lineWidth)
    }

    func updateNSView(_ view: DistributionRingView, context: Context) {
        view.update(
            values: MemorySegment.allCases.map { $0.value(of: stats) },
            total: stats.total
        )
    }
}

private final class DistributionRingView: NSView {
    private let lineWidth: CGFloat
    private let shapes: [CAShapeLayer]
    private var ranges: [(start: Double, end: Double)]
    private var gapFraction: Double = 0.008

    init(lineWidth: CGFloat) {
        self.lineWidth = lineWidth
        shapes = MemorySegment.allCases.map { _ in
            let shape = CAShapeLayer()
            shape.fillColor = nil
            shape.lineWidth = lineWidth
            shape.lineCap = .butt
            shape.strokeStart = 0
            shape.strokeEnd = 0
            return shape
        }
        ranges = Array(repeating: (start: 0.0, end: 0.0), count: shapes.count)
        super.init(frame: .zero)
        wantsLayer = true
        shapes.forEach { layer?.addSublayer($0) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(values: [UInt64], total: UInt64) {
        var colors: [CGColor] = []
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colors = MemorySegment.allCases.map(\.nsColor.cgColor)
        }

        var cursor = 0.0
        for (index, shape) in shapes.enumerated() where index < values.count {
            shape.strokeColor = colors[index]

            let fraction = total > 0 ? Double(values[index]) / Double(total) : 0
            var start = cursor + gapFraction / 2
            var end = cursor + fraction - gapFraction / 2
            if fraction <= gapFraction {
                // 太短的段不留间隙
                start = cursor
                end = cursor + fraction
            }
            cursor += fraction

            let old = ranges[index]
            if abs(old.start - start) < 0.0005, abs(old.end - end) < 0.0005 { continue }

            let presentation = shape.presentation()
            let startAnimation = CABasicAnimation(keyPath: "strokeStart")
            startAnimation.fromValue = presentation?.strokeStart ?? CGFloat(old.start)
            startAnimation.toValue = start
            let endAnimation = CABasicAnimation(keyPath: "strokeEnd")
            endAnimation.fromValue = presentation?.strokeEnd ?? CGFloat(old.end)
            endAnimation.toValue = end
            for animation in [startAnimation, endAnimation] {
                animation.duration = 0.6
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            }

            shape.strokeStart = start
            shape.strokeEnd = end
            shape.add(startAnimation, forKey: "start")
            shape.add(endAnimation, forKey: "end")
            ranges[index] = (start, end)
        }
    }

    override func layout() {
        super.layout()

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = max(0, (min(bounds.width, bounds.height) - lineWidth) / 2)
        guard radius > 0 else { return }

        let path = CGMutablePath()
        // 视图坐标 y 轴向上：角度递减即视觉上的顺时针，从 12 点方向开始
        path.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        gapFraction = 1.5 / (2 * Double.pi * Double(radius))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in shapes {
            shape.frame = bounds
            shape.path = path
        }
        CATransaction.commit()
    }
}

// MARK: - 趋势图

/// 一张趋势小图：上方是标签和当前值，下方是折线
struct TrendCard: View {
    let label: String
    let value: String
    let recorder: TrendRecorder
    let series: TrendRecorder.Series
    let window: TimeInterval
    /// 固定量程；nil 表示按窗口内峰值自动缩放
    let range: ClosedRange<Double>?
    let color: Color
    /// 折线区高度：内存图 36，其余 18
    var chartHeight: CGFloat = 18
    /// 给了格式就按采样频率实时显示最新一点；不给就用界面每秒刷新的 value
    var liveFormat: ((Double) -> String)?
    /// 给了就替换掉折线（例如每个核心的占用）；不给就画折线
    var customChart: AnyView?
    /// 背景分层：给了就按从下到上的顺序画色块（内存图用），不给就画曲线下方的浅色填充
    var bands: [TrendBand] = []
    /// 点了这张卡片要做什么（切换进程排行）；不给就不可点
    var action: (() -> Void)?
    /// 是不是当前排行依据：选中时底色加深，并用指标色描边
    var selected: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 2) {
                // 标题前的小圆点：和曲线同色，和风扇、功耗卡片保持一致
                HStack(spacing: 3) {
                    Circle()
                        .fill(color)
                        .frame(width: 5, height: 5)
                    Text(label)
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 2)
                if let liveFormat {
                    LiveValue(recorder: recorder, series: series, format: liveFormat)
                        .frame(width: 48, height: 11)
                } else {
                    Text(value)
                        .font(.system(size: 9, weight: .medium))
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }

            if let customChart {
                customChart
                    .frame(height: chartHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Palette.chartBackdrop)
                    )
            } else {
                TrendChart(recorder: recorder, series: series, window: window, range: range, color: color, bands: bands)
                    .frame(height: chartHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Palette.chartBackdrop)
                    )
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(selected ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(color.opacity(selected ? 0.6 : 0), lineWidth: 1)
        )
        .contentShape(Rectangle())
        // 没给动作就不挂手势：空手势会把点击吃掉，卡片外层的手势就收不到了
        .gesture(action.map { handler in TapGesture().onEnded { handler() } })
    }
}

/// 实时数值：自己按采样频率去读最新一点，和折线末端保持一致
private struct LiveValue: NSViewRepresentable {
    let recorder: TrendRecorder
    let series: TrendRecorder.Series
    let format: (Double) -> String

    func makeNSView(context: Context) -> LiveValueView {
        let view = LiveValueView()
        view.configure(recorder: recorder, series: series, format: format)
        return view
    }

    func updateNSView(_ view: LiveValueView, context: Context) {
        view.configure(recorder: recorder, series: series, format: format)
    }
}

private final class LiveValueView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var recorder: TrendRecorder?
    private var series: TrendRecorder.Series = .cpu
    private var format: (Double) -> String = { String($0) }
    private var timer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .monospacedDigitSystemFont(ofSize: 9, weight: .medium)
        label.alignment = .right
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .labelColor
        addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 不参与点击命中：点数值区要落到卡片上
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    deinit {
        timer?.invalidate()
    }

    func configure(recorder: TrendRecorder, series: TrendRecorder.Series, format: @escaping (Double) -> String) {
        self.recorder = recorder
        self.series = series
        self.format = format

        if timer == nil {
            let timer = Timer(timeInterval: TrendRecorder.sampleInterval, repeats: true) { [weak self] _ in
                self?.refresh()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        refresh()
    }

    private func refresh() {
        let latest = recorder?.values(for: series, limit: 1).first
        label.stringValue = latest.map(format) ?? "—"
    }

    override func layout() {
        super.layout()
        label.frame = bounds
    }
}

/// 趋势图背景里的一层：数据来源和颜色，按从下到上的顺序堆叠
struct TrendBand {
    let series: TrendRecorder.Series
    let color: NSColor
}

/// 一段折线及其填充：线从第一个点画到最后一个点，填充封到基线
private func appendSegment(_ points: [CGPoint], baseline: CGFloat, line: CGMutablePath, area: CGMutablePath) {
    guard let first = points.first, let last = points.last else { return }
    line.move(to: first)
    area.move(to: CGPoint(x: first.x, y: baseline))
    area.addLine(to: first)
    for point in points.dropFirst() {
        line.addLine(to: point)
        area.addLine(to: point)
    }
    area.addLine(to: CGPoint(x: last.x, y: baseline))
    area.closeSubpath()
}

/// 长窗口里相邻两点间隔超过这个值就断开：正常间隔是一格（window / maxPoints），
/// 空格或睡眠留下的空洞不该连成一条假直线
private func longGapThreshold(window: TimeInterval, maxPoints: Int) -> TimeInterval {
    window / Double(maxPoints) * 1.5 + LongHistory.bucketInterval
}

/// 长窗口里一个点落在图上的横向位置：0 是窗口左端（一小时前），1 是右端（现在）
private func longPosition(time: TimeInterval, now: TimeInterval, window: TimeInterval) -> Double {
    min(max((time - (now - window)) / window, 0), 1)
}

/// 折线用 CoreAnimation 画。视图自己按采样频率去读历史，
/// 文字仍由界面每秒刷新，两边互不拖累
private struct TrendChart: NSViewRepresentable {
    let recorder: TrendRecorder
    let series: TrendRecorder.Series
    let window: TimeInterval
    let range: ClosedRange<Double>?
    let color: Color
    /// 背景分层：给了就画色块，不给就画曲线下方的浅色填充
    var bands: [TrendBand] = []

    func makeNSView(context: Context) -> TrendChartView {
        let view = TrendChartView()
        view.configure(recorder: recorder, series: series, window: window, range: range, color: color, bands: bands)
        return view
    }

    func updateNSView(_ view: TrendChartView, context: Context) {
        view.configure(recorder: recorder, series: series, window: window, range: range, color: color, bands: bands)
    }
}

private final class TrendChartView: NSView {
    private let line = CAShapeLayer()
    private let area = CAShapeLayer()
    /// 背景分层用的色块：最多三段（内存图的应用 / 联动 / 压缩）
    private let bandLayers = [CAShapeLayer(), CAShapeLayer(), CAShapeLayer()]
    private var bands: [TrendBand] = []

    private var recorder: TrendRecorder?
    private var series: TrendRecorder.Series = .cpu
    private var trendWindow: TimeInterval = 10
    private var limit = 50
    private var range: ClosedRange<Double>?
    private var color = NSColor.systemBlue
    /// 自动量程的上限：峰值回落时慢慢跟着降，避免整条线上下乱跳
    private var smoothedUpper: Double = 0
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        area.strokeColor = nil
        layer?.addSublayer(area)

        // 背景分层的色块垫在折线下面
        for shape in bandLayers {
            shape.strokeColor = nil
            layer?.addSublayer(shape)
        }

        line.fillColor = nil
        line.lineWidth = 1.25
        line.lineJoin = .round
        line.lineCap = .round
        layer?.addSublayer(line)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    func configure(recorder: TrendRecorder, series: TrendRecorder.Series, window: TimeInterval, range: ClosedRange<Double>?, color: Color, bands: [TrendBand]) {
        self.recorder = recorder
        self.series = series
        self.trendWindow = window
        self.limit = TrendRecorder.pointCount(for: window)
        self.range = range
        self.color = NSColor(color)
        self.bands = bands

        // 短窗口与采样同频：每采到一个点就重画一次。
        // 长窗口每 1 秒重画一次就够：长时历史每 2 秒才多一个点
        let interval = window > TrendRecorder.fastWindow ? 1.0 : TrendRecorder.sampleInterval
        if timer == nil || interval != timerInterval {
            timer?.invalidate()
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                guard self?.recorder?.isPaused != true else { return }
                self?.apply()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            timerInterval = interval
        }
        apply()
    }

    override func layout() {
        super.layout()
        apply()
    }

    private func apply() {
        let inset: CGFloat = 1
        let width = bounds.width - inset * 2
        let height = bounds.height - inset * 2
        guard width > 1, height > 1 else {
            line.path = nil
            area.path = nil
            for shape in bandLayers { shape.path = nil }
            return
        }

        // 长窗口读长时历史：按真实时间定位，点数压到每 pt 约 2 个；
        // 短窗口读 0.2 秒采样的快缓冲，按点数等距排
        let long = trendWindow > TrendRecorder.fastWindow
        let maxPoints = max(60, Int(width * 2))
        let now = Date().timeIntervalSince1970
        let times: [Double]
        let values: [Double]
        if long {
            (times, values) = recorder?.longHistory.values(for: series, window: trendWindow, maxPoints: maxPoints, now: now) ?? ([], [])
        } else {
            times = []
            values = recorder?.values(for: series, limit: limit) ?? []
        }
        guard values.count >= 2 else {
            line.path = nil
            area.path = nil
            for shape in bandLayers { shape.path = nil }
            return
        }

        let lower: Double
        let upper: Double
        if let range {
            lower = range.lowerBound
            upper = max(range.upperBound, lower + 1)
        } else {
            // 自动量程：按窗口内峰值缩放，最少 1 KB/s。
            // 量程太小时一点点波动就会被放大成锯齿
            lower = 0
            let peak = max(values.max() ?? 0, 1024)
            smoothedUpper = max(peak, smoothedUpper * 0.92)
            upper = max(smoothedUpper, 1)
        }

        let linePath = CGMutablePath()
        let areaPath = CGMutablePath()
        let gap = longGapThreshold(window: trendWindow, maxPoints: maxPoints)
        var segment: [CGPoint] = []
        var previousTime: TimeInterval = 0
        for (index, value) in values.enumerated() {
            let ratio = min(max((value - lower) / (upper - lower), 0), 1)
            let position = long
                ? longPosition(time: times[index], now: now, window: trendWindow)
                : Double(index) / Double(values.count - 1)
            let point = CGPoint(
                x: inset + width * CGFloat(position),
                y: inset + height * CGFloat(ratio)
            )
            if long {
                // 相邻两点隔得太远（睡眠、卡顿留下的空洞）就断开，不连成假的直线
                if index > 0, times[index] - previousTime > gap {
                    appendSegment(segment, baseline: inset, line: linePath, area: areaPath)
                    segment.removeAll(keepingCapacity: true)
                }
                previousTime = times[index]
            }
            segment.append(point)
        }
        appendSegment(segment, baseline: inset, line: linePath, area: areaPath)

        var stroke: CGColor?
        var fill: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            stroke = color.cgColor
            fill = color.withAlphaComponent(0.10).cgColor
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = bounds
        area.frame = bounds
        line.path = linePath
        line.strokeColor = stroke
        if bands.isEmpty {
            area.path = areaPath
            area.fillColor = fill
            for shape in bandLayers { shape.path = nil }
        } else {
            // 背景分层：按时间画堆叠面积，每层的高度是这段时间里该段的真实值。
            // 上一层叠在下一层上面，最上面一层的上边界就是总内存曲线
            area.path = nil
            var lowerValues: [Double] = []
            for (index, band) in bands.prefix(bandLayers.count).enumerated() {
                // 每一层和主曲线用同样的方式取数：长窗口读长时历史，短窗口读快缓冲
                let bandTimes: [Double]
                let bandValues: [Double]
                if long {
                    (bandTimes, bandValues) = recorder?.longHistory.values(for: band.series, window: trendWindow, maxPoints: maxPoints, now: now) ?? ([], [])
                } else {
                    bandTimes = []
                    bandValues = recorder?.values(for: band.series, limit: limit) ?? []
                }
                let upperValues = stacked(lower: lowerValues, upper: bandValues)
                bandLayers[index].frame = bounds
                bandLayers[index].path = bandPath(lower: lowerValues, upper: upperValues, times: bandTimes, limit: upper, long: long, maxPoints: maxPoints, now: now, width: width, height: height, inset: inset)
                // 各段颜色压到 20% 透明度：比其它卡片的 10% 深一点，分层更容易看清
                bandLayers[index].fillColor = band.color.withAlphaComponent(0.20).cgColor
                lowerValues = upperValues
            }
            for index in bands.count..<bandLayers.count {
                bandLayers[index].path = nil
            }
        }
        CATransaction.commit()
    }

    /// 这一层叠上去之后的上边界：逐点加上下面各层的累计值
    private func stacked(lower: [Double], upper: [Double]) -> [Double] {
        upper.enumerated().map { index, value in
            value + (index < lower.count ? lower[index] : 0)
        }
    }

    /// 一层的面积：上边界是这一层累计到的高度，下边界是下面各层累计的高度；长窗口里隔得太远的点断开
    private func bandPath(lower: [Double], upper: [Double], times: [Double], limit: Double, long: Bool, maxPoints: Int, now: TimeInterval, width: CGFloat, height: CGFloat, inset: CGFloat) -> CGPath? {
        guard upper.count >= 2 else { return nil }
        let path = CGMutablePath()
        let gap = longGapThreshold(window: trendWindow, maxPoints: maxPoints)
        var segment: [(top: CGPoint, bottom: CGPoint)] = []
        var previousTime: TimeInterval = 0
        for index in 0..<upper.count {
            let top = min(max(upper[index] / limit, 0), 1)
            let bottom = min(max((index < lower.count ? lower[index] : 0) / limit, 0), 1)
            let position = long
                ? longPosition(time: times[index], now: now, window: trendWindow)
                : Double(index) / Double(upper.count - 1)
            let x = inset + width * CGFloat(position)
            segment.append((CGPoint(x: x, y: inset + height * CGFloat(top)), CGPoint(x: x, y: inset + height * CGFloat(bottom))))
            if long {
                if index > 0, times[index] - previousTime > gap {
                    addBand(segment, to: path)
                    segment.removeAll(keepingCapacity: true)
                }
                previousTime = times[index]
            }
        }
        addBand(segment, to: path)
        return path
    }

    /// 一段面积：先沿上边界走，再沿下边界走回来，闭合
    private func addBand(_ points: [(top: CGPoint, bottom: CGPoint)], to path: CGMutablePath) {
        guard let first = points.first else { return }
        path.move(to: first.top)
        for point in points.dropFirst() { path.addLine(to: point.top) }
        for point in points.reversed() { path.addLine(to: point.bottom) }
        path.closeSubpath()
    }
}

// MARK: - 风扇与功耗

/// 风扇转速和整机功耗：同一个坐标系里的两条线，各自按上限换算成绝对高度
struct FanPowerCard: View {
    /// 两个数值的文字：由界面按刷新频率传进来
    let fanValue: String
    let powerValue: String
    let recorder: TrendRecorder
    let window: TimeInterval
    /// 图表区高度：内存图的四分之三
    var chartHeight: CGFloat = 27
    /// 点了这张卡片要做什么；不给就不可点
    var action: (() -> Void)?
    /// 是不是当前详情面板的来源：选中时底色加深，并用指标色描边
    var selected: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                item(color: Palette.fan, name: "风扇", value: fanValue)
                Spacer(minLength: 4)
                item(color: Palette.power, name: "功耗", value: powerValue)
            }

            FanPowerChart(recorder: recorder, window: window)
                .frame(height: chartHeight)
                .background(
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Palette.chartBackdrop)
                )
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(selected ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(Palette.fan.opacity(selected ? 0.6 : 0), lineWidth: 1)
        )
        .contentShape(Rectangle())
        // 没给动作就不挂手势：空手势会把点击吃掉，卡片外层的手势就收不到了
        .gesture(action.map { handler in TapGesture().onEnded { handler() } })
    }

    /// 一个色点加名称和数值
    private func item(color: Color, name: String, value: String) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Text(name)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
        }
    }
}

/// 风扇与功耗详情：点风扇功耗卡片后在底部显示。
/// 两个风扇各自的实际转速和目标转速、整机功耗的当前 / 峰值 / 平均、电池温度
struct FanPowerPanel: View {
    let stats: SystemStats
    let recorder: TrendRecorder
    let window: TimeInterval

    /// 功耗条形按曲线同样的上限画
    private static let powerLimit = 90.0

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("风扇与功耗")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)

            ForEach(Array(stats.fans.enumerated()), id: \.offset) { index, fan in
                meter("风扇 \(index + 1)", ratio: fan.speed / fanLimit, text: "\(Int(fan.speed)) / \(Int(fan.target))", color: Palette.fan)
            }
            meter("功耗", ratio: (stats.systemPower ?? 0) / Self.powerLimit, text: powerText, color: Palette.power)

            if let peak = powerStats.peak, let average = powerStats.average {
                Text("峰值 \(watts(peak)) · 平均 \(watts(average))")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if let temperature = stats.batteryTemperature {
                meter("电池", ratio: temperature / 60, text: String(format: "%.1f °C", temperature), color: Palette.warning)
            }
        }
    }

    /// 风扇条形按读到的转速上限；读不到时用 6800
    private var fanLimit: Double {
        max(stats.fanLimit ?? 6800, 1)
    }

    private var powerText: String {
        stats.systemPower.map { watts($0) } ?? "—"
    }

    /// 窗口内整机功耗的峰值和平均
    private var powerStats: (peak: Double?, average: Double?) {
        let values: [Double]
        if window > TrendRecorder.fastWindow {
            let now = Date().timeIntervalSince1970
            values = recorder.longHistory.values(for: .power, window: window, maxPoints: 300, now: now).values
        } else {
            values = recorder.values(for: .power, limit: TrendRecorder.pointCount(for: window))
        }
        guard !values.isEmpty else { return (nil, nil) }
        return (values.max(), values.reduce(0, +) / Double(values.count))
    }

    private func watts(_ value: Double) -> String {
        String(format: "%.1f W", value)
    }

    /// 一行指标：左边名字，中间一条按比例填充的横条，右边数值
    private func meter(_ name: String, ratio: Double?, text: String, color: Color) -> some View {
        HStack(spacing: 7) {
            Text(name)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Palette.chartBackdrop)
                    Capsule()
                        .fill(color)
                        .frame(width: proxy.size.width * min(max(ratio ?? 0, 0), 1))
                }
            }
            .frame(height: 6)

            Text(text)
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 76, alignment: .trailing)
        }
        .frame(height: 14)
    }
}

/// 风扇和功耗两条线画在同一个坐标系里：风扇按读到的转速上限换算，功耗固定按 90 W；
/// 功耗曲线下方带一块浅色填充，风扇只有线
private struct FanPowerChart: NSViewRepresentable {
    let recorder: TrendRecorder
    let window: TimeInterval

    func makeNSView(context: Context) -> FanPowerChartView {
        let view = FanPowerChartView()
        view.configure(recorder: recorder, window: window)
        return view
    }

    func updateNSView(_ view: FanPowerChartView, context: Context) {
        view.configure(recorder: recorder, window: window)
    }
}

private final class FanPowerChartView: NSView {
    private let fanLine = CAShapeLayer()
    private let powerArea = CAShapeLayer()
    private let powerLine = CAShapeLayer()

    private var recorder: TrendRecorder?
    private var trendWindow: TimeInterval = 10
    private var limit = 50
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        // 功耗曲线下面垫一块浅色填充：先加的层在下
        powerArea.strokeColor = nil
        layer?.addSublayer(powerArea)

        for shape in [fanLine, powerLine] {
            shape.fillColor = nil
            shape.lineWidth = 1.25
            shape.lineJoin = .round
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    func configure(recorder: TrendRecorder, window: TimeInterval) {
        self.recorder = recorder
        self.trendWindow = window
        self.limit = TrendRecorder.pointCount(for: window)

        // 短窗口与采样同频；长窗口每 1 秒重画一次就够
        let interval = window > TrendRecorder.fastWindow ? 1.0 : TrendRecorder.sampleInterval
        if timer == nil || interval != timerInterval {
            timer?.invalidate()
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                guard self?.recorder?.isPaused != true else { return }
                self?.apply()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            timerInterval = interval
        }
        apply()
    }

    override func layout() {
        super.layout()
        apply()
    }

    private func apply() {
        let inset: CGFloat = 1
        let width = bounds.width - inset * 2
        let height = bounds.height - inset * 2
        guard width > 1, height > 1 else {
            fanLine.path = nil
            powerLine.path = nil
            powerArea.path = nil
            return
        }

        let long = trendWindow > TrendRecorder.fastWindow
        let maxPoints = max(60, Int(width * 2))
        let now = Date().timeIntervalSince1970
        let fan = values(for: .fan, long: long, maxPoints: maxPoints, now: now)
        let power = values(for: .power, long: long, maxPoints: maxPoints, now: now)

        // 风扇按读到的上限；功耗固定 90 W
        let fanUpper = max(recorder?.fanLimit ?? 6800, 1)
        let powerUpper = 90.0
        let fanPaths = paths(for: fan, upper: fanUpper, long: long, maxPoints: maxPoints, now: now, width: width, height: height, inset: inset)
        let powerPaths = paths(for: power, upper: powerUpper, long: long, maxPoints: maxPoints, now: now, width: width, height: height, inset: inset)

        var fanStroke: CGColor?
        var powerStroke: CGColor?
        var powerFill: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            fanStroke = NSColor(Palette.fan).cgColor
            powerStroke = NSColor(Palette.power).cgColor
            powerFill = NSColor(Palette.power).withAlphaComponent(0.10).cgColor
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fanLine.frame = bounds
        powerArea.frame = bounds
        powerLine.frame = bounds
        fanLine.path = fanPaths.line
        fanLine.strokeColor = fanStroke
        powerLine.path = powerPaths.line
        powerLine.strokeColor = powerStroke
        powerArea.path = powerPaths.area
        powerArea.fillColor = powerFill
        CATransaction.commit()
    }

    /// 一条线的数据：长窗口读长时历史（带时间戳），短窗口读快缓冲
    private func values(for series: TrendRecorder.Series, long: Bool, maxPoints: Int, now: TimeInterval) -> (times: [Double], values: [Double]) {
        guard let recorder else { return ([], []) }
        if long {
            return recorder.longHistory.values(for: series, window: trendWindow, maxPoints: maxPoints, now: now)
        }
        return ([], recorder.values(for: series, limit: limit))
    }

    /// 按上限换算成绝对高度（值到顶就是上限），画成折线和它围成的区域；长窗口里隔得太远的点断开
    private func paths(for data: (times: [Double], values: [Double]), upper: Double, long: Bool, maxPoints: Int, now: TimeInterval, width: CGFloat, height: CGFloat, inset: CGFloat) -> (line: CGPath?, area: CGPath?) {
        guard data.values.count >= 2 else { return (nil, nil) }
        let line = CGMutablePath()
        let area = CGMutablePath()
        let gap = longGapThreshold(window: trendWindow, maxPoints: maxPoints)
        var segment: [CGPoint] = []
        var previousTime: TimeInterval = 0
        for (index, value) in data.values.enumerated() {
            let ratio = min(max(value / upper, 0), 1)
            let position = long
                ? longPosition(time: data.times[index], now: now, window: trendWindow)
                : Double(index) / Double(data.values.count - 1)
            let point = CGPoint(x: inset + width * CGFloat(position), y: inset + height * CGFloat(ratio))
            if long {
                if index > 0, data.times[index] - previousTime > gap {
                    appendSegment(segment, baseline: inset, line: line, area: area)
                    segment.removeAll(keepingCapacity: true)
                }
                previousTime = data.times[index]
            }
            segment.append(point)
        }
        appendSegment(segment, baseline: inset, line: line, area: area)
        return (line, area)
    }
}


// MARK: - 上下对称双线

/// 速率文字：还没有采样点时显示「—」
private func rateText(_ bytesPerSecond: Double?) -> String {
    guard let bytesPerSecond else { return "—" }
    return ByteFormat.rateValue(bytesPerSecond) + " " + ByteFormat.rateUnit(bytesPerSecond)
}

/// 上下对称的双线卡片：上边一条线（读 / 上行），下边一条线（写 / 下行），共用中线
struct DualTrendCard: View {
    let label: String
    /// 两个数值的文字：由界面按「刷新频率」传进来，不跟折线的采样频率走
    let upValue: String
    let downValue: String
    let recorder: TrendRecorder
    let upSeries: TrendRecorder.Series
    let downSeries: TrendRecorder.Series
    let window: TimeInterval
    let upColor: Color
    let downColor: Color
    /// 图表区高度：上下各占一半
    var chartHeight: CGFloat = 36
    /// 数值区宽度和字号：窄栏里两者都要收一点
    var valueWidth: CGFloat = 72
    var valueSize: CGFloat = 9
    /// 两个数值前的前缀：默认箭头，磁盘用「读」「写」
    var upPrefix: String = "↑ "
    var downPrefix: String = "↓ "
    /// 点了这张卡片要做什么（切换进程排行）；不给就不可点
    var action: (() -> Void)?
    /// 是不是当前排行依据：选中时底色加深，并用指标色描边
    var selected: Bool = false
    /// 表头各项之间的间隔：窄栏里收紧一点，卡片才不会被详细页裁掉右边
    var headerSpacing: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: headerSpacing) {
                Text(label)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 2)
                valueText(upPrefix + upValue, color: upColor)
                valueText(downPrefix + downValue, color: downColor)
            }

            DualTrendChart(recorder: recorder, upSeries: upSeries, downSeries: downSeries, window: window, upColor: upColor, downColor: downColor)
                .frame(height: chartHeight)
                .background(
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Palette.chartBackdrop)
                )
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(selected ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(upColor.opacity(selected ? 0.6 : 0), lineWidth: 1)
        )
        .contentShape(Rectangle())
        // 没给动作就不挂手势：空手势会把点击吃掉，卡片外层的手势就收不到了
        .gesture(action.map { handler in TapGesture().onEnded { handler() } })
    }

    /// 数值固定在块的左边缘：位数变化时前缀不跟着跳
    private func valueText(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: valueSize, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: valueWidth, height: 11, alignment: .leading)
    }
}

/// 上下对称的双线图：上边一条线朝上，下边一条线朝下，共用中线
private struct DualTrendChart: NSViewRepresentable {
    let recorder: TrendRecorder
    let upSeries: TrendRecorder.Series
    let downSeries: TrendRecorder.Series
    let window: TimeInterval
    let upColor: Color
    let downColor: Color

    func makeNSView(context: Context) -> DualTrendChartView {
        let view = DualTrendChartView()
        view.configure(recorder: recorder, up: upSeries, down: downSeries, window: window, upColor: upColor, downColor: downColor)
        return view
    }

    func updateNSView(_ view: DualTrendChartView, context: Context) {
        view.configure(recorder: recorder, up: upSeries, down: downSeries, window: window, upColor: upColor, downColor: downColor)
    }
}

private final class DualTrendChartView: NSView {
    private let baseline = CAShapeLayer()
    private let upArea = CAShapeLayer()
    private let downArea = CAShapeLayer()
    private let upLine = CAShapeLayer()
    private let downLine = CAShapeLayer()

    private var recorder: TrendRecorder?
    private var upSeries: TrendRecorder.Series = .diskRead
    private var downSeries: TrendRecorder.Series = .diskWrite
    private var trendWindow: TimeInterval = 10
    private var limit = 50
    private var upColor = NSColor.systemOrange
    private var downColor = NSColor.systemPink
    /// 两条线各自的自动量程上限：峰值回落时慢慢跟着降，避免整条线上下乱跳
    private var upUpper: Double = 0
    private var downUpper: Double = 0
    private var timer: Timer?
    private var timerInterval: TimeInterval = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        baseline.strokeColor = nil
        layer?.addSublayer(baseline)

        for shape in [upArea, downArea] {
            shape.strokeColor = nil
            layer?.addSublayer(shape)
        }
        for shape in [upLine, downLine] {
            shape.fillColor = nil
            shape.lineWidth = 1.25
            shape.lineJoin = .round
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    func configure(recorder: TrendRecorder, up: TrendRecorder.Series, down: TrendRecorder.Series, window: TimeInterval, upColor: Color, downColor: Color) {
        self.recorder = recorder
        self.upSeries = up
        self.downSeries = down
        self.trendWindow = window
        self.limit = TrendRecorder.pointCount(for: window)
        self.upColor = NSColor(upColor)
        self.downColor = NSColor(downColor)

        // 短窗口与采样同频：每采到一个点就重画一次。
        // 长窗口每 1 秒重画一次就够：长时历史每 2 秒才多一个点
        let interval = window > TrendRecorder.fastWindow ? 1.0 : TrendRecorder.sampleInterval
        if timer == nil || interval != timerInterval {
            timer?.invalidate()
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                guard self?.recorder?.isPaused != true else { return }
                self?.apply()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            timerInterval = interval
        }
        apply()
    }

    override func layout() {
        super.layout()
        apply()
    }

    private func apply() {
        let inset: CGFloat = 1
        let width = bounds.width - inset * 2
        let half = (bounds.height - inset * 2) / 2
        guard width > 1, half > 1 else { return }
        let middle = bounds.midY

        // 长窗口读长时历史：按真实时间定位，点数压到每 pt 约 2 个；
        // 短窗口读 0.2 秒采样的快缓冲，按点数等距排
        let long = trendWindow > TrendRecorder.fastWindow
        let maxPoints = max(60, Int(width * 2))
        let now = Date().timeIntervalSince1970
        let upData: (times: [Double], values: [Double])
        let downData: (times: [Double], values: [Double])
        if long {
            upData = recorder?.longHistory.values(for: upSeries, window: trendWindow, maxPoints: maxPoints, now: now) ?? ([], [])
            downData = recorder?.longHistory.values(for: downSeries, window: trendWindow, maxPoints: maxPoints, now: now) ?? ([], [])
        } else {
            upData = ([], recorder?.values(for: upSeries, limit: limit) ?? [])
            downData = ([], recorder?.values(for: downSeries, limit: limit) ?? [])
        }
        // 两条线各自按自己的峰值缩放，最少 1 KB/s：
        // 读和写的量级常常差很多，共用量程的话小的那条会贴在中线上
        upUpper = max(max(upData.values.max() ?? 0, 1024), upUpper * 0.92)
        downUpper = max(max(downData.values.max() ?? 0, 1024), downUpper * 0.92)

        let gap = longGapThreshold(window: trendWindow, maxPoints: maxPoints)

        func paths(_ data: (times: [Double], values: [Double]), upper: Double, upward: Bool) -> (line: CGPath, area: CGPath)? {
            let values = data.values
            guard values.count >= 2 else { return nil }
            let line = CGMutablePath()
            let area = CGMutablePath()
            var segment: [CGPoint] = []
            var previousTime: TimeInterval = 0
            for (index, value) in values.enumerated() {
                let ratio = CGFloat(min(max(value / max(upper, 1), 0), 1))
                let position = long
                    ? longPosition(time: data.times[index], now: now, window: trendWindow)
                    : Double(index) / Double(values.count - 1)
                let point = CGPoint(
                    x: inset + width * CGFloat(position),
                    y: upward ? middle + half * ratio : middle - half * ratio
                )
                if long {
                    // 相邻两点隔得太远（睡眠、卡顿留下的空洞）就断开，不连成假的直线
                    if index > 0, data.times[index] - previousTime > gap {
                        appendSegment(segment, baseline: middle, line: line, area: area)
                        segment.removeAll(keepingCapacity: true)
                    }
                    previousTime = data.times[index]
                }
                segment.append(point)
            }
            appendSegment(segment, baseline: middle, line: line, area: area)
            return (line, area)
        }

        let up = paths(upData, upper: upUpper, upward: true)
        let down = paths(downData, upper: downUpper, upward: false)

        var upStroke: CGColor?
        var upFill: CGColor?
        var downStroke: CGColor?
        var downFill: CGColor?
        var baseColor: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            upStroke = upColor.cgColor
            upFill = upColor.withAlphaComponent(0.10).cgColor
            downStroke = downColor.cgColor
            downFill = downColor.withAlphaComponent(0.10).cgColor
            baseColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
        }

        let basePath = CGMutablePath()
        basePath.addRect(CGRect(x: inset, y: middle - 0.25, width: width, height: 0.5))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [baseline, upArea, downArea, upLine, downLine] {
            shape.frame = bounds
        }
        baseline.fillColor = baseColor
        baseline.path = basePath
        upLine.strokeColor = upStroke
        upArea.fillColor = upFill
        upLine.path = up?.line
        upArea.path = up?.area
        downLine.strokeColor = downStroke
        downArea.fillColor = downFill
        downLine.path = down?.line
        downArea.path = down?.area
        CATransaction.commit()
    }
}

// MARK: - 每核心占用

/// 每个核心一根柱子，所有核心排成一行：能效核在前、性能核在后。视图自己按采样频率去读最新一点
private struct CoreBars: NSViewRepresentable {
    let recorder: TrendRecorder

    func makeNSView(context: Context) -> CoreBarsView {
        CoreBarsView()
    }

    func updateNSView(_ view: CoreBarsView, context: Context) {
        view.configure(recorder: recorder)
    }
}

private final class CoreBarsView: NSView {
    /// 每个核心一对图层：槽位底色固定满高，柱子只变高度
    private var trackLayers: [CALayer] = []
    private var barLayers: [CALayer] = []
    private let performanceLabel = NSTextField(labelWithString: "P")
    private let efficiencyLabel = NSTextField(labelWithString: "E")

    private var recorder: TrendRecorder?
    private var timer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        for label in [performanceLabel, efficiencyLabel] {
            label.font = .systemFont(ofSize: 7, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.alignment = .center
            addSubview(label)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 不参与点击命中：P / E 字母标签会把点击截走，点图表区要落到卡片上
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    deinit {
        timer?.invalidate()
    }

    func configure(recorder: TrendRecorder) {
        self.recorder = recorder
        if timer == nil {
            let timer = Timer(timeInterval: TrendRecorder.sampleInterval, repeats: true) { [weak self] _ in
                guard self?.recorder?.isPaused != true else { return }
                self?.apply()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        apply()
    }

    override func layout() {
        super.layout()
        apply()
    }

    private func apply() {
        let performance = CoreTopology.performance
        let efficiency = CoreTopology.efficiency
        let width = bounds.width
        let height = bounds.height
        guard width > 1, height > 1 else { return }

        // 所有核心排成一行：能效核在前、性能核在后，每组左边一个字母标签。
        // 没有能效核时不用区分，标签隐藏，核心从最左边开始
        let labelled = !efficiency.isEmpty
        let labelWidth: CGFloat = labelled ? 9 : 0
        // 间隙比柱子之间的粘连感重要：柱宽收窄、间隙加大，柱子之间才分明
        let gap: CGFloat = 3
        let groupGap: CGFloat = labelled ? 3 : 0
        let slot = (width - labelWidth * 2 - groupGap) / CGFloat(max(performance.count + efficiency.count, 1))
        let barWidth = max(1.5, slot - gap)
        let efficiencyStart = labelWidth
        let performanceStart = labelWidth * 2 + slot * CGFloat(efficiency.count) + groupGap

        performanceLabel.isHidden = !labelled
        efficiencyLabel.isHidden = !labelled
        efficiencyLabel.frame = NSRect(x: 0, y: 0, width: labelWidth, height: height)
        performanceLabel.frame = NSRect(x: labelWidth + slot * CGFloat(efficiency.count) + groupGap, y: 0, width: labelWidth, height: height)

        var trackColor: CGColor?
        var performanceColor: CGColor?
        var efficiencyColor: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            trackColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            performanceColor = NSColor(Palette.cpu).cgColor
            efficiencyColor = NSColor(Palette.coreEfficiency).cgColor
        }

        // 能效核在前、性能核在后，一行排开；核心数变化时图层不够就补、多余的隐藏
        let usage = recorder?.coreUsage ?? []
        var columns: [(x: CGFloat, value: Double, color: CGColor?)] = []
        for (column, id) in efficiency.enumerated() {
            let value = usage.indices.contains(id) ? min(max(usage[id], 0), 1) : 0
            columns.append((efficiencyStart + slot * CGFloat(column), value, efficiencyColor))
        }
        for (column, id) in performance.enumerated() {
            let value = usage.indices.contains(id) ? min(max(usage[id], 0), 1) : 0
            columns.append((performanceStart + slot * CGFloat(column), value, performanceColor))
        }
        ensureLayers(count: columns.count)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, column) in columns.enumerated() {
            let track = trackLayers[index]
            track.frame = CGRect(x: column.x, y: 0, width: barWidth, height: height)
            track.backgroundColor = trackColor

            let bar = barLayers[index]
            let barHeight = column.value > 0 ? max(height * CGFloat(column.value), 1) : 0
            // 只动画高度：图层是纯色直角矩形，不像缩放整条路径那样把形状压变形
            if let current = bar.presentation()?.bounds.height {
                let animation = CABasicAnimation(keyPath: "bounds.size.height")
                animation.fromValue = current
                animation.toValue = barHeight
                animation.duration = 0.18
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                bar.add(animation, forKey: "height")
            }
            bar.frame = CGRect(x: column.x, y: 0, width: barWidth, height: barHeight)
            bar.backgroundColor = column.color
        }
        CATransaction.commit()
    }

    /// 图层不够就补一对新的（槽位 + 柱子），多余的隐藏起来
    private func ensureLayers(count: Int) {
        while trackLayers.count < count {
            // 直角矩形：不用圆角，也不用裁切
            let track = CALayer()
            layer?.addSublayer(track)
            trackLayers.append(track)

            let bar = CALayer()
            // 锚点放在底边中心：动画高度时柱子往上长，底部不动
            bar.anchorPoint = CGPoint(x: 0.5, y: 0)
            layer?.addSublayer(bar)
            barLayers.append(bar)
        }
        for index in 0..<trackLayers.count {
            trackLayers[index].isHidden = index >= count
            barLayers[index].isHidden = index >= count
        }
    }

}

// MARK: - 图例项

struct LegendItem: View {
    let color: Color
    let name: String
    let value: String

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            Text(name)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(value)
                .font(.system(size: 9.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .layoutPriority(1)
        }
        .frame(height: 15)
    }
}

// MARK: - 锁定标记

/// 小锁：透明橙色圆底，未锁定开锁、锁定闭锁。配色和描边沿用压力标签与图例圆点
struct LockBadge: View {
    let locked: Bool

    var body: some View {
        Image(systemName: locked ? "lock.fill" : "lock.open")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Palette.warning)
            .frame(width: HUDMetrics.lockSize, height: HUDMetrics.lockSize)
            .background(Palette.warning.opacity(locked ? 0.24 : 0.18), in: Circle())
            .overlay(Circle().strokeBorder(Palette.warning.opacity(0.32), lineWidth: 0.5))
    }
}

// MARK: - 压力标签

struct PressurePill: View {
    let level: PressureLevel

    private var color: Color {
        switch level {
        case .normal: return Color(red: 0.16, green: 0.78, blue: 0.72)
        case .warning: return Palette.warning
        case .critical: return Palette.critical
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(level.label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(color.opacity(0.16), in: Capsule())
    }
}

// MARK: - 进程行

struct ProcessRow: View {
    let process: ProcItem
    /// 排行依据：决定数值怎么显示
    let metric: ProcessSampler.Metric
    /// 窄面板：进程数放到数值下面一行，名称才放得下
    var compact: Bool = false

    /// 数值文字：内存用 GB，CPU 用百分比，磁盘用速率
    private var valueText: String {
        switch metric {
        case .memory: return ByteFormat.gb(UInt64(max(process.value, 0)))
        case .cpu, .gpu: return String(format: "%.1f%%", process.value)
        case .disk, .network: return ByteFormat.rateValue(process.value) + " " + ByteFormat.rateUnit(process.value)
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            Group {
                if let icon = process.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                } else {
                    Image(systemName: "app.dashed")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 16, height: 16)

            Text(process.name)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 6)

            if compact {
                VStack(alignment: .trailing, spacing: -1) {
                    valueLabel
                    if process.count > 1 { countLabel(size: 8) }
                }
            } else {
                // 合并了多个进程时标出个数
                if process.count > 1 { countLabel(size: 10) }
                valueLabel
            }
        }
        .frame(height: 20)
    }

    private var valueLabel: some View {
        Text(valueText)
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    private func countLabel(size: CGFloat) -> some View {
        Text("×\(process.count)")
            .font(.system(size: size))
            .monospacedDigit()
            .foregroundStyle(.tertiary)
    }
}
