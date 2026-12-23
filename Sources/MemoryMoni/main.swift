import AppKit

// 自测用：把界面渲染成 PNG 后退出，不启动悬浮窗
if CommandLine.arguments.contains("--snapshot") {
    SnapshotRenderer.run()
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
