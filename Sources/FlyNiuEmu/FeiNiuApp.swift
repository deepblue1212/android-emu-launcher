import SwiftUI
import AppKit

@main
struct FeiNiuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()
    @StateObject private var settings = Settings.shared

    var body: some Scene {
        Window("安卓模拟启动器", id: "main") {
            ContentView(m: model, settings: settings)
                .onAppear { delegate.model = model }
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 880, height: 880)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("模拟器") {
                Button("刷新状态") { Task { await model.pollOnce() } }
                    .keyboardShortcut("r", modifiers: .command)
                Button("启动 / 打开窗口") {
                    Task {
                        if model.booted { await model.showEmulatorWindow() } else { await model.startEmulator() }
                    }
                }
                .keyboardShortcut("b", modifiers: .command)
                Button("停止") { Task { await model.stopEmulator() } }
                Divider()
                Button("截图") { Task { await model.screenshot() } }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("重启 adb 服务") { Task { await model.fixADB() } }
                Divider()
                Button("刷新应用列表") { Task { await model.refreshApps() } }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("打开日志文件") { model.openLogFile() }
                Button("冷启动（清空快照）") { Task { await model.coldRestart() } }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: Model?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// 点 Dock 图标时把窗口带回来（窗口被关掉或隐藏后）
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            sender.unhide(nil)
            sender.windows.first?.makeKeyAndOrderFront(nil)
        }
        return true
    }

    /// 双击 APK / 把 APK 拖到 Dock 图标上时直接安装
    func application(_ application: NSApplication, open urls: [URL]) {
        let apks = urls.filter { ["apk", "apks", "xapk", "zip"].contains($0.pathExtension.lowercased()) }
        guard !apks.isEmpty else { return }
        NSApp.activate(ignoringOtherApps: true)
        model?.install(paths: apks.map(\.path))
    }
}
