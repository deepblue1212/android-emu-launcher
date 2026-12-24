# 安卓模拟启动器

一个本地安卓模拟器（AVD）管理工具，装在 `/Applications` 里，跟任何项目目录无关。本仓库是它的完整 Swift / SwiftUI 源码、使用说明，以及这台电脑上安装、下载、配置模拟器的实测记录。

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

## 这台电脑上的安装与下载记录（2026-12-01 实测）

环境：Apple Silicon（arm64），macOS 27.2.1。**没有装 Android Studio，也没有用 Homebrew**；模拟器全套直接来自 Google 的 Android SDK 命令行工具，装在默认位置 `~/Library/Android/sdk`（约 5.9 GB），由启动器 App 负责管理。

### 安装时间线

| 时间 | 动作 | 证据 |
| --- | --- | --- |
| 2026-12-01 16:40 | 下载并解压 Android SDK Command-line Tools 到 `~/Library/Android/sdk/cmdline-tools/latest`（自带 `sdkmanager` / `avdmanager`） | `cmdline-tools` 目录与 `source.properties`（cmdline-tools 12.0，147 MB） |
| 2026-12-01 16:44 | 接受 SDK 许可，生成 8 个许可文件（`android-sdk-license`、`android-sdk-arm-dbt-license`、`android-sdk-preview-license`、`android-googletv-license`、`android-googlexr-license`、`google-gdk-license`、`microxr-sysimage-license`、`mips-android-sysimage-license`） | `~/Library/Android/sdk/licenses/` |
| 2026-12-01 17:04 | 安装 `platform-tools` 37.0.3（`adb`、`fastboot`） | `platform-tools/source.properties` |
| 2026-12-01 17:40 | 安装系统镜像 `system-images;android-34;google_apis;arm64-v8a`（rev 14） | `system-images/.../source.properties` |
| 2026-12-01 17:43 | 安装 `emulator` 37.3.10（build 16970787）；创建 AVD `whhx_test` | `emulator/source.properties`、`~/.android/avd/whhx_test.ini` |
| 2026-12-02 19:56 | 安装 `build-tools;34.0.0`（App 用其中的 `aapt2` 读取 APK 信息） | `build-tools/34.0.0/source.properties` |
| 2026-12-20 19:40 | 安装 `platforms;android-34` | `platforms/android-34` |

说明：`~/Downloads` 里已经找不到当初下载的压缩包，shell 历史里也没有留下 `sdkmanager` 命令；上面的时间线由各 SDK 目录的安装时间戳和包内 `package.xml` / `source.properties` 还原。

### 下载清单（SDK 组件）

| 组件 | 路径（相对 `~/Library/Android/sdk/`） | 版本 | 占用 | 安装日期 | 用途 |
| --- | --- | --- | --- | --- | --- |
| Command-line Tools | `cmdline-tools/latest` | 12.0 | 147 MB | 12-01 | `sdkmanager` / `avdmanager` |
| Platform-Tools | `platform-tools` | 37.0.3 | 38 MB | 12-01 | `adb` / `fastboot` |
| Emulator | `emulator` | 37.3.10（build 16970787） | 1.2 GB | 12-01 | QEMU 模拟器本体 |
| System Image | `system-images/android-34/google_apis/arm64-v8a` | API 34 / Google APIs / arm64-v8a / rev 14 | 4.2 GB | 12-01 | Android 14 系统镜像 |
| Build-Tools | `build-tools/34.0.0` | 34.0.0 | 187 MB | 12-02 | `aapt2` 解析 APK |
| Platform | `platforms/android-34` | android-34 | 126 MB | 12-20 | 平台定义 |

### JDK

本机目前**没有安装 JDK**：`~/jdk` 不存在，`/usr/libexec/java_home` 和 `java` 命令都找不到可用运行时。App 的 `JDKLocator` 依次探测 `~/jdk/jdk17/Contents/Home`、`~/jdk/jdk21/Contents/Home`、`/Library/Java/JavaVirtualMachines/jdk-17.jdk/Contents/Home`、`/opt/homebrew/opt/openjdk@17/...`；守护脚本里固定 `export JAVA_HOME="$HOME/jdk/jdk17/Contents/Home"`。运行模拟器本身不需要 JDK，只有重建环境时再跑 `sdkmanager` / `avdmanager` 才需要先装 JDK 17。

### 从零重建的等价命令

```bash
# 需要先有 JDK 17+（sdkmanager 依赖 Java）
SDK="$HOME/Library/Android/sdk"
SM="$SDK/cmdline-tools/latest/bin/sdkmanager"

# 1) 下载 SDK 组件
"$SM" --sdk_root="$SDK" \
  "platform-tools" "emulator" "platforms;android-34" "build-tools;34.0.0" \
  "system-images;android-34;google_apis;arm64-v8a"

# 2) 接受许可
yes | "$SM" --sdk_root="$SDK" --licenses

# 3) 创建 AVD（Pixel 6 / Android 14 / 无 Play Store）
"$SDK/cmdline-tools/latest/bin/avdmanager" create avd -n whhx_test \
  -k "system-images;android-34;google_apis;arm64-v8a" -d pixel_6
```

## 模拟器配置（AVD `whhx_test`）

AVD 配置在 `~/.android/avd/whhx_test.avd/config.ini`，由 `avdmanager` 生成后基本保持默认：

| 项目 | 值 |
| --- | --- |
| AVD 名称 / 目标 | `whhx_test` / `android-34`（Android 14，API 34） |
| 设备模板 | Pixel 6（`hw.device.name = pixel_6`，Google） |
| 系统镜像 | `system-images/android-34/google_apis/arm64-v8a`（Google APIs，无 Play Store） |
| ABI / CPU | arm64-v8a / `hw.cpu.ncore = 4` |
| 屏幕 | 1080 × 2400，420 dpi（`hw.lcd.density = 420`） |
| 分区 | `disk.dataPartition.size = 6442450944`（6 GB）；cache 66 MB |
| config.ini 里的内存 | `hw.ramSize = 1536M`、`vm.heapSize = 228M`（运行时被 App 的 `-memory 4096` 覆盖） |
| 显卡 | `hw.gpu.enabled = no`、`hw.gpu.mode = auto`（运行时被 App 的 `-gpu host` 覆盖） |
| 相机 | 后置 emulated，前置无 |
| AVD 目录体积 | 约 8.9 GB（含 `userdata-qemu.img.qcow2` 约 4.86 GB 和 `snapshots/default_boot` 快照） |

### 启动器里的设置（UserDefaults：`com.hongfu.androidemulauncher`）

实际落盘的只有 `memoryMB = 4096`、`showSystemApps = 1` 和窗口位置；其余未改动的项取 `Settings.swift` 的内置默认值。

| 设置项 | 值 | 对应的启动参数 |
| --- | --- | --- |
| 默认设备 `primaryAVD` | `whhx_test` | `-avd whhx_test` |
| 端口 | 第一个 AVD 固定 5554（serial `emulator-5554`） | `-port 5554` |
| 显卡模式 `gpuMode` | `host`（Metal 硬件加速，推荐） | `-gpu host` |
| 内存 `memoryMB` | 4096（实际落盘） | `-memory 4096` |
| CPU 核心 `cores` | 4 | `-cores 4` |
| 冷启动 `coldBoot` | `true`（不加载快照） | `-no-snapshot-load` |
| 静音 `noAudio` | `true` | `-no-audio` |
| 无开机动画 `noBootAnim` | 固定 `true` | `-no-boot-anim` |
| SELinux | 固定写入守护脚本（免 root 拿 permissive） | `-selinux permissive` |
| 网络 | 固定 | `-netdelay none -netspeed full` |
| 崩溃统计 | 固定关闭 | `-no-metrics` |
| 装完自动打开 `autoLaunchAfterInstall` | `true` | — |
| 日志自动滚动 `followLog` | `true` | — |
| 显示系统应用 `showSystemApps` | `1`（实际落盘；代码默认 `false`） | — |
| 截图目录 `screenshotDir` | `~/Pictures/飞牛截图` | — |

### 实际完整启动命令

`~/whhx/emu-daemon.sh` 最后一行 `exec` 展开后就是：

```bash
~/Library/Android/sdk/emulator/emulator \
  -avd whhx_test -port 5554 \
  -no-snapshot-load -no-boot-anim \
  -gpu host -selinux permissive \
  -memory 4096 -cores 4 -no-audio \
  -netdelay none -netspeed full -no-metrics
```

### 常驻守护（launchd）

- 标签：`com.hongfu.flynniu.emulator`，配置在 `~/Library/LaunchAgents/com.hongfu.flynniu.emulator.plist`
- 执行：`/bin/bash ~/whhx/emu-daemon.sh`（脚本版本 3，由 App 自动生成，手改会被覆盖）
- 环境变量：`ANDROID_HOME` / `ANDROID_SDK_ROOT` = `~/Library/Android/sdk`，`JAVA_HOME` = `~/jdk/jdk17/Contents/Home`，`HOME`
- launchd 选项：`RunAtLoad = true`（加载即启动、开机自启），`KeepAlive.SuccessfulExit = false`（非正常退出就拉起），`ThrottleInterval = 15` 秒，`ExitTimeOut = 60` 秒，`ProcessType = Adaptive`，`LimitLoadToSessionType = Aqua`
- 输出重定向：`~/Library/Logs/FlyNiuEmu/emulator-whhx-test.out` 与 `.err`
- 守护脚本自身逻辑：daemon 日志超过 5 MB 只留尾部 1 MB；崩溃熔断（10 分钟内被拉起 ≥ 3 次则退避 300 秒后正常退出）；目录锁 + pid 的单实例锁；先探测 `emulator-5554` 状态、等旧实例离线，清理残留 `*.lock`，再 `exec` 拉起模拟器
- 守护日志 `~/Library/Logs/FlyNiuEmu/daemon-whhx-test.log` 每条都是「启动 emulator -avd whhx_test -port 5554」；现存日志里最早一条是 2026-12-15 19:48:59

## 下载 / 装进模拟器的应用（APK）

| 文件 | 大小 / 时间 | 记录 |
| --- | --- | --- |
| `~/Downloads/com.eastsim.whhx.learning.apk` | 36,426,753 字节，2026-12-20 17:59 | 模拟器日志显示执行过 `adb -s emulator-5554 install -r -t ~/Downloads/com.eastsim.whhx.learning.apk`，报错 `INSTALL_FAILED_UPDATE_INCOMPATIBLE`（设备上已有同包名但签名不同的版本） |
| `~/Downloads/学习考试助手.apk` | 23,669,051 字节，2026-12-20 17:55 | 模拟器日志里没有找到它的安装记录 |

- 现有截图：`~/Pictures/飞牛截图/emu-20261202-202931.png`（2026-12-02 20:29）
- AVD 里保存了 `default_boot` 快照（`snapshots/default_boot/`，含 4 GB 的 `ram.bin` 等）
- 写这份记录时（2026-12-24 20:45–20:48）模拟器**未在运行**：`pgrep` 找不到 `qemu-system` / `emulator`，`adb devices` 为空；launchd 里已注册 `com.hongfu.flynniu.emulator`（`launchctl list` 有该标签，上次退出码 0）。因此 AVD 内最终装了哪些第三方应用，需启动模拟器后用 `adb shell pm list packages -3` 再核对。

---

以下为 App 本身的使用说明。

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
