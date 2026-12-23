# MemoryMoni

> 本项目完全使用AI生成。

macOS 原生悬浮窗，实时显示内存、CPU、GPU、磁盘读写和网络上下行。Swift + AppKit + SwiftUI，SwiftPM 构建。

## 构建

需要 macOS 14 及以上，以及 Xcode 或 Command Line Tools。

```bash
swift build              # 调试构建
./scripts/build-app.sh   # 发布构建，打包出 build/MemoryMoni.app
```

## 使用

打开 `build/MemoryMoni.app`，屏幕右上角会出现一条横条，显示剩余内存和彩色内存占用条。鼠标移上去自动展开详细页，移开收起。

- 点击横条或圆环：锁定展开，再点一次解锁。
- 右键菜单：外观（横条面板 / 圆环面板）、锁定缩略图（不自动展开）、始终置顶、显示进程占用、趋势窗口、不透明度、刷新频率、开机自动启动。
- 点击 CPU 卡片：在总占用和每个核心之间切换。

## 目录

- `Sources/MemoryMoni/`：全部源码
- `Resources/Info.plist`：应用信息
- `scripts/build-app.sh`：打包脚本
