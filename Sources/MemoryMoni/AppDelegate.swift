import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let vm = MemoryViewModel()
    private var panel: FloatingPanel!
    private var container: NSView!
    private var effectView: NSVisualEffectView!
    private var hostingView: NSHostingView<HUDView>!

    /// 收起态窗口的左上角（圆形悬浮球的位置），展开时圆球保持不动；展开态圆环左边多一列小锁
    private var anchor: NSPoint?
    private var collapsedSize = NSSize(width: HUDMetrics.ringBox, height: HUDMetrics.ringBox)
    private var expandedWidth: CGFloat = HUDMetrics.expandedWidth + HUDMetrics.padding * 2

    /// 正在改窗口位置：期间忽略窗口移动通知
    private var isAdjustingFrame = false

    // 拖动：应用自己接管，不依赖系统背景拖动
    private var dragMonitor: Any?
    /// 拖动开始时鼠标相对圆环左上角的偏移，和圆环左上角相对窗口原点的偏移
    private var dragGrabOffset = NSPoint.zero
    private var dragRingOffset = NSPoint.zero
    private var dragWatchdog: Timer?
    /// 按下位置：移动不超过 clickSlop 算点击，超过就算拖动
    private var pressLocation: NSPoint?
    /// 按下位置是否落在锁定区域（圆球和小锁）内
    private var pressInLockArea = false
    private var didMove = false
    private static let clickSlop: CGFloat = 4

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildPanel()
        installDragMonitor()

        vm.onSettingsChanged = { [weak self] in
            self?.applySettings()
        }
        vm.onExpansionChanged = { [weak self] in
            self?.updateExpandDirection()
            self?.syncWindowSize()
        }
        vm.onLaunchAtLoginFailed = { [weak self] in
            self?.presentLaunchAtLoginError()
        }

        applySettings()
        // 调试用：以展开态启动
        if CommandLine.arguments.contains("--expanded") {
            vm.isExpanded = true
        }
        vm.start()
        syncWindowSize()
        panel.orderFrontRegardless()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: - 搭建窗口

    private func buildPanel() {
        panel = FloatingPanel()

        // 透明容器：收起态材质只铺圆球那一块，小锁那一列保持透明；展开态材质铺满整个窗口
        container = NSView(frame: .zero)

        effectView = NSVisualEffectView(frame: .zero)
        effectView.material = .popover
        // 悬浮窗通常不是活跃窗口，固定为活跃外观，避免材质发灰
        effectView.state = .active
        effectView.blendingMode = .behindWindow
        // 直角：展开态材质铺满整个窗口，不做圆角裁剪和描边

        hostingView = NSHostingView(rootView: HUDView(vm: vm))
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(effectView)
        container.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: container.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        panel.contentView = container
        panel.onRightClick = { [weak self] in
            self?.vm.popUpMenu()
        }

        // 锚点记的是收起态窗口的左上角，窗口原点要往下减掉一个高度
        let box = primarySize
        collapsedSize = box
        let topLeft = restoredAnchor(for: box) ?? defaultAnchor(for: box)
        anchor = topLeft
        panel.setFrame(
            NSRect(x: topLeft.x, y: topLeft.y - box.height, width: box.width, height: box.height),
            display: false
        )
        applyCardShape(expanded: vm.isExpanded, size: panel.frame.size)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidMove(_:)),
            name: NSWindow.didMoveNotification,
            object: panel
        )
    }

    private func defaultAnchor(for size: NSSize) -> NSPoint {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: visible.maxX - size.width - 24, y: visible.maxY - 24)
    }

    private func restoredAnchor(for size: NSSize) -> NSPoint? {
        guard let saved = vm.savedAnchor() else { return nil }
        // 屏幕布局可能已变化，位置不在任何屏幕内则丢弃
        let frame = NSRect(x: saved.x, y: saved.y - size.height, width: size.width, height: size.height)
        let overlap: (NSScreen) -> CGFloat = { screen in
            let hit = screen.frame.intersection(frame)
            return hit.width * hit.height
        }
        guard let screen = NSScreen.screens.max(by: { overlap($0) < overlap($1) }), overlap(screen) > 0 else { return nil }

        // 位置被屏幕边缘挡掉一部分时拉回可见区域，保证圆环完整可见
        let visible = screen.visibleFrame
        let minY = visible.minY + size.height
        return NSPoint(
            x: min(max(saved.x, visible.minX), max(visible.minX, visible.maxX - size.width)),
            y: min(max(saved.y, minY), max(minY, visible.maxY))
        )
    }

    // MARK: - 设置

    private func applySettings() {
        panel.level = vm.alwaysOnTop ? .floating : .normal
        panel.alphaValue = CGFloat(vm.opacity)
        syncWindowSize()
    }

    private func presentLaunchAtLoginError() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "无法设置开机自动启动"
        alert.informativeText = "请先把 MemoryMoni.app 移动到「应用程序」文件夹，然后重新打开再试。"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    // MARK: - 拖动

    /// 系统背景拖动要看点中的是哪个视图，点在 SwiftUI 子视图上时经常拖不动；
    /// 这里在应用层统一接管：按在悬浮窗上就一定能拖走
    private func installDragMonitor() {
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.handleMouse(event)
            return event
        }
    }

    private func handleMouse(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            guard event.window === panel else { return }
            let location = NSEvent.mouseLocation
            pressLocation = location
            pressInLockArea = isLockHit(location)
            didMove = false
            beginDrag(mouseOnScreen: location)
        case .leftMouseDragged:
            guard vm.isDragging else { return }
            let location = NSEvent.mouseLocation
            guard NSEvent.pressedMouseButtons & 1 != 0 else {
                finishPress(mouseOnScreen: location)
                return
            }
            // 还没超过点击阈值：窗口先不动，松开时算点击
            if !didMove, let start = pressLocation,
               hypot(location.x - start.x, location.y - start.y) <= Self.clickSlop {
                return
            }
            didMove = true
            continueDrag(mouseOnScreen: location)
        case .leftMouseUp:
            guard vm.isDragging else { return }
            finishPress(mouseOnScreen: NSEvent.mouseLocation)
        default:
            break
        }
    }

    /// 松开左键：按下后没怎么移动就是点击，切换锁定；否则按拖动收尾
    private func finishPress(mouseOnScreen: NSPoint) {
        let wasClick = !didMove
        let inLockArea = pressInLockArea
        pressLocation = nil
        pressInLockArea = false
        didMove = false
        endDrag(mouseOnScreen: mouseOnScreen)
        // 只有点在圆球或小锁上才切换锁定，点在别处什么都不做
        if wasClick, inLockArea { vm.toggleLock() }
    }

    private func beginDrag(mouseOnScreen: NSPoint) {
        vm.cancelHover()
        vm.isDragging = true

        let frame = panel.frame
        let primary = primaryRect(in: frame)
        // 记下两个偏移：拖动途中窗口尺寸即使被内容撑大，主体也始终跟着鼠标
        dragRingOffset = NSPoint(x: primary.minX - frame.minX, y: primary.minY - frame.minY)
        dragGrabOffset = NSPoint(x: mouseOnScreen.x - primary.minX, y: mouseOnScreen.y - primary.minY)
        startDragWatchdog()
    }

    /// 主体（圆球或横条）左上角 = 鼠标位置 - 按下时的偏移。
    /// 不做增量累加：贴边被夹住后往回拖能立刻跟手，不会留下错位
    private func continueDrag(mouseOnScreen: NSPoint) {
        var primaryOrigin = NSPoint(
            x: mouseOnScreen.x - dragGrabOffset.x,
            y: mouseOnScreen.y - dragGrabOffset.y
        )

        // 主体不离开屏幕：鼠标被屏幕边缘挡住时正好贴边。
        // 否则从中间抓住往边上拖，鼠标停在边缘，主体会离边缘还差一截
        let box = primarySize
        let center = NSPoint(x: primaryOrigin.x + box.width / 2, y: primaryOrigin.y + box.height / 2)
        if let visible = visibleFrame(containing: center) {
            primaryOrigin.x = min(max(primaryOrigin.x, visible.minX), max(visible.minX, visible.maxX - box.width))
            primaryOrigin.y = min(max(primaryOrigin.y, visible.minY), max(visible.minY, visible.maxY - box.height))
        }

        let origin = NSPoint(x: primaryOrigin.x - dragRingOffset.x, y: primaryOrigin.y - dragRingOffset.y)
        guard origin != panel.frame.origin else { return }
        panel.setFrameOrigin(origin)
        // 锚点直接取主体位置，不从窗口反推，窗口尺寸变化时也不会算错
        anchor = NSPoint(x: primaryOrigin.x, y: primaryOrigin.y + box.height)
        vm.saveAnchor(anchor!)
    }

    private func endDrag(mouseOnScreen: NSPoint) {
        dragWatchdog?.invalidate()
        dragWatchdog = nil
        vm.isDragging = false
        updateAnchor(from: panel.frame)
        // 拖到另一侧时立刻换边：圆环留在原位，详情换到另一侧
        updateExpandDirection()
        vm.setHover(panel.frame.contains(mouseOnScreen))
        syncWindowSize()
    }

    /// 拖动期间定时核对左键状态：松开事件万一被别的视图吃掉，也不会一直卡在拖动状态
    private func startDragWatchdog() {
        dragWatchdog?.invalidate()
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self, self.vm.isDragging else { return }
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            self.finishPress(mouseOnScreen: NSEvent.mouseLocation)
        }
        RunLoop.main.add(timer, forMode: .common)
        dragWatchdog = timer
    }

    // MARK: - 尺寸与位置

    /// 展开态的窗口尺寸由 Auto Layout 跟着内容变，位置只在拖动时改，
    /// 所以只在收起态用移动通知兜底更新锚点
    @objc private func windowDidMove(_ notification: Notification) {
        guard !isAdjustingFrame, !vm.isDragging, !vm.isExpanded else { return }
        updateAnchor(from: panel.frame)
    }

    /// 收起态窗口的尺寸：圆环面板是圆球，横条面板是横条
    private var primarySize: NSSize {
        vm.hudStyle == .bar
            ? NSSize(width: HUDMetrics.barWindowWidth, height: HUDMetrics.barWindowHeight)
            : NSSize(width: HUDMetrics.ringBox, height: HUDMetrics.ringBox)
    }

    /// 收起态的主体（圆球或横条）在窗口里的位置。
    /// 圆环面板向左展开时圆球在窗口右边；横条面板向下展开时横条在窗口顶部，向上展开时在底部
    private func primaryRect(in frame: NSRect) -> NSRect {
        let box = primarySize
        if vm.hudStyle == .bar {
            let y = vm.isExpanded && vm.expandsUp ? frame.minY : frame.maxY - box.height
            return NSRect(x: frame.minX, y: y, width: box.width, height: box.height)
        }
        // 向左展开时圆球在窗口右边，否则圆环左边还有一列小锁
        let x = vm.isExpanded ? (vm.expandsLeft ? frame.maxX - box.width : frame.minX + HUDMetrics.lockColumn) : frame.minX
        return NSRect(x: x, y: frame.maxY - box.height, width: box.width, height: box.height)
    }

    /// 锁定用的点击区域：圆环面板是圆球和小锁，横条面板是整条横条
    private func isLockHit(_ point: NSPoint) -> Bool {
        let primary = primaryRect(in: panel.frame)
        if vm.hudStyle == .bar { return primary.contains(point) }

        let center = NSPoint(x: primary.midX, y: primary.midY)
        if hypot(point.x - center.x, point.y - center.y) <= HUDMetrics.ringBox / 2 { return true }
        guard vm.isExpanded else { return false }
        // 小锁在圆球左边那一列，垂直居中
        let lockRect = NSRect(
            x: primary.minX - HUDMetrics.lockColumn + HUDMetrics.padding,
            y: center.y - HUDMetrics.lockSize / 2,
            width: HUDMetrics.lockSize,
            height: HUDMetrics.lockSize
        )
        return lockRect.contains(point)
    }

    /// 锚点始终记的是收起态窗口的左上角
    private func updateAnchor(from frame: NSRect) {
        let primary = primaryRect(in: frame)
        anchor = NSPoint(x: primary.minX, y: primary.maxY)
        vm.saveAnchor(anchor!)
    }

    private func visibleFrame(containing point: NSPoint) -> NSRect? {
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
            return screen.visibleFrame
        }
        return (panel.screen ?? NSScreen.main)?.visibleFrame
    }

    /// 展开方向：圆环右侧放不下展开宽度时，详情改到左边展开。
    /// 展开和松开拖动时各判定一次，拖动途中不来回跳
    private func updateExpandDirection() {
        guard vm.isExpanded, let anchor else { return }
        guard let visible = visibleFrame(containing: anchor) else { return }
        // 横条面板的上下方向要等详细页高度量出来才能定，在 syncBarWindow 里判定
        guard vm.hudStyle == .ring else { return }
        vm.expandsLeft = anchor.x - HUDMetrics.lockColumn + expandedWidth > visible.maxX
    }

    /// 收起态是圆形，展开态是直角矩形。
    /// 系统阴影只画在窗口边界之外，圆形四角会露出没有阴影的亮块，所以收起态关闭阴影。
    private func applyCardShape(expanded: Bool, size: NSSize) {
        panel.hasShadow = expanded

        // 材质始终铺满整个窗口：圆环面板收起态是圆形、展开态是直角矩形；横条面板始终是小圆角
        effectView.frame = NSRect(origin: .zero, size: size)
        let radius: CGFloat
        if vm.hudStyle == .bar {
            radius = HUDMetrics.barCornerRadius
        } else {
            radius = expanded ? 0 : min(size.width, size.height) / 2
        }

        guard let layer = effectView.layer else { return }
        layer.masksToBounds = true
        let current = layer.presentation()?.cornerRadius ?? layer.cornerRadius
        guard abs(layer.cornerRadius - radius) > 0.01 || abs(current - radius) > 0.01 else { return }

        if abs(current - radius) > 0.01 {
            let animation = CABasicAnimation(keyPath: "cornerRadius")
            animation.fromValue = current
            animation.toValue = radius
            animation.duration = 0.2
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(animation, forKey: "cornerRadius")
        }
        layer.cornerRadius = radius
    }

    /// 让窗口尺寸跟随 SwiftUI 内容，展开时保持圆环不动并避免超出屏幕。
    /// 窗口尺寸由 Auto Layout 跟着内容即时变化，这里只负责把位置摆对，不做帧动画：
    /// 向左展开时窗口若从屏幕外滑进来，圆环会先跑出屏幕
    private func syncWindowSize() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, let anchor = self.anchor else { return }
            // 拖动中不改窗口，否则会跟鼠标抢位置
            guard !self.vm.isDragging else { return }

            if self.vm.hudStyle == .bar {
                self.syncBarWindow(anchor: anchor)
                return
            }

            self.hostingView.layoutSubtreeIfNeeded()
            let size = self.hostingView.fittingSize
            guard size.width > 1, size.height > 1 else { return }

            if self.vm.isExpanded {
                self.expandedWidth = size.width
            } else {
                self.collapsedSize = size
            }

            let targetSize = self.vm.isExpanded ? size : self.collapsedSize
            // 圆环在窗口里的横向位置：收起态就是窗口左边；展开态向左时靠窗口右边，否则左边留一列小锁
            let ringInset: CGFloat
            if self.vm.isExpanded {
                ringInset = self.vm.expandsLeft ? targetSize.width - HUDMetrics.ringBox : HUDMetrics.lockColumn
            } else {
                ringInset = 0
            }
            var origin = NSPoint(x: anchor.x - ringInset, y: anchor.y - targetSize.height)

            // 展开后的窗口不能超出屏幕，可以贴边。锚点不动：收起后圆环回到用户放的位置
            if let visible = self.visibleFrame(containing: anchor) {
                let minX = visible.minX
                let maxX = max(minX, visible.maxX - targetSize.width)
                let minY = visible.minY
                let maxY = max(minY, visible.maxY - targetSize.height)
                origin = NSPoint(x: min(max(origin.x, minX), maxX), y: min(max(origin.y, minY), maxY))
            }

            self.applyCardShape(expanded: self.vm.isExpanded, size: targetSize)

            let frame = NSRect(origin: origin, size: targetSize)
            guard frame != panel.frame else { return }

            self.isAdjustingFrame = true
            panel.setFrame(frame, display: true)
            self.isAdjustingFrame = false
        }
    }

    /// 横条面板：横条始终留在锚点位置，详细页向下展开；向下空间不够时改到横条上方。
    /// 两侧都放不下完整详细页时，详细页按剩余空间限高并可滚动，窗口不挪动，
    /// 这样横条不会在展开时跳走，鼠标也不会掉出窗口
    private func syncBarWindow(anchor: NSPoint) {
        let barHeight = HUDMetrics.barWindowHeight
        let visible = visibleFrame(containing: anchor)

        if vm.isExpanded {
            // 向下可用空间 = 锚点到可见区底边；向上可用空间 = 可见区顶边到横条底边
            let down = visible.map { anchor.y - $0.minY } ?? 400
            let up = visible.map { $0.maxY - (anchor.y - barHeight) } ?? 400
            vm.expandsUp = up > down
            let room = max(0, (vm.expandsUp ? up : down) - barHeight - HUDMetrics.padding)
            let detail = vm.barContentHeight > 0 ? min(vm.barContentHeight, room) : room
            if abs(vm.barDetailHeight - detail) > 0.5 {
                vm.barDetailHeight = detail
                // 视图要下一轮才按新高度排版，再同步一次
                DispatchQueue.main.async { [weak self] in self?.syncWindowSize() }
            }
        } else if vm.barDetailHeight != 0 {
            vm.barDetailHeight = 0
            DispatchQueue.main.async { [weak self] in self?.syncWindowSize() }
        }

        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        guard size.width > 1, size.height > 1 else { return }
        if !vm.isExpanded { collapsedSize = size }

        let targetSize = vm.isExpanded ? size : collapsedSize
        // 向下展开时窗口顶边就是锚点；向上展开时横条在窗口底部
        var origin = NSPoint(x: anchor.x, y: vm.expandsUp ? anchor.y - barHeight : anchor.y - targetSize.height)
        if let visible {
            origin.x = min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - targetSize.width))
        }

        applyCardShape(expanded: vm.isExpanded, size: targetSize)

        let frame = NSRect(origin: origin, size: targetSize)
        guard frame != panel.frame else { return }
        isAdjustingFrame = true
        panel.setFrame(frame, display: true)
        isAdjustingFrame = false
    }
}
