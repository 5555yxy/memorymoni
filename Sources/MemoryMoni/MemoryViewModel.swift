import AppKit
import Combine
import ServiceManagement

struct ProcItem: Identifiable, Equatable {
    let pid: pid_t
    let name: String
    let footprint: UInt64
    let icon: NSImage?

    var id: pid_t { pid }

    static func == (lhs: ProcItem, rhs: ProcItem) -> Bool {
        lhs.pid == rhs.pid && lhs.footprint == rhs.footprint
    }
}

/// 悬浮窗外观：圆环面板，或横条 + 向下展开的窄条详细页
enum HUDStyle: String {
    case ring
    case bar
}

final class MemoryViewModel: ObservableObject {
    @Published private(set) var stats = MemoryStats()
    @Published private(set) var processes: [ProcItem] = []
    @Published private(set) var network = NetworkRate()
    @Published private(set) var system = SystemStats()
    @Published private(set) var disk: DiskRate?

    @Published var isExpanded = false {
        didSet {
            if isExpanded != oldValue { onExpansionChanged?() }
        }
    }

    /// 展开时详情放在圆环左边（悬浮球靠右、右侧放不下时）
    @Published var expandsLeft = false

    /// 悬浮窗外观。切换时两种外观共用同一个位置锚点
    @Published var hudStyle: HUDStyle {
        didSet {
            guard hudStyle != oldValue else { return }
            defaults.set(hudStyle.rawValue, forKey: Keys.hudStyle)
            onSettingsChanged?()
        }
    }

    /// 横条外观下详细页在横条上方（向下空间不够时）
    @Published var expandsUp = false

    /// 横条外观下详细页的可见高度：窗口层按屏幕剩余空间算出来，视图只管照着限高
    @Published var barDetailHeight: CGFloat = 0

    /// 横条外观下详细页内容本身的高度：视图量出来上报
    @Published private(set) var barContentHeight: CGFloat = 0

    /// 点击面板锁定的展开状态：锁定后鼠标移开也不收起，再点一次解锁。不跨重启保留
    @Published var isLocked = false

    /// 右键菜单的「锁定缩略图」：开启后鼠标移上去不自动展开，缩略图保持收起；
    /// 点缩略图仍能手动展开。跨重启保留
    @Published var locksThumbnail: Bool {
        didSet {
            guard locksThumbnail != oldValue else { return }
            defaults.set(locksThumbnail, forKey: Keys.locksThumbnail)
            // 菜单是在面板上打开的，这时面板多半已被悬停展开：立刻收起，之后不再自动展开
            if locksThumbnail, !isLocked {
                cancelHover()
                isExpanded = false
            }
        }
    }

    /// 正在拖动窗口：期间不响应悬停，也不改窗口尺寸
    var isDragging = false

    @Published var alwaysOnTop: Bool {
        didSet {
            defaults.set(alwaysOnTop, forKey: Keys.alwaysOnTop)
            onSettingsChanged?()
        }
    }

    @Published var opacity: Double {
        didSet {
            defaults.set(opacity, forKey: Keys.opacity)
            onSettingsChanged?()
        }
    }

    @Published var showProcesses: Bool {
        didSet {
            defaults.set(showProcesses, forKey: Keys.showProcesses)
            if showProcesses { sampleProcesses() }
            onSettingsChanged?()
        }
    }

    /// 趋势窗口时长（秒）。折线图自己按采样频率来读，这里只负责记住选择
    @Published var trendWindow: Double {
        didSet {
            guard trendWindow != oldValue else { return }
            defaults.set(trendWindow, forKey: Keys.trendWindow)
        }
    }

    /// CPU 卡片显示每个核心的占用（true）还是总占用（false）
    @Published var cpuShowsCores: Bool {
        didSet {
            guard cpuShowsCores != oldValue else { return }
            defaults.set(cpuShowsCores, forKey: Keys.cpuShowsCores)
        }
    }

    @Published var refreshInterval: Double {
        didSet {
            defaults.set(refreshInterval, forKey: Keys.refreshInterval)
            scheduleTimer()
        }
    }

    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != oldValue else { return }
            if !applyLaunchAtLogin(launchAtLogin) {
                launchAtLogin = SMAppService.mainApp.status == .enabled
                onLaunchAtLoginFailed?()
            }
        }
    }

    var onExpansionChanged: (() -> Void)?
    var onSettingsChanged: (() -> Void)?
    var onLaunchAtLoginFailed: (() -> Void)?

    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var tick = 0
    private let networkSampler = NetworkRateSampler()
    private let systemSampler = SystemSampler()
    private let diskSampler = DiskSampler()

    /// 趋势历史：一直采样，展开时折线图随时有数据可画
    let trendRecorder = TrendRecorder()

    private enum Keys {
        static let alwaysOnTop = "alwaysOnTop"
        static let opacity = "opacity"
        static let showProcesses = "showProcesses"
        static let trendWindow = "trendWindow"
        static let refreshInterval = "refreshInterval"
        static let cpuShowsCores = "cpuShowsCores"
        static let hudStyle = "hudStyle"
        static let locksThumbnail = "locksThumbnail"
        static let originX = "panelOriginX"
        static let originY = "panelOriginY"
    }

    init() {
        defaults.register(defaults: [
            Keys.alwaysOnTop: true,
            Keys.opacity: 1.0,
            Keys.showProcesses: true,
            Keys.refreshInterval: 1.0,
            Keys.trendWindow: 10.0,
            Keys.cpuShowsCores: true,
            Keys.hudStyle: HUDStyle.bar.rawValue
        ])
        alwaysOnTop = defaults.bool(forKey: Keys.alwaysOnTop)
        opacity = defaults.double(forKey: Keys.opacity)
        showProcesses = defaults.bool(forKey: Keys.showProcesses)
        trendWindow = defaults.double(forKey: Keys.trendWindow)
        refreshInterval = defaults.double(forKey: Keys.refreshInterval)
        cpuShowsCores = defaults.bool(forKey: Keys.cpuShowsCores)
        hudStyle = HUDStyle(rawValue: defaults.string(forKey: Keys.hudStyle) ?? "") ?? .bar
        locksThumbnail = defaults.bool(forKey: Keys.locksThumbnail)
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    deinit {
        timer?.invalidate()
    }

    /// 进程列表条数
    static let processLimit = 5

    private lazy var menuController = HUDMenuController(vm: self)

    /// 弹出原生右键菜单
    func popUpMenu() {
        menuController.popUp()
    }

    func start() {
        refresh()
        if showProcesses { sampleProcesses() }
        trendRecorder.start()
        scheduleTimer()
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
        guard !isDragging, !isLocked else { return }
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
        stats = MemorySampler.sample()
        network = networkSampler.sample()
        system = systemSampler.sample()
        disk = diskSampler.sample()
        tick += 1

        let processEvery = max(1, Int((3.0 / max(0.5, refreshInterval)).rounded()))
        if showProcesses, tick % processEvery == 0 {
            sampleProcesses()
        }
    }

    func sampleProcesses() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let raw = ProcessSampler.top(limit: Self.processLimit)
            DispatchQueue.main.async {
                self?.processes = MemoryViewModel.makeItems(from: raw)
            }
        }
    }

    /// 同步采样一次，供界面快照自测使用
    func loadSnapshotNow() {
        stats = MemorySampler.sample()
        processes = Self.makeItems(from: ProcessSampler.top(limit: Self.processLimit))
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

    private static func makeItems(from raw: [RawProcess]) -> [ProcItem] {
        raw.map { item in
            ProcItem(
                pid: item.pid,
                name: ProcessSampler.displayName(pid: item.pid, path: item.path),
                footprint: item.footprint,
                icon: ProcessSampler.icon(for: item.path)
            )
        }
    }

    // MARK: - 窗口位置

    func savedAnchor() -> NSPoint? {
        guard defaults.object(forKey: Keys.originX) != nil,
              defaults.object(forKey: Keys.originY) != nil else { return nil }
        return NSPoint(x: defaults.double(forKey: Keys.originX), y: defaults.double(forKey: Keys.originY))
    }

    func saveAnchor(_ point: NSPoint) {
        defaults.set(point.x, forKey: Keys.originX)
        defaults.set(point.y, forKey: Keys.originY)
    }

    // MARK: - 开机自启

    private func applyLaunchAtLogin(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            return false
        }
    }
}
