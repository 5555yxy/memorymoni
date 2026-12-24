import AppKit

/// 原生右键菜单。
/// SwiftUI 的 contextMenu 会随界面每秒刷新而重建，打开的子菜单会被刷掉，所以改用 NSMenu。
final class HUDMenuController: NSObject, NSMenuDelegate {
    private unowned let vm: MemoryViewModel
    private lazy var menu = makeMenu()

    private let opacityValues: [Double] = [1.0, 0.85, 0.7, 0.5]
    private let intervalValues: [Double] = [1.0, 2.0, 5.0]
    private let trendWindowValues: [Double] = [10.0, 30.0, 60.0, 300.0, 1800.0, 3600.0]
    private let processLimitValues: [Double] = [5.0, 10.0, 15.0]

    private var topItem = NSMenuItem()
    private var opacityMenu = NSMenu()
    private var intervalMenu = NSMenu()
    private var trendWindowMenu = NSMenu()
    private var processLimitMenu = NSMenu()
    private var styleMenu = NSMenu()
    private var ringStyleItem = NSMenuItem()
    private var barStyleItem = NSMenuItem()
    private var lockItem = NSMenuItem()
    private var widthItem = NSMenuItem()
    private var cpuViewMenu = NSMenu()
    private var cpuTotalItem = NSMenuItem()
    private var cpuCoresItem = NSMenuItem()

    init(vm: MemoryViewModel) {
        self.vm = vm
        super.init()
    }

    func popUp() {
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // MARK: - 构建

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        lockItem = item("锁定缩略图（不自动展开）", action: #selector(toggleThumbnailLock))
        topItem = item("始终置顶", action: #selector(toggleAlwaysOnTop))

        widthItem = item("恢复默认宽度", action: #selector(resetDetailWidth))
        menu.addItem(styleSubmenu())
        menu.addItem(widthItem)
        menu.addItem(cpuViewSubmenu())
        menu.addItem(lockItem)
        menu.addItem(topItem)
        menu.addItem(submenu(title: "显示进程数", values: processLimitValues, label: { "\(Int($0)) 个" }, action: #selector(setProcessLimit(_:)), into: &processLimitMenu))
        menu.addItem(submenu(title: "趋势窗口", values: trendWindowValues, label: trendWindowLabel, action: #selector(setTrendWindow(_:)), into: &trendWindowMenu))
        menu.addItem(submenu(title: "不透明度", values: opacityValues, action: #selector(setOpacity(_:)), into: &opacityMenu))
        menu.addItem(submenu(title: "刷新频率", values: intervalValues, action: #selector(setInterval(_:)), into: &intervalMenu))
        menu.addItem(.separator())
        menu.addItem(item("退出 MemoryMoni", action: #selector(quit)))
        return menu
    }

    /// 外观子菜单：圆环面板 / 横条面板
    private func styleSubmenu() -> NSMenuItem {
        ringStyleItem = item("圆环面板", action: #selector(useRingStyle))
        barStyleItem = item("横条面板", action: #selector(useBarStyle))
        styleMenu = NSMenu()
        styleMenu.autoenablesItems = false
        styleMenu.delegate = self
        styleMenu.addItem(ringStyleItem)
        styleMenu.addItem(barStyleItem)

        let parent = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        parent.submenu = styleMenu
        return parent
    }

    /// CPU 视图子菜单：总占用 / 每个核心
    private func cpuViewSubmenu() -> NSMenuItem {
        cpuTotalItem = item("总占用", action: #selector(useCPUTotal))
        cpuCoresItem = item("每个核心", action: #selector(useCPUCores))
        cpuViewMenu = NSMenu()
        cpuViewMenu.autoenablesItems = false
        cpuViewMenu.delegate = self
        cpuViewMenu.addItem(cpuTotalItem)
        cpuViewMenu.addItem(cpuCoresItem)

        let parent = NSMenuItem(title: "CPU 视图", action: nil, keyEquivalent: "")
        parent.submenu = cpuViewMenu
        return parent
    }

    private func item(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func submenu(title: String, values: [Double], label: ((Double) -> String)? = nil, action: Selector, into menu: inout NSMenu) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        for (index, value) in values.enumerated() {
            let text = label?(value) ?? (title == "不透明度" ? "\(Int(value * 100))%" : "\(Int(value)) 秒")
            let child = item(text, action: action)
            child.tag = index
            menu.addItem(child)
        }
        parent.submenu = menu
        return parent
    }

    /// 趋势窗口的菜单文字：10 秒 / 30 秒 / 60 秒 / 5 分钟 / 30 分钟 / 1 小时
    private func trendWindowLabel(_ value: Double) -> String {
        if value >= 3600 { return "\(Int(value / 3600)) 小时" }
        if value > 60 { return "\(Int(value / 60)) 分钟" }
        return "\(Int(value)) 秒"
    }

    // MARK: - 状态同步

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === self.menu {
            lockItem.state = vm.locksThumbnail ? .on : .off
            topItem.state = vm.alwaysOnTop ? .on : .off
        } else if menu === styleMenu {
            ringStyleItem.state = vm.hudStyle == .ring ? .on : .off
            barStyleItem.state = vm.hudStyle == .bar ? .on : .off
        } else if menu === cpuViewMenu {
            cpuTotalItem.state = vm.cpuShowsCores ? .off : .on
            cpuCoresItem.state = vm.cpuShowsCores ? .on : .off
        } else if menu === trendWindowMenu {
            for (index, item) in trendWindowMenu.items.enumerated() {
                item.state = abs(vm.trendWindow - trendWindowValues[index]) < 0.01 ? .on : .off
            }
        } else if menu === processLimitMenu {
            for (index, item) in processLimitMenu.items.enumerated() {
                item.state = vm.processLimit == Int(processLimitValues[index]) ? .on : .off
            }
        } else if menu === opacityMenu {
            for (index, item) in opacityMenu.items.enumerated() {
                item.state = abs(vm.opacity - opacityValues[index]) < 0.01 ? .on : .off
            }
        } else if menu === intervalMenu {
            for (index, item) in intervalMenu.items.enumerated() {
                item.state = abs(vm.refreshInterval - intervalValues[index]) < 0.01 ? .on : .off
            }
        }
    }

    // MARK: - 动作

    @objc private func useRingStyle() {
        vm.hudStyle = .ring
    }

    @objc private func useBarStyle() {
        vm.hudStyle = .bar
    }

    @objc private func useCPUTotal() {
        vm.cpuShowsCores = false
    }

    @objc private func useCPUCores() {
        vm.cpuShowsCores = true
    }

    @objc private func resetDetailWidth() {
        vm.resetDetailWidth()
    }

    @objc private func toggleThumbnailLock() {
        vm.locksThumbnail.toggle()
    }

    @objc private func toggleAlwaysOnTop() {
        vm.alwaysOnTop.toggle()
    }

    @objc private func setTrendWindow(_ sender: NSMenuItem) {
        guard trendWindowValues.indices.contains(sender.tag) else { return }
        vm.trendWindow = trendWindowValues[sender.tag]
    }

    @objc private func setProcessLimit(_ sender: NSMenuItem) {
        guard processLimitValues.indices.contains(sender.tag) else { return }
        vm.processLimit = Int(processLimitValues[sender.tag])
    }

    @objc private func setOpacity(_ sender: NSMenuItem) {
        guard opacityValues.indices.contains(sender.tag) else { return }
        vm.opacity = opacityValues[sender.tag]
    }

    @objc private func setInterval(_ sender: NSMenuItem) {
        guard intervalValues.indices.contains(sender.tag) else { return }
        vm.refreshInterval = intervalValues[sender.tag]
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
