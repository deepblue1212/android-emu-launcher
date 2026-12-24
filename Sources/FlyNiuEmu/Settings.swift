import Foundation
import SwiftUI

/// 用户偏好（持久化到 UserDefaults，带 @Published 让界面真正刷新）
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()

    private let d = UserDefaults.standard

    @Published var primaryAVD: String {
        didSet { d.set(primaryAVD, forKey: "primaryAVD") }
    }
    @Published var autoLaunchAfterInstall: Bool {
        didSet { d.set(autoLaunchAfterInstall, forKey: "autoLaunchAfterInstall") }
    }
    @Published var showSystemApps: Bool {
        didSet { d.set(showSystemApps, forKey: "showSystemApps") }
    }
    @Published var screenshotDir: String {
        didSet { d.set(screenshotDir, forKey: "screenshotDir") }
    }
    @Published var followLog: Bool {
        didSet { d.set(followLog, forKey: "followLog") }
    }
    @Published var coldBoot: Bool {
        didSet { d.set(coldBoot, forKey: "coldBoot") }
    }
    @Published var gpuMode: String {
        didSet { d.set(gpuMode, forKey: "gpuMode") }
    }
    @Published var memoryMB: Int {
        didSet { d.set(memoryMB, forKey: "memoryMB") }
    }
    @Published var cores: Int {
        didSet { d.set(cores, forKey: "cores") }
    }
    @Published var noAudio: Bool {
        didSet { d.set(noAudio, forKey: "noAudio") }
    }

    private init() {
        d.register(defaults: [
            "primaryAVD": "whhx_test",
            "autoLaunchAfterInstall": true,
            "showSystemApps": false,
            "followLog": true,
            "coldBoot": true,
            "gpuMode": "host",
            "memoryMB": 4096,
            "cores": 4,
            "noAudio": true,
            "screenshotDir": NSHomeDirectory() + "/Pictures/飞牛截图"
        ])
        primaryAVD = d.string(forKey: "primaryAVD") ?? "whhx_test"
        autoLaunchAfterInstall = d.bool(forKey: "autoLaunchAfterInstall")
        showSystemApps = d.bool(forKey: "showSystemApps")
        screenshotDir = d.string(forKey: "screenshotDir") ?? (NSHomeDirectory() + "/Pictures/飞牛截图")
        followLog = d.bool(forKey: "followLog")
        coldBoot = d.bool(forKey: "coldBoot")
        let storedGPU = d.string(forKey: "gpuMode") ?? "host"
        // 老配置里存的 swiftshader_indirect 不是合法值，迁移到 host
        gpuMode = (storedGPU == "swiftshader_indirect") ? "host" : storedGPU
        memoryMB = d.integer(forKey: "memoryMB")
        cores = d.integer(forKey: "cores")
        noAudio = d.bool(forKey: "noAudio")
        if memoryMB <= 0 { memoryMB = 4096 }
        if cores <= 0 { cores = 4 }
    }

    /// 端口分配：第一个 AVD 用 5554，之后每个 +2（Android 规定偶数端口为模拟器）
    func port(for avd: String, among all: [String]) -> Int {
        if let idx = all.firstIndex(of: avd) { return 5554 + idx * 2 }
        return 5554
    }

    func config(for avd: String, among all: [String] = []) -> DaemonConfig {
        DaemonConfig(avd: avd, port: port(for: avd, among: all.isEmpty ? [avd] : all),
                     gpu: gpuMode, memoryMB: memoryMB, cores: cores,
                     coldBoot: coldBoot, extraArgs: "", noAudio: noAudio, noBootAnim: true)
    }
}
