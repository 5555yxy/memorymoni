import AppKit

/// 原生右键菜单。
/// SwiftUI 的 contextMenu 会随界面每秒刷新而重建，打开的子菜单会被刷掉，所以改用 NSMenu。
final class HUDMenuController: NSObject, NSMenuDelegate {
    private unowned let vm: MemoryViewModel
    private lazy var menu = makeMenu()

    private let opacityValues: [Double] = [1.0, 0.85, 0.7, 0.5]
    private let intervalValues: [Double] = [1.0, 2.0, 5.0]
    private let trendWindowValues: [Double] = [10.0, 30.0, 60.0]

    private var topItem = NSMenuItem()
    private var processesItem = NSMenuItem()
    private var launchItem = NSMenuItem()
    private var opacityMenu = NSMenu()
    private var intervalMenu = NSMenu()
    private var trendWindowMenu = NSMenu()
    private var styleMenu = NSMenu()
    private var ringStyleItem = NSMenuItem()
    private var barStyleItem = NSMenuItem()
    private var lockItem = NSMenuItem()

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
        processesItem = item("显示进程占用", action: #selector(toggleProcesses))
        launchItem = item("开机自动启动", action: #selector(toggleLaunchAtLogin))

        menu.addItem(styleSubmenu())
        menu.addItem(lockItem)
        menu.addItem(topItem)
        menu.addItem(processesItem)
        menu.addItem(submenu(title: "趋势窗口", values: trendWindowValues, action: #selector(setTrendWindow(_:)), into: &trendWindowMenu))
        menu.addItem(submenu(title: "不透明度", values: opacityValues, action: #selector(setOpacity(_:)), into: &opacityMenu))
        menu.addItem(submenu(title: "刷新频率", values: intervalValues, action: #selector(setInterval(_:)), into: &intervalMenu))
        menu.addItem(launchItem)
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

    private func item(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func submenu(title: String, values: [Double], action: Selector, into menu: inout NSMenu) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        for (index, value) in values.enumerated() {
            let child = item(title == "不透明度" ? "\(Int(value * 100))%" : "\(Int(value)) 秒", action: action)
            child.tag = index
            menu.addItem(child)
        }
        parent.submenu = menu
        return parent
    }

    // MARK: - 状态同步

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === self.menu {
            lockItem.state = vm.locksThumbnail ? .on : .off
            topItem.state = vm.alwaysOnTop ? .on : .off
            processesItem.state = vm.showProcesses ? .on : .off
            launchItem.state = vm.launchAtLogin ? .on : .off
        } else if menu === styleMenu {
            ringStyleItem.state = vm.hudStyle == .ring ? .on : .off
            barStyleItem.state = vm.hudStyle == .bar ? .on : .off
        } else if menu === trendWindowMenu {
            for (index, item) in trendWindowMenu.items.enumerated() {
                item.state = abs(vm.trendWindow - trendWindowValues[index]) < 0.01 ? .on : .off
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

    @objc private func toggleThumbnailLock() {
        vm.locksThumbnail.toggle()
    }

    @objc private func toggleAlwaysOnTop() {
        vm.alwaysOnTop.toggle()
    }

    @objc private func toggleProcesses() {
        vm.showProcesses.toggle()
    }

    @objc private func setTrendWindow(_ sender: NSMenuItem) {
        guard trendWindowValues.indices.contains(sender.tag) else { return }
        vm.trendWindow = trendWindowValues[sender.tag]
    }

    @objc private func toggleLaunchAtLogin() {
        vm.launchAtLogin.toggle()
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
