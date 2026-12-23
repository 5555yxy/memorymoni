import AppKit
import SwiftUI

/// 开发自测：把悬浮窗界面渲染成 PNG（收起/展开 × 深色/浅色），不启动应用
enum SnapshotRenderer {
    static func run() {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("memorymoni-shots")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let vm = MemoryViewModel()
        vm.loadSnapshotNow()

        let s = vm.stats
        print("total=\(s.total) used=\(s.used) app=\(s.app) wired=\(s.wired) compressed=\(s.compressed) cached=\(s.cached) free=\(s.free) swap=\(s.swapUsed)/\(s.swapTotal) pressure=\(s.pressure.rawValue)")
        print("network down=\(ByteFormat.rateValue(vm.network.down)) \(ByteFormat.rateUnit(vm.network.down)) up=\(ByteFormat.rateValue(vm.network.up)) \(ByteFormat.rateUnit(vm.network.up))")
        print("system cpu=\(ByteFormat.percent(vm.system.cpuUsage))% gpu=\(ByteFormat.percent(vm.system.gpuUsage))%")
        print("disk read=\(vm.disk.map { ByteFormat.rateValue($0.read) + " " + ByteFormat.rateUnit($0.read) } ?? "—") write=\(vm.disk.map { ByteFormat.rateValue($0.write) + " " + ByteFormat.rateUnit($0.write) } ?? "—")")
        let trends = vm.trendRecorder.snapshot(window: vm.trendWindow)
        print("trends memory=\(trends.memory.count) 点 cpu=\(trends.cpu.count) 点 diskRead=\(trends.diskRead.count) 点")

        let appearances: [(String, NSAppearance.Name)] = [("dark", .darkAqua), ("light", .aqua)]
        // 圆环面板：收起（未锁定）/ 向右展开 / 向左展开，展开两张用锁定态；最后一张是 CPU 每核心视图
        let ringVariants: [(String, Bool, Bool, Bool, Bool)] = [
            ("collapsed", false, false, false, false),
            ("expanded", true, false, true, false),
            ("expanded-left", true, true, true, false),
            ("expanded-cores", true, false, false, true)
        ]
        // 横条面板：收起 / 向下展开 / 向上展开 / 每核心视图
        let barVariants: [(String, Bool, Bool, Bool)] = [
            ("bar-collapsed", false, false, false),
            ("bar-expanded", true, false, false),
            ("bar-expanded-up", true, true, false),
            ("bar-expanded-cores", true, false, true)
        ]
        for (name, appearance) in appearances {
            vm.hudStyle = .ring
            for (label, expanded, left, locked, cores) in ringVariants {
                vm.isExpanded = expanded
                vm.expandsLeft = left
                vm.isLocked = locked
                vm.cpuShowsCores = cores
                let file = directory.appendingPathComponent("\(name)-\(label).png")
                render(vm: vm, appearance: appearance, to: file)
            }

            vm.hudStyle = .bar
            // 离屏渲染不量内容高度，直接给足空间让详细页整页显示
            vm.barDetailHeight = 2000
            for (label, expanded, up, cores) in barVariants {
                vm.isExpanded = expanded
                vm.expandsUp = up
                vm.isLocked = false
                vm.cpuShowsCores = cores
                let file = directory.appendingPathComponent("\(name)-\(label).png")
                render(vm: vm, appearance: appearance, to: file)
            }
        }
        print(directory.path)
    }

    private static func render(vm: MemoryViewModel, appearance: NSAppearance.Name, to url: URL) {
        let hosting = NSHostingView(rootView: HUDView(vm: vm))
        hosting.translatesAutoresizingMaskIntoConstraints = false

        // 与应用里一致：透明容器上叠材质和界面
        let container = NSView(frame: .zero)
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        container.addSubview(effect)
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        guard size.width > 1, size.height > 1 else { return }

        if vm.hudStyle == .bar {
            effect.layer?.cornerRadius = HUDMetrics.barCornerRadius
            effect.layer?.masksToBounds = true
        } else if !vm.isExpanded {
            effect.layer?.cornerRadius = min(size.width, size.height) / 2
            effect.layer?.masksToBounds = true
        }

        let inset: CGFloat = 48
        let canvas = WallpaperView(frame: NSRect(x: 0, y: 0, width: size.width + inset * 2, height: size.height + inset * 2))
        canvas.appearance = NSAppearance(named: appearance)
        container.frame = NSRect(x: inset, y: inset, width: size.width, height: size.height)
        effect.frame = NSRect(origin: .zero, size: size)
        canvas.addSubview(container)
        canvas.layoutSubtreeIfNeeded()

        guard let representation = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else { return }
        canvas.cacheDisplay(in: canvas.bounds, to: representation)
        let data = representation.representation(using: .png, properties: [:])
        try? data?.write(to: url)
    }
}

/// 模拟桌面壁纸与一个窗口，用来观察毛玻璃的通透效果
private final class WallpaperView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let gradient = NSGradient(
            starting: NSColor(calibratedRed: 0.22, green: 0.42, blue: 0.86, alpha: 1),
            ending: NSColor(calibratedRed: 0.78, green: 0.44, blue: 0.72, alpha: 1)
        )
        gradient?.draw(in: bounds, angle: -45)

        let windowRect = bounds.insetBy(dx: 22, dy: 22)
        NSColor(calibratedWhite: 0.96, alpha: 0.85).setFill()
        NSBezierPath(roundedRect: windowRect, xRadius: 12, yRadius: 12).fill()
    }
}
