import Foundation
import SwiftUI
import AppKit

/// 启动阶段
enum BootPhase: Equatable, Sendable {
    case idle
    case preparing
    case launching
    case waitingADB
    case waitingBoot
    case initializing
    case ready
    case failed(String)

    var text: String {
        switch self {
        case .idle: return "未启动"
        case .preparing: return "准备中"
        case .launching: return "正在启动虚拟机"
        case .waitingADB: return "等待设备连接"
        case .waitingBoot: return "等待系统启动完成"
        case .initializing: return "正在初始化系统设置"
        case .ready: return "已就绪"
        case .failed(let m): return m
        }
    }
    var isWorking: Bool {
        switch self {
        case .preparing, .launching, .waitingADB, .waitingBoot, .initializing: return true
        default: return false
        }
    }
}

/// 安装队列条目
struct InstallTask: Identifiable, Equatable, Sendable {
    let id = UUID()
    var name: String
    var path: String
    var sizeText: String
    var state: State = .waiting
    var message: String = ""

    enum State: Equatable, Sendable { case waiting, running, success, failed }
}

@MainActor
final class Model: ObservableObject {

    // 环境
    @Published var env: EnvReport = .empty
    @Published var devices: [DeviceInfo] = []
    @Published var selectedSerial: String = ""
    @Published var daemonStates: [String: DaemonState] = [:]
    @Published var avds: [AVDInfo] = []

    // 运行状态
    @Published var booted = false
    @Published var phase: BootPhase = .idle
    @Published var elapsed: Int = 0
    @Published var foregroundApp: String = ""
    @Published var foregroundPkg: String = ""
    @Published var bootStartedAt: Date?
    /// 停止流程中抑制"未启动"回写，避免闪一下状态
    var suppressIdlePhase = false

    // 应用
    @Published var apps: [AppInfo] = []
    @Published var appsLoading = false
    @Published var enrichProgress: (done: Int, total: Int) = (0, 0)

    // 安装
    @Published var installQueue: [InstallTask] = []
    @Published var installing = false

    // 日志
    @Published var logLines: [LogLine] = []
    @Published var logFilterErrorsOnly = false

    // 提示
    @Published var banner: Banner?
    @Published var lastMessage = "就绪"

    struct LogLine: Identifiable, Equatable, Sendable {
        let id = UUID()
        let time: Date
        let text: String
        let level: Level
        enum Level: Int, Sendable { case info, warn, error, success }
    }

    struct Banner: Identifiable, Equatable, Sendable {
        let id = UUID()
        var kind: Kind
        var title: String
        var detail: String
        var actionTitle: String?
        var action: (() -> Void)?
        enum Kind: Sendable { case info, warning, error, success }

        static func == (l: Banner, r: Banner) -> Bool { l.id == r.id }
    }

    @Published var stopping = false
    @Published var restarting = false
    private var resolvingForeground: Set<String> = []
    private var appsRefreshSeq = 0
    private var pollTask: Task<Void, Never>?
    private var bootTask: Task<Void, Never>?
    private var enrichTask: Task<Void, Never>?

    // MARK: - 生命周期

    func start() {
        guard pollTask == nil else { return }
        Task { await bootstrapEnvironment() }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let self else { return }
                if Task.isCancelled { return }
                await self.pollOnce()
            }
        }
    }

    func stop() {
        pollTask?.cancel(); pollTask = nil
        bootTask?.cancel(); bootTask = nil
        enrichTask?.cancel(); enrichTask = nil
    }

    // MARK: - 日志

    func log(_ text: String, _ level: LogLine.Level = .info) {
        logLines.append(LogLine(time: Date(), text: text, level: level))
        if logLines.count > 2000 { logLines.removeFirst(logLines.count - 2000) }
        lastMessage = text
    }

    var logText: String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return logLines
            .filter { !logFilterErrorsOnly || $0.level == .error || $0.level == .warn }
            .map { "[\(fmt.string(from: $0.time))] \($0.text)" }
            .joined(separator: "\n")
    }

    // MARK: - 环境

    func bootstrapEnvironment() async {
        env = await Env.detect()
        avds = AVD.list()
        if avds.isEmpty {
            let names = await AVD.listFromEmulator()
            avds = names.map { AVDInfo(name: $0, path: "", target: "", abi: "", displayName: $0) }
        }
        if Settings.shared.primaryAVD.isEmpty, let first = avds.first {
            Settings.shared.primaryAVD = first.name
        }
        // 自愈：守护脚本与 plist 始终是最新版
        let cfg = Settings.shared.config(for: Settings.shared.primaryAVD, among: avds.map(\.name))
        let changed = Daemon.materialize(cfg)
        if changed.script || changed.plist {
            log("已更新后台守护配置（版本 \(Env.daemonVersion)）", .info)
        }
        await pollOnce()
    }

    // MARK: - 轮询

    /// 每 2.5 秒跑一次。注意：启动过程中阶段由 bootTask 负责，这里不抢写，
    /// 避免两个协程互相覆盖导致状态来回跳。
    func pollOnce() async {
        // 1. 设备
        let list = await Device.list()
        devices = list
        let online = list.filter { $0.isOnline && $0.isEmulator }
        // 多开时：优先选当前 AVD 对应端口的设备，避免操作到别的模拟器
        let wantedPort = Settings.shared.config(for: currentAVD, among: avds.map(\.name)).port
        let wantedSerial = "emulator-\(wantedPort)"
        if let match = online.first(where: { $0.serial == wantedSerial }) {
            selectedSerial = match.serial
        } else if selectedSerial.isEmpty || !list.contains(where: { $0.serial == selectedSerial && $0.isOnline }) {
            selectedSerial = online.first?.serial ?? list.first(where: { $0.isOnline })?.serial ?? ""
        }

        // 2. 守护状态
        var ds: [String: DaemonState] = [:]
        for a in avds { ds[a.name] = await Daemon.state(a.name) }
        daemonStates = ds

        // 3. 运行状态
        let serial = currentSerial
        let isBooted = serial != nil ? await Device.isBooted(serial!) : false
        let wasBooted = booted
        booted = isBooted

        if bootTask == nil {
            // 没有进行中的启动流程：状态完全由现实决定
            if isBooted {
                if !wasBooted || phase != .ready {
                    phase = .ready
                    bootStartedAt = nil
                    if serial != nil { log("模拟器已就绪（\(serial!)）", .success) }
                    if !wasBooted { await refreshApps() }
                }
            } else if serial != nil {
                // 有设备但系统没启动完：可能是外部启动的，或刚掉线重启
                if phase == .ready || phase == .idle {
                    phase = .waitingBoot
                    if bootStartedAt == nil { bootStartedAt = Date() }
                }
            } else {
                if phase != .idle && !suppressIdlePhase {
                    phase = .idle
                    bootStartedAt = nil
                    elapsed = 0
                }
            }
        }

        if let t = bootStartedAt { elapsed = Int(Date().timeIntervalSince(t)) }

        // 4. 前台应用（转成中文名）
        if isBooted, let s = serial {
            let fg = await Device.foregroundPackage(s)
            if let fg, fg != foregroundPkg {
                foregroundPkg = fg
                foregroundApp = displayName(for: fg)
            }
        } else if foregroundApp != "" {
            foregroundPkg = ""
            foregroundApp = ""
        }
    }

    /// 包名 → 中文名（没有就退回包名）
    func displayName(for pkg: String) -> String {
        if let a = apps.first(where: { $0.pkg == pkg }), !a.label.isEmpty { return a.label }
        if let l = Apps.cachedLabel(pkg), !l.isEmpty { return l }
        // 系统应用（桌面、设置等）不在第三方列表里，后台补一次解析并缓存
        if !resolvingForeground.contains(pkg) {
            resolvingForeground.insert(pkg)
            Task { [weak self] in
                guard let self, let serial = self.currentSerial else { return }
                _ = await Apps.extractIcon(serial: serial, pkg: pkg)
                if let l = Apps.cachedLabel(pkg), !l.isEmpty {
                    if self.foregroundPkg == pkg { self.foregroundApp = l }
                }
                self.resolvingForeground.remove(pkg)
            }
        }
        return pkg
    }

    var currentSerial: String? {
        if !selectedSerial.isEmpty { return selectedSerial }
        return devices.first(where: { $0.isOnline })?.serial
    }
    var currentAVD: String { Settings.shared.primaryAVD }
    var currentDaemon: DaemonState { daemonStates[currentAVD] ?? .notLoaded }

    // MARK: - 启动 / 停止

    func startEmulator() async {
        guard !phase.isWorking, !stopping else { return }
        banner = nil
        phase = .preparing
        bootStartedAt = Date(); elapsed = 0
        log("开始启动 \(currentAVD)", .info)

        // 先做体检
        env = await Env.detect()
        guard let adb = env.adbPath, env.emulatorPath != nil else {
            phase = .failed("环境不完整")
            banner = Banner(kind: .error, title: "启动前检查没通过",
                            detail: env.problems.joined(separator: "；"), actionTitle: "查看解决建议") { [weak self] in
                self?.showEnvHelp()
            }
            log("环境不完整：\(env.problems.joined(separator: "；"))", .error)
            return
        }
        if !env.avds.contains(currentAVD) && !avds.contains(where: { $0.name == currentAVD }) {
            phase = .failed("找不到模拟器设备")
            banner = Banner(kind: .error, title: "找不到名为「\(currentAVD)」的模拟器设备",
                            detail: "可能是设备被删了，或者换了名字", actionTitle: "去设置里选一个") { [weak self] in
                self?.openSettings?()
            }
            log("AVD \(currentAVD) 不存在", .error)
            return
        }

        _ = adb

        // 写配置 + 加载守护
        let cfg = Settings.shared.config(for: currentAVD, among: avds.map(\.name))
        Daemon.materialize(cfg)
        phase = .launching
        let res = await Daemon.load(currentAVD)
        if !res.ok {
            phase = .failed("启动失败")
            banner = Banner(kind: .error, title: "没能拉起模拟器", detail: res.message,
                            actionTitle: "查看日志", action: nil)
            log("launchctl bootstrap 失败：\(res.message)", .error)
            return
        }
        log(res.message, .success)

        // 轮询到 boot 完成
        bootTask?.cancel()
        bootTask = Task { [weak self] in
            guard let self else { return }
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                ticks += 1
                if Task.isCancelled { return }
                let serial = self.currentSerial
                if serial == nil {
                    self.phase = .waitingADB
                } else if let s = serial, await Device.isBooted(s) {
                    self.phase = .initializing
                    await self.initializeDevice(s)
                    self.phase = .ready
                    self.booted = true
                    self.bootStartedAt = nil
                    self.log("✅ 模拟器已就绪", .success)
                    await self.refreshApps()
                    return
                } else {
                    self.phase = .waitingBoot
                }
                self.elapsed = ticks * 2
                if ticks > 180 {
                    self.phase = .failed("启动超时")
                    self.banner = Banner(kind: .error, title: "启动超过 6 分钟还没完成",
                                         detail: "可能是镜像损坏或显卡加速问题，试试冷启动重试",
                                         actionTitle: "冷启动重试", action: { [weak self] in
                        Task { await self?.coldRestart() }
                    })
                    self.log("启动超时，已等待 360 秒", .error)
                    return
                }
                if ticks % 5 == 0 { self.log("等待系统启动… 已用 \(ticks * 2) 秒") }
            }
        }
    }

    /// 启动完成后的系统初始化。
    /// SELinux 已经由启动参数 -selinux permissive 直接生效，不再走 adb root
    /// （adb root 会重启 adbd，产生 offline 竞态，而且失败还被吞掉）。
    private func initializeDevice(_ serial: String) async {
        let ge = await ProcessRunner.text("\(Env.q(Env.adb)) -s \(serial) shell getenforce 2>/dev/null", timeout: 15)
        log("SELinux = \(ge)")
        if ge.trimmingCharacters(in: .whitespacesAndNewlines) != "Permissive" {
            // 兜底：镜像不支持 -selinux 参数时再试一次 setenforce（不重启 adbd）
            _ = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) shell setenforce 0 2>&1", timeout: 20)
            let ge2 = await ProcessRunner.text("\(Env.q(Env.adb)) -s \(serial) shell getenforce 2>/dev/null", timeout: 15)
            log("SELinux 重试后 = \(ge2)", ge2.contains("Permissive") ? .success : .warn)
        }
        // 保活：屏幕常亮、不休眠
        _ = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) shell svc power stayon true 2>&1", timeout: 15)
    }

    func stopEmulator(confirm: Bool = false) async {
        guard !stopping else { return }
        stopping = true
        defer { stopping = false }
        suppressIdlePhase = true
        log("正在关闭模拟器…", .warn)
        bootTask?.cancel(); bootTask = nil

        // 1. 先让模拟器优雅退出（会顺带保存快照）
        if let serial = currentSerial {
            _ = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) emu kill 2>&1", timeout: 25)
        }
        // 2. 等进程真的退出后再拆 launchd，否则 KeepAlive 会把它拉回来
        var gone = false
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let alive = await ProcessRunner.text("pgrep -f 'qemu-system-aarch64.*-avd \(currentAVD)' | head -1", timeout: 8)
            if alive.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { gone = true; break }
        }
        _ = await Daemon.unload(currentAVD)
        _ = gone
        // 4. 还活着就强杀
        let still = await ProcessRunner.text("pgrep -f 'qemu-system-aarch64.*-avd \(currentAVD)' | head -1", timeout: 8)
        if !still.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            log("模拟器没有响应，强制结束", .warn)
            _ = await ProcessRunner.run("pkill -9 -f 'qemu-system-aarch64.*-avd \(currentAVD)' 2>/dev/null", timeout: 15)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }

        phase = .idle
        booted = false
        bootStartedAt = nil
        elapsed = 0
        foregroundApp = ""; foregroundPkg = ""
        await pollOnce()
        suppressIdlePhase = false
        log("已关闭", .success)
    }

    func restartEmulator() async {
        guard !restarting else { return }
        restarting = true
        defer { restarting = false }
        log("重启模拟器…", .warn)
        await stopEmulator()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await startEmulator()
    }

    func coldRestart() async {
        guard !restarting else { return }
        restarting = true
        defer { restarting = false }
        log("冷启动（清空快照）…", .warn)
        await stopEmulator()
        Settings.shared.coldBoot = true
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await startEmulator()
    }

    /// 开启/关闭常驻自启
    func setAutoStart(_ on: Bool) async {
        if on {
            Daemon.materialize(Settings.shared.config(for: currentAVD, among: avds.map(\.name)))
            let r = await Daemon.load(currentAVD)
            log(r.message, r.ok ? .success : .error)
        } else {
            let r = await Daemon.unload(currentAVD)
            log(r.message, r.ok ? .success : .error)
        }
        await pollOnce()
    }

    // MARK: - 应用

    func refreshApps(includeSystem explicit: Bool? = nil) async {
        guard let serial = currentSerial, booted else { return }
        // 只让最后一次刷新生效：切换「显示系统应用」时会连发多次，否则列表会来回跳
        appsRefreshSeq += 1
        let seq = appsRefreshSeq
        // 显式传值优先：Binding 的 set 里 Task 可能早于 @Published 的 didSet 生效，读到旧值
        let includeSystem = explicit ?? Settings.shared.showSystemApps
        appsLoading = true
        defer { if seq == appsRefreshSeq { appsLoading = false } }
        let list = await Apps.list(serial: serial, includeSystem: includeSystem)
        guard seq == appsRefreshSeq else { return }
        if includeSystem {
            // 系统应用里绝大多数没有桌面入口，列出来也点不动，只保留能启动的
            let launchable = await Apps.launchablePackages(serial: serial)
            apps = list.filter { launchable.contains($0.pkg) || isUserFacing($0.pkg) }
        } else {
            apps = list
        }
        log("已加载 \(apps.count) 个应用")

        enrichTask?.cancel()
        let missing = list.filter { $0.label.isEmpty || $0.iconPath == nil }.map { $0.pkg }
        guard !missing.isEmpty else { return }
        enrichTask = Task { [weak self] in
            guard let self else { return }
            await Apps.enrichAll(serial: serial, packages: missing) { done, total in
                Task { @MainActor in
                    self.enrichProgress = (done, total)
                }
            }
            if Task.isCancelled { return }
            await self.reloadAppsQuiet()
        }
    }

    /// 用户实际会碰到的系统应用（设置、相机、时钟等），即使没有 LAUNCHER 也保留
    private func isUserFacing(_ pkg: String) -> Bool {
        let keep = ["com.android.settings", "com.android.camera", "com.android.deskclock",
                    "com.android.contacts", "com.android.calendar", "com.android.gallery3d",
                    "com.android.documentsui", "com.android.vending", "com.google.android.dialer"]
        return keep.contains(pkg)
    }

    /// 图标/名称解析完成后就地更新，不重新拉列表。
    /// （以前这里会重新 list 一遍并覆盖 apps，把"只显示可启动应用"的过滤冲掉，
    ///  导致切换「显示系统应用」后列表从 20 条跳回 225 条。）
    private func reloadAppsQuiet() async {
        guard currentSerial != nil else { return }
        apps = apps.map { a in
            var b = a
            if b.label.isEmpty { b.label = Apps.cachedLabel(b.pkg) ?? "" }
            if b.iconPath == nil { b.iconPath = Apps.cachedIcon(b.pkg) }
            return b
        }
        enrichProgress = (0, 0)
    }

    func launch(_ pkg: String) async {
        guard let serial = currentSerial else { return }
        let r = await Apps.launch(serial: serial, pkg: pkg)
        log(r.1, r.0 ? .success : .error)
    }

    func stopApp(_ pkg: String) async {
        guard let serial = currentSerial else { return }
        let r = await Apps.stop(serial: serial, pkg: pkg)
        log(r.1, r.0 ? .success : .error)
    }

    func uninstall(_ pkg: String) async {
        guard let serial = currentSerial else { return }
        let r = await Apps.uninstall(serial: serial, pkg: pkg)
        log(r.1, r.0 ? .success : .error)
        await refreshApps()
    }

    func clearData(_ pkg: String) async {
        guard let serial = currentSerial else { return }
        let r = await Apps.clearData(serial: serial, pkg: pkg)
        log(r.1, r.0 ? .success : .error)
    }

    // MARK: - 安装

    func install(paths: [String]) {
        guard !paths.isEmpty else { return }
        guard booted, let serial = currentSerial else {
            banner = Banner(kind: .warning, title: "模拟器还没就绪", detail: "先把模拟器启动起来再装应用",
                            actionTitle: "启动模拟器", action: { [weak self] in
                Task { await self?.startEmulator() }
            })
            return
        }
        let valid = ["apk", "apks", "xapk", "zip"]
        var rejected: [String] = []
        for p in paths {
            let ext = (p as NSString).pathExtension.lowercased()
            if !valid.contains(ext) { rejected.append((p as NSString).lastPathComponent); continue }
            let size = (try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int) ?? 0
            let task = InstallTask(name: (p as NSString).lastPathComponent, path: p,
                                   sizeText: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
            installQueue.append(task)
        }
        if !rejected.isEmpty {
            banner = Banner(kind: .warning, title: "有 \(rejected.count) 个文件被忽略",
                            detail: "只支持 APK / APKS / XAPK / ZIP：" + rejected.prefix(3).joined(separator: "、"),
                            actionTitle: nil, action: nil)
        }
        guard !installQueue.isEmpty else { return }
        Task { await runInstallQueue(serial: serial) }
    }

    private func runInstallQueue(serial: String) async {
        guard !installing else { return }
        installing = true
        defer { installing = false }
        var okCount = 0, failCount = 0
        var lastInstalledPkg: String?

        while let idx = installQueue.firstIndex(where: { $0.state == .waiting }) {
            installQueue[idx].state = .running
            let t = installQueue[idx]
            log("安装 \(t.name)（\(t.sizeText)）…")
            let meta = await Apps.parseAPK(t.path)
            let r = await Apps.install(serial: serial, path: t.path)
            if r.0 {
                installQueue[idx].state = .success
                installQueue[idx].message = "安装成功"
                okCount += 1
                log("✅ \(t.name) 安装成功", .success)
                if !meta.label.isEmpty { Apps.storeLabel(meta.pkg, meta.label) }
                lastInstalledPkg = meta.pkg.isEmpty ? nil : meta.pkg
                _ = await Apps.extractIcon(serial: serial, pkg: meta.pkg)
            } else {
                installQueue[idx].state = .failed
                installQueue[idx].message = r.1
                failCount += 1
                log("❌ \(t.name)：\(r.1)", .error)
            }
        }

        if failCount == 0 {
            banner = Banner(kind: .success, title: "安装完成", detail: "成功 \(okCount) 个", actionTitle: nil, action: nil)
        } else {
            banner = Banner(kind: .warning, title: "有 \(failCount) 个没装上",
                            detail: "点开安装队列看原因", actionTitle: nil, action: nil)
        }

        await refreshApps()

        if Settings.shared.autoLaunchAfterInstall, let pkg = lastInstalledPkg {
            try? await Task.sleep(nanoseconds: 800_000_000)
            let r = await Apps.launch(serial: serial, pkg: pkg)
            log(r.1, r.0 ? .success : .error)
        }
    }

    func retryFailedInstalls() {
        for i in installQueue.indices where installQueue[i].state == .failed {
            installQueue[i].state = .waiting
            installQueue[i].message = ""
        }
        if let serial = currentSerial {
            Task { await runInstallQueue(serial: serial) }
        }
    }

    func clearInstallQueue() {
        installQueue.removeAll { $0.state == .success || $0.state == .failed }
    }

    // MARK: - 工具

    func screenshot() async {
        guard let serial = currentSerial else { return }
        let dir = Settings.shared.screenshotDir
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let fmt = DateFormatter(); fmt.dateFormat = "yyyyMMdd-HHmmss"
        let path = dir + "/emu-\(fmt.string(from: Date())).png"
        let r = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) exec-out screencap -p > \(Env.q(path))", timeout: 60)
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        if size > 1000 {
            log("截图已保存：\(path)", .success)
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        } else {
            try? FileManager.default.removeItem(atPath: path)
            log("截图失败：\(Apps.humanize(r.combined))", .error)
        }
    }

    func showEmulatorWindow() async {
        let pidText = await ProcessRunner.text("pgrep -f 'qemu-system-aarch64.*-avd \(currentAVD)' | head -1", timeout: 10)
        guard let pid = Int(pidText.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else {
            log("没有找到模拟器窗口进程", .error)
            return
        }
        if let app = NSRunningApplication(processIdentifier: pid_t(pid)) {
            let ok = app.activate(options: [.activateAllWindows])
            if !ok {
                log("切换失败，可能需要在「系统设置 → 隐私与安全性 → 辅助功能」里允许本 App", .warn)
            }
        }
    }

    func openAppDrawer() async {
        guard let serial = currentSerial else { return }
        let size = await ProcessRunner.text("\(Env.q(Env.adb)) -s \(serial) shell wm size 2>/dev/null", timeout: 15)
        // 解析 "Physical size: 1080x2400"
        var w = 1080, h = 2400
        if let r = size.range(of: #"(\d+)x(\d+)"#, options: .regularExpression) {
            let parts = size[r].split(separator: "x").compactMap { Int($0) }
            if parts.count == 2 { w = parts[0]; h = parts[1] }
        }
        let cx = w / 2
        let y1 = Int(Double(h) * 0.75), y2 = Int(Double(h) * 0.25)
        _ = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) shell input keyevent 3; sleep 1; \(Env.q(Env.adb)) -s \(serial) shell input swipe \(cx) \(y1) \(cx) \(y2) 300", timeout: 30)
        log("已打开应用抽屉")
    }

    func fixADB() async {
        log("重启 adb 服务…")
        _ = await ProcessRunner.run("\(Env.q(Env.adb)) kill-server 2>&1", timeout: 20)
        try? await Task.sleep(nanoseconds: 800_000_000)
        let r = await ProcessRunner.run("\(Env.q(Env.adb)) start-server 2>&1", timeout: 40)
        log(r.ok ? "adb 已重启" : "adb 重启失败：\(r.combined)", r.ok ? .success : .error)
        await pollOnce()
    }

    func showEnvHelp() {
        let alert = NSAlert()
        alert.messageText = "环境检查"
        alert.informativeText = env.problems.isEmpty ? "环境正常" : (env.problems + env.hints).joined(separator: "\n")
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    var openSettings: (() -> Void)?

    func openLogFile() {
        let p = Daemon.emuLogPath(currentAVD)
        if FileManager.default.fileExists(atPath: p) {
            NSWorkspace.shared.open(URL(fileURLWithPath: p))
        } else {
            log("日志文件还不存在：\(p)", .warn)
        }
    }
}
