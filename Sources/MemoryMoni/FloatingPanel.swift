import AppKit

/// 不抢焦点的无边框悬浮窗
final class FloatingPanel: NSPanel {
    /// 右键回调：SwiftUI 视图不处理右键时，事件会传到窗口这一层
    var onRightClick: (() -> Void)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 88, height: 88),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        // 所有桌面可见、随全屏应用显示、不参与窗口切换
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // 拖动由 AppDelegate 的事件监视器接管：系统背景拖动依赖命中视图，
        // 点在 SwiftUI 子视图上时经常拖不动
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = true
        isExcludedFromWindowsMenu = true
    }

    /// 位置由 AppDelegate 按圆环夹取。系统默认会把整个窗口拉回屏幕，
    /// 展开态窗口比圆环大得多，圆环就会偏离鼠标
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func rightMouseDown(with event: NSEvent) {
        if let onRightClick {
            onRightClick()
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
