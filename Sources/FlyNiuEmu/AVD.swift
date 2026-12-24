import Foundation

/// 一个 AVD 的元信息（从 config.ini 读取）
struct AVDInfo: Identifiable, Hashable, Sendable {
    var id: String { name }
    var name: String
    var path: String
    var target: String
    var abi: String
    var displayName: String
}

/// 一个 adb 设备
struct DeviceInfo: Identifiable, Hashable, Sendable {
    var id: String { serial }
    var serial: String
    var state: String          // device / offline / unauthorized
    var model: String
    var port: Int

    var isOnline: Bool { state == "device" }
    var isEmulator: Bool { serial.hasPrefix("emulator-") }
}

enum AVD {
    /// 枚举所有 AVD（直接读 ~/.android/avd 下的 .ini，不依赖 emulator 进程）
    static func list() -> [AVDInfo] {
        let fm = FileManager.default
        let dir = Env.avdHome
        guard let files = try? fm.contentsOfDirectory(atPath: dir) else { return [] }
        var result: [AVDInfo] = []
        for f in files where f.hasSuffix(".ini") && !f.hasSuffix(".avd.ini") {
            let name = String(f.dropLast(4))
            let iniPath = dir + "/" + f
            var path = ""
            if let text = try? String(contentsOfFile: iniPath, encoding: .utf8) {
                for line in text.split(separator: "\n") {
                    if line.hasPrefix("path=") { path = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
                }
            }
            if path.isEmpty { path = dir + "/" + name + ".avd" }
            var target = "", abi = ""
            let cfg = path + "/config.ini"
            if let text = try? String(contentsOfFile: cfg, encoding: .utf8) {
                for line in text.split(separator: "\n") {
                    let l = line.trimmingCharacters(in: .whitespaces)
                    if l.hasPrefix("image.sysdir.1=") { target = String(l.dropFirst(15)) }
                    if l.hasPrefix("abi.type=") { abi = String(l.dropFirst(9)) }
                }
            }
            var display = name
            if let text = try? String(contentsOfFile: path + "/hardware-qemu.ini", encoding: .utf8) {
                for line in text.split(separator: "\n") where line.hasPrefix("avd.name.display=") {
                    display = String(line.dropFirst(17)).trimmingCharacters(in: .whitespaces)
                }
            }
            result.append(AVDInfo(name: name, path: path, target: target, abi: abi, displayName: display))
        }
        return result.sorted { $0.name < $1.name }
    }

    /// 从 SDK 的 emulator -list-avds 交叉校验（有些 AVD 只存在于 SDK 侧）
    static func listFromEmulator() async -> [String] {
        guard Env.exists(Env.emulator) else { return [] }
        let o = await ProcessRunner.text("\(Env.q(Env.emulator)) -list-avds 2>/dev/null", timeout: 25)
        return o.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("INFO") && !$0.hasPrefix("WARNING") && !$0.hasPrefix("ERROR") }
    }
}

enum Device {
    /// 解析 adb devices -l
    static func list() async -> [DeviceInfo] {
        guard Env.exists(Env.adb) else { return [] }
        let r = await ProcessRunner.run("\(Env.q(Env.adb)) devices -l", timeout: 20)
        var out: [DeviceInfo] = []
        for raw in r.out.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("List of devices") || line.hasPrefix("*") { continue }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2 else { continue }
            let serial = parts[0]
            let state = parts[1]
            var model = ""
            for p in parts.dropFirst(2) where p.hasPrefix("model:") {
                model = String(p.dropFirst(6)).replacingOccurrences(of: "_", with: " ")
            }
            let port = Int(serial.split(separator: "-").last.map(String.init) ?? "") ?? 0
            out.append(DeviceInfo(serial: serial, state: state, model: model, port: port))
        }
        return out
    }

    /// 该设备上 Android 是否已经完成启动
    static func isBooted(_ serial: String) async -> Bool {
        let r = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) shell getprop sys.boot_completed 2>/dev/null", timeout: 15)
        return r.out.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    /// 当前前台应用包名
    static func foregroundPackage(_ serial: String) async -> String? {
        let r = await ProcessRunner.run(
            "\(Env.q(Env.adb)) -s \(serial) shell dumpsys window 2>/dev/null | grep -E 'mCurrentFocus|mFocusedApp' | head -2",
            timeout: 15)
        let text = r.out
        // 形如 mCurrentFocus=Window{abc u0 com.tencent.mm/com.tencent.mm.ui.LauncherUI}
        guard let range = text.range(of: " u0 ") else { return nil }
        let rest = text[range.upperBound...]
        let token = rest.split(separator: " ").first.map(String.init) ?? ""
        let pkg = token.split(separator: "/").first.map(String.init) ?? ""
        return pkg.isEmpty ? nil : pkg
    }
}
