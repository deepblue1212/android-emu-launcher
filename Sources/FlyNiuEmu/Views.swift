import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 状态点
struct StatusDot: View {
    var color: Color
    var pulsing: Bool = false
    @State private var on = false
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .overlay(Circle().stroke(color.opacity(0.35), lineWidth: pulsing && on ? 6 : 0))
            .animation(pulsing ? .easeInOut(duration: 1).repeatForever(autoreverses: true) : .default, value: on)
            .onAppear { on = pulsing }
    }
}

// MARK: - 主界面
struct ContentView: View {
    @ObservedObject var m: Model
    @ObservedObject var settings: Settings
    @State private var showLog = true
    @State private var showApps = true
    @State private var searchText = ""
    @State private var confirmStop = false
    @State private var confirmUninstall: String?
    @State private var showSettings = false
    @State private var hoverDrop = false
    @State private var showAdvanced = false

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            Divider()
            if let b = m.banner { bannerView(b) }
            VStack(spacing: 0) {
                controlRow.padding(.horizontal, 14).padding(.top, 14)
                installSection.padding(.horizontal, 14).padding(.top, 12)
                appsSection
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .frame(maxHeight: .infinity)
                    .layoutPriority(1)
                toolsRow.padding(.horizontal, 14).padding(.top, 10)
                if showLog {
                    logSection.padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 12)
                } else {
                    Spacer(minLength: 12)
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 760, idealWidth: 880, minHeight: 820, idealHeight: 900)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            m.openSettings = { showSettings = true }
            m.start()
        }
        .onDisappear { m.stop() }
        .sheet(isPresented: $showSettings) { SettingsView(settings: settings, m: m) }
        .confirmationDialog("关闭模拟器？", isPresented: $confirmStop) {
            Button("关闭模拟器", role: .destructive) { Task { await m.stopEmulator() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模拟器会立即停止，正在运行的自动化任务会中断。")
        }
        .confirmationDialog("卸载这个应用？", isPresented: Binding(
            get: { confirmUninstall != nil },
            set: { if !$0 { confirmUninstall = nil } }
        ), presenting: confirmUninstall) { pkg in
            Button("卸载并删除数据", role: .destructive) {
                Task { await m.uninstall(pkg) }
                confirmUninstall = nil
            }
            Button("取消", role: .cancel) { confirmUninstall = nil }
        } message: { pkg in
            Text("包名：\(pkg)\n应用内的登录状态和本地数据会一起删除，无法恢复。")
        }
    }

    // MARK: 状态条

    var statusBar: some View {
        HStack(spacing: 12) {
            StatusDot(color: statusColor, pulsing: m.phase.isWorking)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(statusTitle).font(.system(size: 14, weight: .semibold))
                    if m.phase.isWorking {
                        Text("已用 \(m.elapsed) 秒").font(.system(size: 11)).foregroundColor(.secondary)
                    }
                    if !m.foregroundApp.isEmpty {
                        Text("前台：\(m.foregroundApp)").font(.system(size: 11)).foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Text(subTitle).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer()
            if m.avds.count > 1 {
                Picker("", selection: Binding(
                    get: { settings.primaryAVD },
                    set: { settings.primaryAVD = $0; Task { await m.pollOnce() } }
                )) {
                    ForEach(m.avds) { a in Text(a.name).tag(a.name) }
                }
                .labelsHidden()
                .frame(width: 150)
                .controlSize(.small)
                .help("切换要操作的模拟器设备")
            }
            if m.phase.isWorking { ProgressView().controlSize(.small) }
            Button { Task { await m.pollOnce() } } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r", modifiers: .command)
            .help("刷新状态（⌘R）")
            Button { showSettings = true } label: { Image(systemName: "gearshape") }
                .buttonStyle(.borderless).help("设置")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.bar)
    }

    var statusColor: Color {
        if case .failed = m.phase { return .red }
        if m.booted { return .green }
        if m.phase.isWorking { return .orange }
        return .secondary
    }

    var statusTitle: String {
        if case .failed(let s) = m.phase { return "出错了：\(s)" }
        if m.booted { return "模拟器运行中 · 已就绪" }
        if m.phase.isWorking { return m.phase.text }
        return "模拟器未启动"
    }

    var subTitle: String {
        let avd = m.currentAVD
        let port = settings.config(for: avd, among: m.avds.map(\.name)).port
        if let d = m.devices.first(where: { $0.serial == m.selectedSerial }) {
            return "\(avd) · 端口 \(port) · \(d.model.isEmpty ? d.serial : d.model)"
        }
        return "\(avd) · 端口 \(port) · 设备未连接 · \(m.currentDaemon.display)"
    }

    // MARK: 横幅

    func bannerView(_ b: Model.Banner) -> some View {
        HStack(spacing: 10) {
            Image(systemName: iconFor(b.kind))
                .foregroundColor(colorFor(b.kind))
            VStack(alignment: .leading, spacing: 2) {
                Text(b.title).font(.system(size: 12, weight: .medium))
                if !b.detail.isEmpty {
                    Text(b.detail).font(.system(size: 11)).foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if let t = b.actionTitle {
                Button(t) { b.action?() }.controlSize(.small)
            }
            Button { m.banner = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).controlSize(.mini)
        }
        .padding(10)
        .background(colorFor(b.kind).opacity(0.10))
    }

    func iconFor(_ k: Model.Banner.Kind) -> String {
        switch k {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .success: return "checkmark.circle.fill"
        }
    }
    func colorFor(_ k: Model.Banner.Kind) -> Color {
        switch k {
        case .info: return .blue
        case .warning: return .orange
        case .error: return .red
        case .success: return .green
        }
    }

    // MARK: 主操作

    var controlRow: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    if m.booted { await m.showEmulatorWindow() } else { await m.startEmulator() }
                }
            } label: {
                Label(m.booted ? "打开模拟器窗口" : (m.phase.isWorking ? "启动中 \(m.elapsed)s…" : "启动模拟器"),
                      systemImage: m.booted ? "macwindow" : "play.fill")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(m.phase.isWorking || (m.env.adbPath == nil))

            Button {
                confirmStop = true
            } label: {
                Label("停止", systemImage: "stop.fill").frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .controlSize(.large)
            .disabled(!m.booted && !m.currentDaemon.isLoaded)

            Button {
                Task { await m.restartEmulator() }
            } label: {
                Label("重启", systemImage: "arrow.counterclockwise").padding(.vertical, 4)
            }
            .controlSize(.large)
            .disabled(!m.booted || m.phase.isWorking)

            Menu {
                Button("冷启动（清空快照）") { Task { await m.coldRestart() } }
                Button("重启 adb 服务") { Task { await m.fixADB() } }
                Divider()
                Button("打开日志文件") { m.openLogFile() }
                Button("查看环境信息") { m.showEnvHelp() }
            } label: {
                Label("更多", systemImage: "ellipsis.circle").padding(.vertical, 4)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .controlSize(.large)
        }
    }

    // MARK: 安装

    var installSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("安装应用").font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("装完自动打开", isOn: Binding(
                    get: { settings.autoLaunchAfterInstall },
                    set: { settings.autoLaunchAfterInstall = $0 }
                )).toggleStyle(.checkbox).controlSize(.small)
                Button("选择文件…") { pickAPKs() }.controlSize(.small)
            }

            DropZone(hover: $hoverDrop) { paths in
                m.install(paths: paths)
            }

            if !m.installQueue.isEmpty {
                VStack(spacing: 4) {
                    ForEach(m.installQueue) { t in
                        HStack(spacing: 8) {
                            Image(systemName: iconForTask(t.state))
                                .foregroundColor(colorForTask(t.state))
                                .font(.system(size: 11))
                            Text(t.name).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                            Text(t.sizeText).font(.system(size: 10)).foregroundColor(.secondary)
                            if !t.message.isEmpty {
                                Text(t.message).font(.system(size: 10))
                                    .foregroundColor(t.state == .failed ? .red : .secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if t.state == .running { ProgressView().controlSize(.mini) }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.06))
                        .cornerRadius(5)
                    }
                    HStack(spacing: 8) {
                        if m.installQueue.contains(where: { $0.state == .failed }) {
                            Button("重试失败的") { m.retryFailedInstalls() }.controlSize(.mini)
                        }
                        Button("清空列表") { m.clearInstallQueue() }.controlSize(.mini)
                        Spacer()
                    }
                }
            }
        }
    }

    func iconForTask(_ s: InstallTask.State) -> String {
        switch s {
        case .waiting: return "clock"
        case .running: return "arrow.down.circle"
        case .success: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }
    func colorForTask(_ s: InstallTask.State) -> Color {
        switch s {
        case .waiting: return .secondary
        case .running: return .blue
        case .success: return .green
        case .failed: return .red
        }
    }

    func pickAPKs() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["apk", "apks", "xapk", "zip"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "选择要安装的应用安装包"
        if panel.runModal() == .OK {
            m.install(paths: panel.urls.map(\.path))
        }
    }

    // MARK: 应用列表

    var filteredApps: [AppInfo] {
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return m.apps }
        return m.apps.filter { $0.pkg.lowercased().contains(q) || $0.display.lowercased().contains(q) }
    }

    var appsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("已装应用").font(.system(size: 12, weight: .semibold))
                Text("(\(m.apps.count))").font(.system(size: 11)).foregroundColor(.secondary)
                Spacer()
                if m.appsLoading || m.enrichProgress.total > 0 {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(m.enrichProgress.total > 0 ? "读取应用信息 \(m.enrichProgress.done)/\(m.enrichProgress.total)" : "加载中")
                            .font(.system(size: 10)).foregroundColor(.secondary)
                    }
                }
                Toggle("显示系统应用", isOn: Binding(
                    get: { settings.showSystemApps },
                    set: { v in
                        settings.showSystemApps = v
                        Task { await m.refreshApps(includeSystem: v) }
                    }
                )).toggleStyle(.checkbox).controlSize(.small)
                Button {
                    Task { await m.refreshApps() }
                } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).controlSize(.small)
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary).font(.system(size: 11))
                TextField("搜索应用名或包名", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                if !searchText.isEmpty {
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color.secondary.opacity(0.08))
            .cornerRadius(6)

            if m.apps.isEmpty {
                emptyAppsView
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredApps) { app in
                            appRow(app)
                            Divider().opacity(0.3)
                        }
                    }
                }
                .frame(minHeight: 120, maxHeight: .infinity)
                .background(Color.secondary.opacity(0.04))
                .cornerRadius(6)
            }
        }
    }

    /// 列表高度跟着条数走，最多 8 行，避免固定高度留下大片空白
    var listHeight: CGFloat {
        let rows = CGFloat(min(filteredApps.count, 8))
        return max(96, rows * 42 + 10)
    }

    var emptyAppsView: some View {
        VStack(spacing: 6) {
            Image(systemName: "square.grid.2x2").font(.system(size: 24)).foregroundColor(.secondary.opacity(0.6))
            Text(m.booted ? "还没装应用，把 APK 拖到上面就能装" : "模拟器启动后会在这里显示已安装的应用")
                .font(.system(size: 11)).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 100)
        .background(Color.secondary.opacity(0.04))
        .cornerRadius(6)
    }

    func appRow(_ app: AppInfo) -> some View {
        HStack(spacing: 10) {
            Group {
                if let p = app.iconPath, let img = NSImage(contentsOfFile: p) {
                    Image(nsImage: img).resizable().interpolation(.high)
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.2))
                        .overlay(Image(systemName: "app.fill").font(.system(size: 12)).foregroundColor(.secondary))
                }
            }
            .frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 1) {
                Text(app.display).font(.system(size: 12, weight: .medium)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(app.pkg).font(.system(size: 9.5, design: .monospaced)).foregroundColor(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    if !app.versionName.isEmpty {
                        Text("v\(app.versionName)").font(.system(size: 9.5)).foregroundColor(.secondary)
                    }
                }
            }
            Spacer()

            Button("启动") { Task { await m.launch(app.pkg) } }
                .buttonStyle(.borderless).font(.system(size: 10)).foregroundColor(.accentColor)
            Button("停止") { Task { await m.stopApp(app.pkg) } }
                .buttonStyle(.borderless).font(.system(size: 10)).foregroundColor(.secondary)
            Menu {
                Button("清除应用数据") { Task { await m.clearData(app.pkg) } }
                Button("复制包名") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(app.pkg, forType: .string)
                }
                Divider()
                Button("卸载", role: .destructive) { confirmUninstall = app.pkg }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 11))
            }
            .menuStyle(.borderlessButton).frame(width: 24)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { Task { await m.launch(app.pkg) } }
    }

    // MARK: 工具条

    var toolsRow: some View {
        HStack(spacing: 8) {
            Button { Task { await m.screenshot() } } label: {
                Label("截图", systemImage: "camera.fill")
            }
            .disabled(!m.booted)

            Button { Task { await m.openAppDrawer() } } label: {
                Label("应用抽屉", systemImage: "square.grid.3x3")
            }
            .disabled(!m.booted)

            Button { m.openLogFile() } label: {
                Label("日志文件", systemImage: "doc.text")
            }

            Spacer()

            Text(m.currentDaemon.display).font(.system(size: 10)).foregroundColor(.secondary)
                .lineLimit(1)
            Toggle("常驻/自启", isOn: Binding(
                get: { m.currentDaemon.isLoaded },
                set: { v in Task { await m.setAutoStart(v) } }
            ))
            .toggleStyle(.switch).controlSize(.mini).font(.system(size: 10))
        }
        .controlSize(.small)
    }

    // MARK: 日志

    var logSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 让日志区吃掉剩余高度
            HStack {
                Text("运行日志").font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("只看问题", isOn: Binding(
                    get: { m.logFilterErrorsOnly },
                    set: { m.logFilterErrorsOnly = $0 }
                )).toggleStyle(.checkbox).controlSize(.small)
                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(m.logText, forType: .string)
                }.controlSize(.mini)
                Button("导出…") { exportLog() }.controlSize(.mini)
                Button("清空") { m.logLines.removeAll() }.controlSize(.mini)
                Button {
                    showLog = false
                } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(.borderless).controlSize(.mini)
            }
            LogView(text: m.logText, follow: settings.followLog)
                .frame(height: 110)
        }
    }

    func exportLog() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "安卓模拟启动器-日志.txt"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url {
            try? m.logText.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: 底栏

    var footer: some View {
        HStack(spacing: 10) {
            if !showLog {
                Button { showLog = true } label: { Label("日志", systemImage: "doc.text.magnifyingglass") }
                    .buttonStyle(.borderless).controlSize(.small)
            }
            Text(m.lastMessage).font(.system(size: 10)).foregroundColor(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("退出启动器") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.borderless).font(.system(size: 10))
                .help("只退出这个窗口，模拟器会继续在后台运行")
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(.bar)
    }
}

// MARK: - 日志视图（自动跟随）

struct LogView: View {
    var text: String
    var follow: Bool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(text.isEmpty ? "（暂无日志）" : text)
                    .font(.system(size: 10.5, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .id("LOGEND")
            }
            .background(Color(nsColor: .textBackgroundColor).opacity(0.9))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
            .cornerRadius(6)
            .onChange(of: text) { _ in
                guard follow else { return }
                withAnimation(.linear(duration: 0.08)) {
                    proxy.scrollTo("LOGEND", anchor: .bottom)
                }
            }
        }
    }
}

// MARK: - 拖放区

struct DropZone: View {
    @Binding var hover: Bool
    var onPaths: ([String]) -> Void
    @State private var rejected = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                .foregroundColor(rejected ? .red : (hover ? .accentColor : Color.secondary.opacity(0.4)))
            HStack(spacing: 10) {
                Image(systemName: rejected ? "exclamationmark.triangle" : "square.and.arrow.down.on.square")
                    .font(.system(size: 20, weight: .light))
                    .foregroundColor(rejected ? .red : (hover ? .accentColor : .secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(rejected ? "只支持 APK / APKS / XAPK / ZIP" : "把应用安装包拖到这里")
                        .font(.system(size: 12, weight: .medium))
                    Text("支持多个文件 · 也支持 .apks / .xapk")
                        .font(.system(size: 10)).foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 64)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $hover) { providers in
            Task {
                var paths: [String] = []
                var bad = 0
                for p in providers {
                    if let data = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                       let url = URL(dataRepresentation: data, relativeTo: nil) {
                        let ext = url.pathExtension.lowercased()
                        if ["apk", "apks", "xapk", "zip"].contains(ext) { paths.append(url.path) } else { bad += 1 }
                    }
                }
                let ok = paths
                await MainActor.run {
                    if bad > 0 {
                        rejected = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { rejected = false }
                    }
                    if !ok.isEmpty { onPaths(ok) }
                }
            }
            return true
        }
    }
}

// MARK: - 设置

struct SettingsView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var m: Model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("设置").font(.headline)

            GroupBox("模拟器") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("默认设备").font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { settings.primaryAVD },
                            set: { settings.primaryAVD = $0 }
                        )) {
                            ForEach(m.avds) { a in Text(a.name).tag(a.name) }
                        }
                        .labelsHidden().frame(width: 220)
                    }
                    HStack {
                        Text("显卡模式").font(.system(size: 12))
                        Spacer()
                        Picker("", selection: Binding(
                            get: { settings.gpuMode },
                            set: { settings.gpuMode = $0 }
                        )) {
                            Text("硬件加速（推荐，Metal）").tag("host")
                            Text("软件渲染（兼容性优先）").tag("swiftshader")
                            Text("SwANGLE（折中）").tag("swangle")
                        }
                        .labelsHidden().frame(width: 220)
                    }
                    HStack {
                        Text("内存 (MB)").font(.system(size: 12))
                        Spacer()
                        TextField("", value: Binding(
                            get: { settings.memoryMB },
                            set: { settings.memoryMB = $0 }
                        ), format: .number).frame(width: 90)
                    }
                    HStack {
                        Text("CPU 核心").font(.system(size: 12))
                        Spacer()
                        Stepper("\(settings.cores)", value: Binding(
                            get: { settings.cores },
                            set: { settings.cores = $0 }
                        ), in: 1...12).frame(width: 120)
                    }
                    Toggle("冷启动（不使用快照）", isOn: Binding(
                        get: { settings.coldBoot },
                        set: { settings.coldBoot = $0 }
                    )).toggleStyle(.checkbox).font(.system(size: 12))
                    Text("改动会在下次启动模拟器时生效")
                        .font(.system(size: 10)).foregroundColor(.secondary)
                }
                .padding(6)
            }

            GroupBox("其它") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("截图保存到").font(.system(size: 12))
                        Spacer()
                        Text(settings.screenshotDir).font(.system(size: 10)).foregroundColor(.secondary)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: 240)
                        Button("选择…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            if panel.runModal() == .OK, let u = panel.url { settings.screenshotDir = u.path }
                        }.controlSize(.small)
                    }
                    Toggle("日志自动滚动到底部", isOn: Binding(
                        get: { settings.followLog },
                        set: { settings.followLog = $0 }
                    )).toggleStyle(.checkbox).font(.system(size: 12))
                }
                .padding(6)
            }

            HStack {
                Button("重新检查环境") {
                    Task { await m.bootstrapEnvironment() }
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 480)
    }
}
