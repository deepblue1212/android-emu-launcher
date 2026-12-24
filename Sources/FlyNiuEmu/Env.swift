import Foundation

/// 环境探测结果：SDK / adb / emulator / AVD / JDK 是否齐全
struct EnvReport: Sendable {
    var sdkPath: String
    var adbPath: String?
    var emulatorPath: String?
    var aaptPath: String?
    var avds: [String]
    var hasJDK: Bool
    var problems: [String]
    var hints: [String]

    var ready: Bool { adbPath != nil && emulatorPath != nil && !avds.isEmpty }

    static let empty = EnvReport(sdkPath: "", adbPath: nil, emulatorPath: nil, aaptPath: nil,
                                 avds: [], hasJDK: false, problems: [], hints: [])
}

enum Env {
    static let home = NSHomeDirectory()
    static var sdk: String {
        if let v = ProcessInfo.processInfo.environment["ANDROID_HOME"], !v.isEmpty { return v }
        if let v = ProcessInfo.processInfo.environment["ANDROID_SDK_ROOT"], !v.isEmpty { return v }
        return "\(home)/Library/Android/sdk"
    }
    static var adb: String { "\(sdk)/platform-tools/adb" }
    static var emulator: String { "\(sdk)/emulator/emulator" }
    static var avdHome: String { "\(home)/.android/avd" }

    static let launchLabel = "com.hongfu.flynniu.emulator"
    static var launchPlist: String { "\(home)/Library/LaunchAgents/\(launchLabel).plist" }
    static var daemonScript: String { "\(home)/whhx/emu-daemon.sh" }
    static var daemonOut: String { "/tmp/emu-daemon.out" }
    static var daemonErr: String { "/tmp/emu-daemon.err" }
    static var emuLog: String { "/tmp/emu.log" }
    static var daemonVersionFile: String { "\(home)/whhx/.emu-daemon.version" }
    /// 统一日志目录（/tmp 会被系统清理）
    static var logDir: String {
        let d = "\(home)/Library/Logs/FlyNiuEmu"
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }
    static let daemonVersion = "3"

    static func exists(_ p: String) -> Bool { FileManager.default.fileExists(atPath: p) }

    static func firstAapt() -> String? {
        let bt = "\(sdk)/build-tools"
        guard let vers = try? FileManager.default.contentsOfDirectory(atPath: bt) else { return nil }
        let sorted = vers.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        for v in sorted {
            let p = "\(bt)/\(v)/aapt2"
            if exists(p) { return p }
        }
        return nil
    }

    static func detect() async -> EnvReport {
        var r = EnvReport.empty
        r.sdkPath = sdk
        r.hasJDK = exists(JDKLocator.path + "/bin/java")
        r.adbPath = exists(adb) ? adb : nil
        r.emulatorPath = exists(emulator) ? emulator : nil
        r.aaptPath = firstAapt()

        if r.emulatorPath != nil {
            let o = await ProcessRunner.text("\(q(emulator)) -list-avds 2>/dev/null", timeout: 25)
            r.avds = o.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("INFO") && !$0.hasPrefix("WARNING") }
        }

        if r.adbPath == nil {
            r.problems.append("没有找到 adb（\(adb)）")
            r.hints.append("安装 Android SDK Platform-Tools（Android Studio → SDK Manager）")
        }
        if r.emulatorPath == nil {
            r.problems.append("没有找到 emulator（\(emulator)）")
            r.hints.append("在 SDK Manager 里安装 Android Emulator")
        }
        if r.avds.isEmpty {
            r.problems.append("没有任何 Android 虚拟设备（AVD）")
            r.hints.append("在 Android Studio 的 Device Manager 里新建一个")
        }
        if !r.hasJDK {
            r.problems.append("没有找到可用的 JDK")
            r.hints.append("部分功能需要 JDK 17；装在 ~/jdk/jdk17 或系统 Java 目录")
        }
        return r
    }

    static func q(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
