import AppKit
import Combine

/// 排行里的一行：同一个软件的进程合并成一行，数值是组内合计
struct ProcItem: Identifiable, Equatable {
    /// 软件名：同一个 .app 包里的进程共用一个名字
    let name: String
    /// 合计数值：内存是字节，CPU 是百分比（100 = 一个核），磁盘是每秒读写字节合计
    let value: Double
    /// 组内进程数
    let count: Int
    let icon: NSImage?

    var id: String { name }

    static func == (lhs: ProcItem, rhs: ProcItem) -> Bool {
        lhs.name == rhs.name && lhs.value == rhs.value && lhs.count == rhs.count
    }
}

/// 合并后的一组进程：在后台线程上算出来的，还不含图标
struct ProcessGroup {
    let name: String
    let value: Double
    let count: Int
    let iconPath: String?
}

/// 悬浮窗外观：圆环面板，或横条 + 向下展开的窄条详细页
enum HUDStyle: String {
    case ring
    case bar
}

/// 所有设置只在本次运行期间有效：应用不写任何文件，也不记偏好设置，重启后回到下面的默认值
final class MemoryViewModel: ObservableObject {
    @Published private(set) var stats = MemoryStats()
    @Published private(set) var processes: [ProcItem] = []
    /// GPU 占用最高的软件（只在 GPU 详情显示时更新）
    @Published private(set) var gpuProcesses: [ProcItem] = []
    @Published private(set) var network = NetworkRate()
    @Published private(set) var system = SystemStats()
    @Published private(set) var disk: DiskRate?

    @Published var isExpanded = false {
        didSet {
            guard isExpanded != oldValue else { return }
            onExpansionChanged?()
            updateNetworkSampling()
        }
    }

    /// 展开时详情放在圆环左边（悬浮球靠右、右侧放不下时）
    @Published var expandsLeft = false

    /// 悬浮窗外观。切换时两种外观共用同一个位置锚点
    @Published var hudStyle: HUDStyle = .bar {
        didSet {
            guard hudStyle != oldValue else { return }
            onSettingsChanged?()
        }
    }

    /// 横条外观下详细页在横条上方（向下空间不够时）
    @Published var expandsUp = false

    /// 横条外观下详细页的可见高度：窗口层按屏幕剩余空间算出来，视图只管照着限高
    @Published var barDetailHeight: CGFloat = 0

    /// 横条外观下详细页内容本身的高度：视图量出来上报
    @Published private(set) var barContentHeight: CGFloat = 0

    /// 点击面板锁定的展开状态：锁定后鼠标移开也不收起，再点一次解锁
    @Published var isLocked = false

    /// 右键菜单的「锁定缩略图」：开启后鼠标移上去不自动展开，缩略图保持收起；点缩略图仍能手动展开
    @Published var locksThumbnail = false {
        didSet {
            guard locksThumbnail != oldValue else { return }
            // 菜单是在面板上打开的，这时面板多半已被悬停展开：立刻收起，之后不再自动展开
            if locksThumbnail, !isLocked {
                cancelHover()
                isExpanded = false
            }
        }
    }

    /// 正在拖动窗口：期间不响应悬停，也不改窗口尺寸
    var isDragging = false

    /// 正在拖边界改宽度：期间不响应悬停，面板不会因为鼠标离开窗口而自己收起
    var isResizing = false

    @Published var alwaysOnTop = true {
        didSet {
            onSettingsChanged?()
        }
    }

    @Published var opacity: Double = 1.0 {
        didSet {
            onSettingsChanged?()
        }
    }

    /// 趋势窗口时长（秒）。折线图自己按采样频率来读，这里只负责记住选择。默认 60 秒
    @Published var trendWindow: Double = 60

    /// CPU 卡片显示每个核心的占用（true）还是总占用（false）：由右键菜单切换
    @Published var cpuShowsCores = true

    /// 底部显示 GPU 详情（true）还是进程排行：点 GPU 卡片切换
    @Published var showsGPUDetail = false {
        didSet {
            guard showsGPUDetail != oldValue else { return }
            // 底部只显示一种：打开 GPU 详情时收起进程排行和风扇功耗详情
            if showsGPUDetail, processMetric != nil { processMetric = nil }
            if showsGPUDetail, showsFanPowerDetail { showsFanPowerDetail = false }
            // 只有 GPU 详情显示时才统计帧率
            systemSampler.setFrameRateTracking(showsGPUDetail)
            // GPU 进程排行跟着详情一起显示
            if showsGPUDetail {
                sampleGPUProcesses()
            } else {
                gpuProcesses = []
                gpuQueue.async { [weak self] in self?.gpuProcessSampler.reset() }
            }
            // 底部内容变了会改内容高度，圆环面板的窗口要跟着重排
            onSettingsChanged?()
            updateNetworkSampling()
        }
    }

    @Published var refreshInterval: Double = 1 {
        didSet {
            scheduleTimer()
        }
    }

    /// 底部显示风扇与功耗详情（true）还是别的；点风扇功耗卡片切换
    @Published var showsFanPowerDetail = false {
        didSet {
            guard showsFanPowerDetail != oldValue else { return }
            // 底部只显示一种：打开风扇功耗详情时收起进程排行和 GPU 详情
            if showsFanPowerDetail {
                if processMetric != nil { processMetric = nil }
                if showsGPUDetail { showsGPUDetail = false }
            }
            // 底部内容变了会改内容高度，圆环面板的窗口要跟着重排
            onSettingsChanged?()
        }
    }

    /// 进程列表按哪一项排行：点内存、CPU 或磁盘图选中；没有选中任何卡片时列表收起
    @Published var processMetric: ProcessSampler.Metric? = .memory {
        didSet {
            guard processMetric != oldValue else { return }
            // 底部只显示一种：选中排行时收起 GPU 详情和风扇功耗详情
            if processMetric != nil, showsGPUDetail { showsGPUDetail = false }
            if processMetric != nil, showsFanPowerDetail { showsFanPowerDetail = false }
            if processMetric != nil { sampleProcesses() }
            // 列表显隐会改内容高度，圆环面板的窗口要跟着重排
            onSettingsChanged?()
            updateNetworkSampling()
        }
    }

    /// 进程列表条数：5 / 10 / 15
    @Published var processLimit = 5 {
        didSet {
            guard processLimit != oldValue else { return }
            if processMetric != nil { sampleProcesses() }
            onSettingsChanged?()
        }
    }

    /// 圆环面板详细页的宽度：拖边界调整
    @Published var ringDetailWidth: CGFloat = HUDMetrics.detailWidth {
        didSet {
            if ringDetailWidth != oldValue { onSettingsChanged?() }
        }
    }

    /// 横条面板详细页的宽度：拖边界调整
    @Published var barDetailWidth: CGFloat = HUDMetrics.barWidth {
        didSet {
            if barDetailWidth != oldValue { onSettingsChanged?() }
        }
    }

    var onExpansionChanged: (() -> Void)?
    var onSettingsChanged: (() -> Void)?

    private var timer: Timer?
    private var tick = 0
    private let networkSampler = NetworkRateSampler()
    private let systemSampler = SystemSampler()
    private let diskSampler = DiskSampler()

    /// 趋势历史：一直采样，展开时折线图随时有数据可画
    let trendRecorder = TrendRecorder()

    deinit {
        timer?.invalidate()
    }

    private lazy var menuController = HUDMenuController(vm: self)

    /// 进程排行在串行队列上跑：采样器记着上一次的计数，不能并发用
    private let processQueue = DispatchQueue(label: "com.xyy.memorymoni.processes", qos: .utility)
    private let processSampler = ProcessSampler()

    /// 网络排行多久取一次数据：每次只跑一次单次采样，约 0.1 秒
    static let networkSampleInterval: TimeInterval = 1
    /// 网络排行单独一条串行队列：采样器记着上一次的读数，不能并发用
    private let networkQueue = DispatchQueue(label: "com.xyy.memorymoni.network", qos: .utility)
    private let networkProcessSampler = NetworkProcessSampler()
    private var networkTimer: Timer?
    /// GPU 进程排行：只在 GPU 详情显示时读显卡驱动的累计时间
    private let gpuQueue = DispatchQueue(label: "com.xyy.memorymoni.gpu", qos: .utility)
    private let gpuProcessSampler = GPUProcessSampler()

    /// 弹出原生右键菜单
    func popUpMenu() {
        menuController.popUp()
    }

    /// 点一张图：没选中就选中它，再点一次已选中的就取消（列表收起）
    func toggleProcessMetric(_ metric: ProcessSampler.Metric) {
        processMetric = processMetric == metric ? nil : metric
    }

    /// 把两种外观的详细页宽度恢复成默认值
    func resetDetailWidth() {
        ringDetailWidth = HUDMetrics.detailWidth
        barDetailWidth = HUDMetrics.barWidth
    }

    func start() {
        refresh()
        if processMetric != nil { sampleProcesses() }
        trendRecorder.start()
        scheduleTimer()
        updateNetworkSampling()
    }

    // MARK: - 悬停展开

    private var hoverWork: DispatchWorkItem?

    /// 取消尚未生效的展开/收起
    func cancelHover() {
        hoverWork?.cancel()
        hoverWork = nil
    }

    /// 鼠标进入/离开悬浮窗：短暂延迟后展开/收起，避免边缘抖动
    func setHover(_ hovering: Bool) {
        guard !isDragging, !isLocked, !isResizing else { return }
        // 锁定缩略图：鼠标移上来不展开，移开照常收起
        if hovering, locksThumbnail { return }
        cancelHover()
        let work = DispatchWorkItem { [weak self] in
            self?.isExpanded = hovering
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (hovering ? 0.08 : 0.2), execute: work)
    }

    /// 视图量出详细页内容的高度后上报；变了就重新摆一次窗口
    func setBarContentHeight(_ height: CGFloat) {
        guard abs(height - barContentHeight) > 0.5 else { return }
        barContentHeight = height
        onSettingsChanged?()
    }

    /// 点击面板：锁定展开，再点一次解锁
    func toggleLock() {
        isLocked.toggle()
        if isLocked {
            cancelHover()
            isExpanded = true
        }
    }

    // MARK: - 采样

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = max(0.5, refreshInterval)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        // common 模式：拖动窗口、打开菜单时也继续刷新
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func refresh() {
        // 拖动窗口期间不刷新：界面重排会干扰拖动，拖完再补一次
        guard !isDragging else { return }
        stats = MemorySampler.sample()
        network = networkSampler.sample()
        system = systemSampler.sample()
        disk = diskSampler.sample()
        tick += 1

        let processEvery = max(1, Int((3.0 / max(0.5, refreshInterval)).rounded()))
        if processMetric != nil, processMetric != .network, tick % processEvery == 0 {
            sampleProcesses()
        }
        // GPU 占用变化快：详情显示时每次刷新都读一次
        if showsGPUDetail, isExpanded { sampleGPUProcesses() }
    }

    /// 立刻刷新一次：拖动结束后补上拖动期间跳过的刷新
    func refreshNow() {
        refresh()
        updateNetworkSampling()
    }

    /// 网络排行只在显示时才取数：选中网络卡片且面板展开时每 5 秒跑一次 nettop，否则停掉
    private func updateNetworkSampling() {
        let active = processMetric == .network && isExpanded
        if active {
            guard networkTimer == nil else { return }
            sampleNetworkProcesses()
            let timer = Timer(timeInterval: Self.networkSampleInterval, repeats: true) { [weak self] _ in
                self?.sampleNetworkProcesses()
            }
            RunLoop.main.add(timer, forMode: .common)
            networkTimer = timer
        } else {
            networkTimer?.invalidate()
            networkTimer = nil
            networkQueue.async { [weak self] in
                self?.networkProcessSampler.stop()
            }
        }
    }

    private func sampleNetworkProcesses() {
        guard processMetric == .network, isExpanded, !isDragging else { return }
        let limit = processLimit
        networkQueue.async { [weak self] in
            guard let self else { return }
            let groups = Self.group(self.networkProcessSampler.top(), limit: limit)
            DispatchQueue.main.async {
                guard !self.isDragging, self.processMetric == .network else { return }
                self.processes = Self.makeItems(from: groups)
            }
        }
    }

    private func sampleGPUProcesses() {
        guard showsGPUDetail, isExpanded, !isDragging else { return }
        let limit = processLimit
        gpuQueue.async { [weak self] in
            guard let self else { return }
            let groups = Self.group(self.gpuProcessSampler.top(), limit: limit)
            DispatchQueue.main.async {
                guard !self.isDragging, self.showsGPUDetail else { return }
                self.gpuProcesses = Self.makeItems(from: groups)
            }
        }
    }

    func sampleProcesses() {
        guard let metric = processMetric, metric != .network else { return }
        let limit = processLimit
        processQueue.async { [weak self] in
            guard let self else { return }
            let groups = Self.group(self.processSampler.top(metric), limit: limit)
            DispatchQueue.main.async {
                // 拖动期间不换列表内容
                guard !self.isDragging else { return }
                self.processes = Self.makeItems(from: groups)
            }
        }
    }

    /// 同步采样一次，供界面快照自测使用
    func loadSnapshotNow() {
        stats = MemorySampler.sample()
        processes = Self.makeItems(from: Self.group(processSampler.top(.memory), limit: processLimit))
        // 网速、CPU 占用与硬盘读写需要两个采样点，间隔 0.3 秒
        _ = networkSampler.sample()
        _ = systemSampler.sample()
        _ = diskSampler.sample()
        Thread.sleep(forTimeInterval: 0.3)
        network = networkSampler.sample()
        system = systemSampler.sample()
        disk = diskSampler.sample()

        // 趋势图要有一段历史才有形状：按采样间隔补 20 个点（约 4 秒）
        trendRecorder.start()
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: TrendRecorder.sampleInterval)
            trendRecorder.sample()
        }
        trendRecorder.stop()
    }

    /// 按软件合并进程：同一个 .app 包里的进程算一行，数值相加。纯字符串和数值运算，可在后台线程调用
    private static func group(_ raw: [RawProcess], limit: Int) -> [ProcessGroup] {
        var order: [String] = []
        var totals: [String: (value: Double, count: Int, iconPath: String?)] = [:]
        for item in raw {
            let software = ProcessSampler.software(pid: item.pid, path: item.path, fallback: item.name)
            if var total = totals[software.name] {
                total.value += item.value
                total.count += 1
                // 应用包的图标比可执行文件的更像样：组里只要有包路径就用它
                if total.iconPath?.hasSuffix(".app") != true, software.iconPath?.hasSuffix(".app") == true {
                    total.iconPath = software.iconPath
                }
                totals[software.name] = total
            } else {
                totals[software.name] = (item.value, 1, software.iconPath)
                order.append(software.name)
            }
        }
        var groups = order.map { name -> ProcessGroup in
            let total = totals[name]!
            return ProcessGroup(name: name, value: total.value, count: total.count, iconPath: total.iconPath)
        }
        // 数值相同的按名字排：列表条数固定，不会每次都换一批软件
        groups.sort { $0.value != $1.value ? $0.value > $1.value : $0.name < $1.name }
        return Array(groups.prefix(limit))
    }

    private static func makeItems(from groups: [ProcessGroup]) -> [ProcItem] {
        groups.map { group in
            ProcItem(
                name: group.name,
                value: group.value,
                count: group.count,
                icon: ProcessSampler.icon(for: group.iconPath)
            )
        }
    }
}
