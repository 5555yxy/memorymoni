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
    static var expandedWidth: CGFloat { lockColumn + ringSize + detailSpacing + detailWidth }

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
        .onHover(perform: handleHover)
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

            if vm.isExpanded, vm.showProcesses {
                processSection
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
        .frame(width: HUDMetrics.detailWidth)
    }

    // MARK: 进程

    private var processSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("占用最高")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text("内存")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            ForEach(vm.processes) { process in
                ProcessRow(process: process)
            }
        }
        .frame(width: HUDMetrics.expandedWidth)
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
                color: MemorySegment.app.color,
                chartHeight: 36,
                liveFormat: { ByteFormat.gb(UInt64($0)) }
            )
            HStack(spacing: 6) {
                cpuCard
                TrendCard(label: "GPU", value: percentText(vm.system.gpuUsage), recorder: vm.trendRecorder, series: .gpu, window: vm.trendWindow, range: 0...1, color: Palette.gpu, chartHeight: 18, liveFormat: { ByteFormat.percent($0) + "%" })
            }
            DualTrendCard(label: "磁盘", upValue: rateText(vm.disk?.read), downValue: rateText(vm.disk?.write), recorder: vm.trendRecorder, upSeries: .diskRead, downSeries: .diskWrite, window: vm.trendWindow, upColor: Palette.diskRead, downColor: Palette.diskWrite, upPrefix: "读 ", downPrefix: "写 ")
            DualTrendCard(label: "网络", upValue: rateText(vm.network.up), downValue: rateText(vm.network.down), recorder: vm.trendRecorder, upSeries: .netUp, downSeries: .netDown, window: vm.trendWindow, upColor: Palette.netUp, downColor: Palette.netDown)
        }
        .frame(width: HUDMetrics.expandedWidth)
        .transition(.opacity)
    }

    /// CPU 卡片：点击在「总占用」和「每个核心」之间切换
    private var cpuCard: some View {
        CPUTrendCard(vm: vm)
    }

    private func percentText(_ ratio: Double?) -> String {
        ratio.map { ByteFormat.percent($0) + "%" } ?? "—"
    }

    // MARK: 悬停展开

    private func handleHover(_ hovering: Bool) {
        vm.setHover(hovering)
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
        .frame(width: HUDMetrics.barWindowWidth)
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
        .frame(width: HUDMetrics.barWidth, height: HUDMetrics.barHeight, alignment: .top)
    }

    /// 窄条详细页：内容比可用空间高时可滚动
    private var detailPage: some View {
        ScrollView(.vertical) {
            detailContent
                .frame(width: HUDMetrics.barWidth, alignment: .leading)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: BarDetailHeightKey.self, value: proxy.size.height)
                    }
                )
        }
        .scrollIndicators(.hidden)
        .frame(width: HUDMetrics.barWidth, height: vm.barDetailHeight)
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
                color: MemorySegment.app.color,
                chartHeight: 36,
                liveFormat: { ByteFormat.gb(UInt64($0)) }
            )

            CPUTrendCard(vm: vm)
            TrendCard(label: "GPU", value: percentText(vm.system.gpuUsage), recorder: vm.trendRecorder, series: .gpu, window: vm.trendWindow, range: 0...1, color: Palette.gpu, chartHeight: 18, liveFormat: { ByteFormat.percent($0) + "%" })
            DualTrendCard(label: "磁盘", upValue: rateText(vm.disk?.read), downValue: rateText(vm.disk?.write), recorder: vm.trendRecorder, upSeries: .diskRead, downSeries: .diskWrite, window: vm.trendWindow, upColor: Palette.diskRead, downColor: Palette.diskWrite, valueWidth: 54, valueSize: 8, upPrefix: "读 ", downPrefix: "写 ")
            DualTrendCard(label: "网络", upValue: rateText(vm.network.up), downValue: rateText(vm.network.down), recorder: vm.trendRecorder, upSeries: .netUp, downSeries: .netDown, window: vm.trendWindow, upColor: Palette.netUp, downColor: Palette.netDown, valueWidth: 54, valueSize: 8)

            if vm.showProcesses {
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
                Text("内存")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            ForEach(vm.processes) { process in
                ProcessRow(process: process)
            }
        }
    }

    private func percentText(_ ratio: Double?) -> String {
        ratio.map { ByteFormat.percent($0) + "%" } ?? "—"
    }

    private func rateText(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond else { return "—" }
        return ByteFormat.rateValue(bytesPerSecond) + " " + ByteFormat.rateUnit(bytesPerSecond)
    }
}

/// CPU 卡片：点击在「总占用」和「每个核心」之间切换。圆环面板和横条面板共用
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
            customChart: vm.cpuShowsCores ? AnyView(CoreBars(recorder: vm.trendRecorder)) : nil
        )
        .onTapGesture { vm.cpuShowsCores.toggle() }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 2) {
                Text(label)
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.secondary)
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
                TrendChart(recorder: recorder, series: series, window: window, range: range, color: color)
                    .frame(height: chartHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Palette.chartBackdrop)
                    )
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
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

/// 折线用 CoreAnimation 画。视图自己按采样频率去读历史，
/// 文字仍由界面每秒刷新，两边互不拖累
private struct TrendChart: NSViewRepresentable {
    let recorder: TrendRecorder
    let series: TrendRecorder.Series
    let window: TimeInterval
    let range: ClosedRange<Double>?
    let color: Color

    func makeNSView(context: Context) -> TrendChartView {
        let view = TrendChartView()
        view.configure(recorder: recorder, series: series, window: window, range: range, color: color)
        return view
    }

    func updateNSView(_ view: TrendChartView, context: Context) {
        view.configure(recorder: recorder, series: series, window: window, range: range, color: color)
    }
}

private final class TrendChartView: NSView {
    private let line = CAShapeLayer()
    private let area = CAShapeLayer()

    private var recorder: TrendRecorder?
    private var series: TrendRecorder.Series = .cpu
    private var limit = 50
    private var range: ClosedRange<Double>?
    private var color = NSColor.systemBlue
    /// 自动量程的上限：峰值回落时慢慢跟着降，避免整条线上下乱跳
    private var smoothedUpper: Double = 0
    private var timer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        area.strokeColor = nil
        layer?.addSublayer(area)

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

    func configure(recorder: TrendRecorder, series: TrendRecorder.Series, window: TimeInterval, range: ClosedRange<Double>?, color: Color) {
        self.recorder = recorder
        self.series = series
        self.limit = TrendRecorder.pointCount(for: window)
        self.range = range
        self.color = NSColor(color)

        if timer == nil {
            // 与采样同频：每采到一个点就重画一次
            let timer = Timer(timeInterval: TrendRecorder.sampleInterval, repeats: true) { [weak self] _ in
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
        let inset: CGFloat = 1
        let width = bounds.width - inset * 2
        let height = bounds.height - inset * 2
        let values = recorder?.values(for: series, limit: limit) ?? []
        guard width > 1, height > 1, values.count >= 2 else {
            line.path = nil
            area.path = nil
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

        let path = CGMutablePath()
        let step = width / CGFloat(values.count - 1)
        for (index, value) in values.enumerated() {
            let ratio = min(max((value - lower) / (upper - lower), 0), 1)
            let point = CGPoint(x: inset + step * CGFloat(index), y: inset + height * CGFloat(ratio))
            if index == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }

        let fillPath = CGMutablePath()
        fillPath.addPath(path)
        fillPath.addLine(to: CGPoint(x: inset + width, y: inset))
        fillPath.addLine(to: CGPoint(x: inset, y: inset))
        fillPath.closeSubpath()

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
        line.path = path
        line.strokeColor = stroke
        area.path = fillPath
        area.fillColor = fill
        CATransaction.commit()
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

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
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
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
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
    private var limit = 50
    private var upColor = NSColor.systemOrange
    private var downColor = NSColor.systemPink
    /// 两条线各自的自动量程上限：峰值回落时慢慢跟着降，避免整条线上下乱跳
    private var upUpper: Double = 0
    private var downUpper: Double = 0
    private var timer: Timer?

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
        self.limit = TrendRecorder.pointCount(for: window)
        self.upColor = NSColor(upColor)
        self.downColor = NSColor(downColor)

        if timer == nil {
            // 与采样同频：每采到一个点就重画一次
            let timer = Timer(timeInterval: TrendRecorder.sampleInterval, repeats: true) { [weak self] _ in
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
        let inset: CGFloat = 1
        let width = bounds.width - inset * 2
        let half = (bounds.height - inset * 2) / 2
        guard width > 1, half > 1 else { return }
        let middle = bounds.midY

        let upValues = recorder?.values(for: upSeries, limit: limit) ?? []
        let downValues = recorder?.values(for: downSeries, limit: limit) ?? []
        // 两条线各自按自己的峰值缩放，最少 1 KB/s：
        // 读和写的量级常常差很多，共用量程的话小的那条会贴在中线上
        upUpper = max(max(upValues.max() ?? 0, 1024), upUpper * 0.92)
        downUpper = max(max(downValues.max() ?? 0, 1024), downUpper * 0.92)

        func paths(_ values: [Double], upper: Double, upward: Bool) -> (line: CGPath, area: CGPath)? {
            guard values.count >= 2 else { return nil }
            let line = CGMutablePath()
            let step = width / CGFloat(values.count - 1)
            for (index, value) in values.enumerated() {
                let ratio = CGFloat(min(max(value / max(upper, 1), 0), 1))
                let point = CGPoint(x: inset + step * CGFloat(index), y: upward ? middle + half * ratio : middle - half * ratio)
                if index == 0 {
                    line.move(to: point)
                } else {
                    line.addLine(to: point)
                }
            }
            let area = CGMutablePath()
            area.addPath(line)
            area.addLine(to: CGPoint(x: inset + width, y: middle))
            area.addLine(to: CGPoint(x: inset, y: middle))
            area.closeSubpath()
            return (line, area)
        }

        let up = paths(upValues, upper: upUpper, upward: true)
        let down = paths(downValues, upper: downUpper, upward: false)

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
    private let trackLayer = CAShapeLayer()
    private let performanceLayer = CAShapeLayer()
    private let efficiencyLayer = CAShapeLayer()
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
        for shape in [trackLayer, performanceLayer, efficiencyLayer] {
            shape.strokeColor = nil
            layer?.addSublayer(shape)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    func configure(recorder: TrendRecorder) {
        self.recorder = recorder
        if timer == nil {
            let timer = Timer(timeInterval: TrendRecorder.sampleInterval, repeats: true) { [weak self] _ in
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
        let gap: CGFloat = 2
        let groupGap: CGFloat = labelled ? 3 : 0
        let slot = (width - labelWidth * 2 - groupGap) / CGFloat(max(performance.count + efficiency.count, 1))
        let barWidth = max(1.5, slot - gap)
        let efficiencyStart = labelWidth
        let performanceStart = labelWidth * 2 + slot * CGFloat(efficiency.count) + groupGap

        performanceLabel.isHidden = !labelled
        efficiencyLabel.isHidden = !labelled
        efficiencyLabel.frame = NSRect(x: 0, y: 0, width: labelWidth, height: height)
        performanceLabel.frame = NSRect(x: labelWidth + slot * CGFloat(efficiency.count) + groupGap, y: 0, width: labelWidth, height: height)

        func rect(x: CGFloat, value: CGFloat) -> CGRect {
            CGRect(x: x, y: 0, width: barWidth, height: height * value)
        }
        func rounded(_ rect: CGRect) -> CGPath {
            CGPath(roundedRect: rect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
        }

        // 槽位底色：占用为 0 时也能看出有几个核心
        let track = CGMutablePath()
        for (ids, start) in [(performance, performanceStart), (efficiency, efficiencyStart)] {
            for column in ids.indices {
                track.addPath(rounded(rect(x: start + slot * CGFloat(column), value: 1)))
            }
        }

        // 每根柱子都画出来（占用为 0 时高度为 0），路径结构固定，动画才能平滑过渡
        let usage = recorder?.coreUsage ?? []
        func bars(_ ids: [Int], start: CGFloat) -> CGPath? {
            guard let last = ids.last, usage.count > last else { return nil }
            let path = CGMutablePath()
            for (column, id) in ids.enumerated() {
                let value = CGFloat(min(max(usage[id], 0), 1))
                path.addPath(rounded(rect(x: start + slot * CGFloat(column), value: value > 0 ? max(value, 1 / height) : 0)))
            }
            return path
        }

        var trackColor: CGColor?
        var performanceColor: CGColor?
        var efficiencyColor: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            trackColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            performanceColor = NSColor(Palette.cpu).cgColor
            efficiencyColor = NSColor(Palette.coreEfficiency).cgColor
        }

        update(trackLayer, path: track, color: trackColor, animated: false)
        update(performanceLayer, path: bars(performance, start: performanceStart), color: performanceColor)
        update(efficiencyLayer, path: bars(efficiency, start: efficiencyStart), color: efficiencyColor)
    }

    private func update(_ shape: CAShapeLayer, path: CGPath?, color: CGColor?, animated: Bool = true) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.fillColor = color

        if animated, let path, let from = shape.presentation()?.path ?? shape.path {
            let animation = CABasicAnimation(keyPath: "path")
            animation.fromValue = from
            animation.toValue = path
            animation.duration = 0.18
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            shape.add(animation, forKey: "path")
        }
        shape.path = path
        CATransaction.commit()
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

            Text(ByteFormat.gb(process.footprint))
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(height: 20)
    }
}
