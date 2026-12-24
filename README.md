# 安卓模拟启动器

一个本地安卓模拟器（AVD）管理工具，装在 `/Applications` 里，跟任何项目目录无关。本仓库是它的完整 Swift / SwiftUI 源码与使用说明。

## 仓库结构

| 路径 | 说明 |
| --- | --- |
| `Sources/FlyNiuEmu/FeiNiuApp.swift` | 应用入口（`@main`）与 AppDelegate |
| `Sources/FlyNiuEmu/Views.swift` | 主界面、日志面板、拖放区、设置界面 |
| `Sources/FlyNiuEmu/Model.swift` | 核心状态机与业务逻辑（启动、安装、截图等） |
| `Sources/FlyNiuEmu/Apps.swift` | APK / APKS / XAPK 解析、应用列表、安装与卸载 |
| `Sources/FlyNiuEmu/AVD.swift` | AVD 与设备（adb devices）枚举 |
| `Sources/FlyNiuEmu/Daemon.swift` | 常驻守护：守护脚本与 launchd 配置维护 |
| `Sources/FlyNiuEmu/Env.swift` | 运行环境探测（sdk、adb、emulator 等） |
| `Sources/FlyNiuEmu/ProcessRunner.swift` | 子进程执行、输出采集、JDK 定位 |
| `Sources/FlyNiuEmu/Settings.swift` | 用户设置持久化 |
| `Resources/AppIcon.icns` | 应用图标 |
| `build.sh` | 重新编译脚本（swiftc → .app → ad-hoc 签名） |
| `build/安卓模拟启动器.app` | 已编译产物 |

## 位置

- 应用：`/Applications/安卓模拟启动器.app`
- 源码：本仓库（本机位于 `~/Library/Application Support/安卓模拟启动器/源码`）
- 日志：`~/Library/Logs/FlyNiuEmu/`
- 截图：`~/Pictures/飞牛截图/`
- 应用图标缓存：`~/Library/Caches/com.hongfu.androidemulauncher/`

## 日常用法

打开 App 就会自动显示模拟器状态（每 2.5 秒刷新一次）。

- 没启动 → 点「启动模拟器」。启动过程中会显示"等待设备连接 / 等待系统启动完成 / 已用 N 秒"。
- 已就绪 → 主按钮变成「打开模拟器窗口」，点了直接切到模拟器画面。
- 装应用 → 把 APK（也支持 .apks / .xapk / zip）拖进虚线框，或点「选择文件…」。装完会自动打开（可在开关里关掉）。
- 应用列表 → 显示中文名和图标，可以搜索、启动、停止、清除数据、卸载。
- 截图 → 存到 `~/Pictures/飞牛截图/`，并自动在 Finder 里定位。
- 「更多」→ 冷启动（清空快照）、重启 adb 服务、打开日志文件、查看环境信息。

## 常驻与自启

右下角「常驻/自启」开关控制 launchd 守护（`com.hongfu.flynniu.emulator`）。

- 打开：模拟器崩溃或退出后会被自动拉起，开机也会自动启动。
- 关闭：只是取消托管，不会立刻关掉模拟器。

要真正关掉模拟器，点「停止」（有二次确认）。

## 设置

齿轮按钮打开：

- 默认设备（有多个 AVD 时切换）
- 显卡模式：硬件加速（Metal，推荐）/ 软件渲染 / SwANGLE
- 内存、CPU 核心
- 冷启动开关（关掉后走快照，启动快很多）
- 截图保存目录、日志自动滚动

改动在下次启动模拟器时生效。

## 后台做了什么

App 会自己维护两样东西，手改会在下次打开 App 时被覆盖：

- `~/whhx/emu-daemon.sh` —— 守护脚本（启动参数、崩溃熔断、单实例锁、日志轮转）
- `~/Library/LaunchAgents/com.hongfu.flynniu.emulator.plist` —— launchd 配置

启动参数里已经带上 `-selinux permissive`（免 root 拿 permissive，给自动化用）和 `-gpu host`（Metal 硬件加速，截图/录屏不再报 readback 错误）。

## 出问题了看哪里

1. App 里的「运行日志」面板（可以只看问题、复制、导出）
2. `~/Library/Logs/FlyNiuEmu/daemon-*.log` —— 守护进程自己的事件
3. `~/Library/Logs/FlyNiuEmu/emulator-*.out` —— 模拟器原始输出（启动失败多半在这里）
4. 顶部如果出现橙色/红色横幅，点横幅上的按钮，一般就能修

## 重新编译

要求：macOS 13+，已安装 Xcode 命令行工具（Swift 工具链，arm64）。

在仓库根目录执行：

```bash
./build.sh
```

然后把 `build/安卓模拟启动器.app` 拷到 `/Applications` 覆盖即可。
