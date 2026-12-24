import Foundation
import AppKit

/// 一个已安装应用
struct AppInfo: Identifiable, Hashable, Sendable {
    var id: String { pkg }
    var pkg: String
    var label: String
    var versionName: String
    var versionCode: String
    var iconPath: String?      // 本地缓存 PNG
    var isSystem: Bool
    var installTime: String

    var display: String { label.isEmpty ? pkg : label }
}

/// APK 解析结果
struct APKMeta: Sendable {
    var pkg: String = ""
    var label: String = ""
    var versionName: String = ""
    var versionCode: String = ""
    var iconEntry: String = ""
}

enum Apps {

    static var cacheDir: String {
        let base = NSHomeDirectory() + "/Library/Caches/com.hongfu.androidemulauncher"
        try? FileManager.default.createDirectory(atPath: base + "/icons", withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: base + "/meta", withIntermediateDirectories: true)
        return base
    }

    // MARK: - 列表

    static func list(serial: String, includeSystem: Bool) async -> [AppInfo] {
        let flag = includeSystem ? "" : "-3"
        let r = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) shell pm list packages \(flag) 2>/dev/null", timeout: 60)
        var pkgs = r.out.split(separator: "\n")
            .map { $0.replacingOccurrences(of: "package:", with: "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        pkgs.sort()
        var out: [AppInfo] = []
        // 批量取版本号：一次 dumpsys package packages
        let versions = await versionMap(serial: serial)
        for p in pkgs {
            let v = versions[p] ?? ("", "")
            out.append(AppInfo(pkg: p, label: cachedLabel(p) ?? "", versionName: v.0, versionCode: v.1,
                               iconPath: cachedIcon(p), isSystem: !includeSystem ? false : !isThirdParty(p),
                               installTime: ""))
        }
        return out
    }

    static func isThirdParty(_ pkg: String) -> Bool {
        !(pkg.hasPrefix("com.android.") || pkg.hasPrefix("com.google.") || pkg.hasPrefix("android"))
    }

    /// 一次调用拿到所有包的版本号。
    /// 注意 dumpsys 里 "Package [" 前面是 2 个空格（不是 4 个），旧正则匹配不到。
    static func versionMap(serial: String) async -> [String: (String, String)] {
        var map: [String: (String, String)] = [:]
        // 1) versionCode 用官方子命令，稳定且快
        let list = await ProcessRunner.run(
            "\(Env.q(Env.adb)) -s \(serial) shell cmd package list packages --show-versioncode 2>/dev/null",
            timeout: 60)
        for raw in list.out.split(separator: "\n") {
            // 形如：package:com.foo versionCode:123
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("package:") else { continue }
            let parts = line.split(separator: " ")
            let pkg = String(parts[0].dropFirst(8))
            var code = ""
            if parts.count > 1, parts[1].hasPrefix("versionCode:") {
                code = String(parts[1].dropFirst(12))
            }
            map[pkg] = ("", code)
        }
        // 2) versionName 走一次 dumpsys，按 Package 块归并
        let dump = await ProcessRunner.run(
            "\(Env.q(Env.adb)) -s \(serial) shell dumpsys package packages 2>/dev/null | grep -E 'Package \\[|versionName='",
            timeout: 90)
        var current: String? = nil
        for raw in dump.out.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Package [") {
                if let end = line.firstIndex(of: "]") {
                    current = String(line[line.index(line.startIndex, offsetBy: 9)..<end])
                }
            } else if let pkg = current, line.hasPrefix("versionName=") {
                let name = String(line.dropFirst(12)).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    let old = map[pkg] ?? ("", "")
                    map[pkg] = (name, old.1)
                }
                current = nil   // 每个包只取第一个 versionName
            }
        }
        return map
    }

    // MARK: - 名称/图标缓存

    /// 常见系统应用的中文名（安卓镜像里 label 就是英文，本地化要读 zh-rCN 资源，成本高）
    static let systemLabels: [String: String] = [
        "com.android.settings": "设置",
        "com.android.camera2": "相机",
        "com.android.camera": "相机",
        "com.android.chrome": "Chrome 浏览器",
        "com.android.vending": "Google Play 商店",
        "com.android.stk": "SIM 卡工具",
        "com.android.deskclock": "时钟",
        "com.android.contacts": "通讯录",
        "com.android.calendar": "日历",
        "com.android.gallery3d": "相册",
        "com.android.documentsui": "文件",
        "com.android.launcher3": "桌面",
        "com.google.android.apps.nexuslauncher": "桌面",
        "com.google.android.dialer": "电话",
        "com.google.android.apps.messaging": "信息",
        "com.google.android.apps.maps": "Google 地图",
        "com.google.android.apps.docs": "Google 云端硬盘",
        "com.google.android.gm": "Gmail",
        "com.google.android.youtube": "YouTube",
        "com.google.android.apps.photos": "Google 相册",
        "com.google.android.calendar": "Google 日历",
        "com.google.android.contacts": "Google 通讯录",
        "com.google.android.deskclock": "时钟",
        "com.android.shell": "Shell",
        "com.android.providers.settings": "设置存储"
    ]

    static func cachedLabel(_ pkg: String) -> String? {
        if let s = systemLabels[pkg] { return s }
        let p = cacheDir + "/meta/\(pkg).txt"
        return try? String(contentsOfFile: p, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cachedIcon(_ pkg: String) -> String? {
        let p = cacheDir + "/icons/\(pkg).png"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }

    static func storeLabel(_ pkg: String, _ label: String) {
        // 系统应用用内置中文名，别被 APK 里的英文 label 覆盖
        if systemLabels[pkg] != nil { return }
        try? label.write(toFile: cacheDir + "/meta/\(pkg).txt", atomically: true, encoding: .utf8)
    }

    /// 从 APK 文件解析元信息（不依赖设备）
    static func parseAPK(_ path: String) async -> APKMeta {
        var m = APKMeta()
        guard let aapt = Env.firstAapt() else { return m }
        let r = await ProcessRunner.run("\(Env.q(aapt)) dump badging \(Env.q(path)) 2>/dev/null", timeout: 60)
        for line in r.out.split(separator: "\n") {
            let l = String(line)
            if l.hasPrefix("package:") {
                m.pkg = value(l, "name")
                m.versionName = value(l, "versionName")
                m.versionCode = value(l, "versionCode")
            } else if l.hasPrefix("application-label:") {
                m.label = l.replacingOccurrences(of: "application-label:", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            } else if l.hasPrefix("application-icon-480:") || l.hasPrefix("application-icon-320:") || l.hasPrefix("application-icon-240:") {
                let v = l.replacingOccurrences(of: "application-icon-480:", with: "")
                    .replacingOccurrences(of: "application-icon-320:", with: "")
                    .replacingOccurrences(of: "application-icon-240:", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "'"))
                if v.hasSuffix(".png") || v.hasSuffix(".webp") { m.iconEntry = v }
            }
        }
        return m
    }

    static func value(_ line: String, _ key: String) -> String {
        guard let range = line.range(of: "\(key)='") else { return "" }
        let rest = line[range.upperBound...]
        guard let end = rest.firstIndex(of: "'") else { return "" }
        return String(rest[..<end])
    }

    /// 从设备上的 APK 提取图标，缓存为 PNG
    static func extractIcon(serial: String, pkg: String) async -> String? {
        if let existing = cachedIcon(pkg) { return existing }
        let pathR = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) shell pm path \(pkg) 2>/dev/null", timeout: 20)
        guard let firstLine = pathR.out.split(separator: "\n").first else { return nil }
        let apkPath = firstLine.replacingOccurrences(of: "package:", with: "").trimmingCharacters(in: .whitespaces)
        guard !apkPath.isEmpty else { return nil }

        let tmp = NSTemporaryDirectory() + "emu-icon-\(pkg)-(UUID().uuidString).apk"
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let pull = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) pull \(Env.q(apkPath)) \(Env.q(tmp)) 2>&1", timeout: 120)
        guard FileManager.default.fileExists(atPath: tmp), pull.okOr(["1 file pulled"]) else { return nil }

        let meta = await parseAPK(tmp)
        storeLabel(pkg, meta.label)
        var entry = meta.iconEntry
        if entry.isEmpty {
            // 退路：在 zip 里找 ic_launcher 的 png
            let z = await ProcessRunner.run("unzip -l \(Env.q(tmp)) 2>/dev/null | grep -iE 'ic_launcher.*\\.(png|webp)' | awk '{print $4}' | head -1", timeout: 30)
            entry = z.out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !entry.isEmpty else { return nil }

        let outDir = NSTemporaryDirectory() + "emu-icon-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: outDir) }
        let u = await ProcessRunner.run("unzip -o -j \(Env.q(tmp)) \(Env.q(entry)) -d \(Env.q(outDir)) 2>&1", timeout: 60)
        _ = u
        guard let f = try? FileManager.default.contentsOfDirectory(atPath: outDir).first else { return nil }
        let src = outDir + "/" + f
        guard let img = NSImage(contentsOfFile: src) else { return nil }
        // 统一转成 128x128 PNG
        let target = cacheDir + "/icons/\(pkg).png"
        if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            img.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
            NSGraphicsContext.restoreGraphicsState()
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: target))
                return target
            }
        }
        try? FileManager.default.copyItem(atPath: src, toPath: target)
        return target
    }

    /// 一次性拿到所有"有桌面入口"的包。
    /// 系统里有大量 RRO overlay / provider / service 根本没有图标，
    /// 给它们拉 APK 解析是纯浪费（几百 MB 流量 + 几十秒）。
    static func launchablePackages(serial: String) async -> Set<String> {
        let r = await ProcessRunner.run(
            "\(Env.q(Env.adb)) -s \(serial) shell cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER 2>/dev/null",
            timeout: 60)
        var set: Set<String> = []
        for line in r.out.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.contains("/") else { continue }
            let pkg = l.split(separator: "/").first.map(String.init) ?? ""
            if !pkg.isEmpty { set.insert(pkg) }
        }
        return set
    }

    /// 后台补齐应用的名称与图标（只处理有桌面入口的包）
    static func enrichAll(serial: String, packages: [String], progress: @escaping @Sendable (Int, Int) -> Void) async {
        let launchable = await launchablePackages(serial: serial)
        let targets = packages.filter { launchable.contains($0) }
        let total = max(targets.count, 1)
        var done = 0
        for pkg in targets {
            if Task.isCancelled { return }
            if cachedLabel(pkg) == nil || cachedIcon(pkg) == nil {
                _ = await extractIcon(serial: serial, pkg: pkg)
            }
            done += 1
            progress(done, total)
        }
        // 没有桌面入口的包直接标记"无图标"，避免下次重复尝试
        for pkg in packages where !launchable.contains(pkg) {
            if cachedLabel(pkg) == nil { storeLabel(pkg, "") }
        }
    }

    // MARK: - 操作

    static func launch(serial: String, pkg: String) async -> (Bool, String) {
        // 用 query-activities 而不是 resolve-activity：
        // 一个包有多个 launcher 时 resolve 会返回 ResolverActivity（弹选择器），query 能拿到真实组件列表。
        let r = await ProcessRunner.run(
            "\(Env.q(Env.adb)) -s \(serial) shell cmd package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER \(pkg) 2>/dev/null",
            timeout: 25)
        let comps = r.out.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.contains("/") && !$0.contains("ResolverActivity") }
        guard let comp = comps.first else {
            // 退回老办法（部分系统不认 query-activities）
            let r2 = await ProcessRunner.run(
                "\(Env.q(Env.adb)) -s \(serial) shell cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER \(pkg) 2>/dev/null | tail -3",
                timeout: 25)
            let comp2 = r2.out.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last(where: { $0.contains("/") && !$0.contains("ResolverActivity") })
            guard let c2 = comp2 else { return (false, "这个应用没有可用的启动入口") }
            return await startComponent(serial: serial, comp: c2)
        }
        return await startComponent(serial: serial, comp: comp)
    }

    private static func startComponent(serial: String, comp: String) async -> (Bool, String) {
        let start = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) shell am start -n \(comp) 2>&1", timeout: 30)
        if start.combined.contains("Error") || start.combined.contains("Exception") {
            return (false, humanize(start.combined))
        }
        return (true, "已启动 \(comp)")
    }

    static func stop(serial: String, pkg: String) async -> (Bool, String) {
        let r = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) shell am force-stop \(pkg) 2>&1", timeout: 20)
        return (r.ok, r.ok ? "已停止 \(pkg)" : r.combined)
    }

    static func uninstall(serial: String, pkg: String) async -> (Bool, String) {
        let r = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) uninstall \(pkg) 2>&1", timeout: 120)
        let ok = r.combined.contains("Success")
        return (ok, ok ? "已卸载 \(pkg)" : humanize(r.combined))
    }

    static func clearData(serial: String, pkg: String) async -> (Bool, String) {
        let r = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) shell pm clear \(pkg) 2>&1", timeout: 30)
        let ok = r.combined.contains("Success")
        return (ok, ok ? "已清除 \(pkg) 的数据" : humanize(r.combined))
    }

    /// 安装：支持 .apk / .apks / .xapk / .zip（内含多个 apk 时走 install-multiple）
    static func install(serial: String, path: String, allowDowngrade: Bool = true) async -> (Bool, String) {
        let ext = (path as NSString).pathExtension.lowercased()
        let flags = allowDowngrade ? "-r -g -d" : "-r -g"

        if ext == "apk" {
            let r = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) install \(flags) \(Env.q(path)) 2>&1", timeout: 900)
            return judge(r.combined)
        }

        // 解包后安装
        let dir = NSTemporaryDirectory() + "emu-install-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        _ = await ProcessRunner.run("unzip -o -q \(Env.q(path)) -d \(Env.q(dir)) 2>&1", timeout: 120)
        let apks = ((try? FileManager.default.subpathsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.lowercased().hasSuffix(".apk") }
            .map { dir + "/" + $0 }
        guard !apks.isEmpty else { return (false, "这个文件里没有 APK") }
        if apks.count == 1 {
            let r = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) install \(flags) \(Env.q(apks[0])) 2>&1", timeout: 900)
            return judge(r.combined)
        }
        let list = apks.map { Env.q($0) }.joined(separator: " ")
        let r = await ProcessRunner.run("\(Env.q(Env.adb)) -s \(serial) install-multiple \(flags) \(list) 2>&1", timeout: 900)
        return judge(r.combined)
    }

    static func judge(_ output: String) -> (Bool, String) {
        if output.contains("Success") { return (true, "安装成功") }
        return (false, humanize(output))
    }

    /// 把 adb 的英文报错翻成人话
    static func humanize(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let map: [(String, String)] = [
            ("INSTALL_FAILED_UPDATE_INCOMPATIBLE", "这台设备上已经装了同包名但签名不同的版本，要先卸载旧版"),
            ("INSTALL_FAILED_INSUFFICIENT_STORAGE", "设备存储空间不够"),
            ("INSTALL_FAILED_VERSION_DOWNGRADE", "要装的版本比已装的旧"),
            ("INSTALL_PARSE_FAILED_NO_CERTIFICATES", "这个 APK 没有签名，装不上"),
            ("INSTALL_PARSE_FAILED_NOT_APK", "这个文件不是有效的 APK"),
            ("INSTALL_FAILED_NO_MATCHING_ABIS", "这个 APK 不支持当前设备的 CPU 架构"),
            ("INSTALL_FAILED_OLDER_SDK", "这个应用要求更高的安卓版本"),
            ("INSTALL_FAILED_ALREADY_EXISTS", "已经装过了"),
            ("INSTALL_FAILED_USER_RESTRICTED", "系统限制安装（需要在设备上允许未知来源）"),
            ("no devices/emulators found", "模拟器没在运行"),
            ("device offline", "设备连上了但还没准备好，稍等几秒再试"),
            ("device 'emulator-", "找不到指定的模拟器"),
            ("cannot connect to daemon", "安卓调试服务没启动，点「修复 adb」重试"),
            ("Failure [", "安装失败："),
        ]
        for (k, v) in map where t.contains(k) {
            if k == "Failure [" { return v + t.replacingOccurrences(of: "Failure [", with: "").replacingOccurrences(of: "]", with: "") }
            return v
        }
        if t.isEmpty { return "未知错误（没有任何输出）" }
        return t.split(separator: "\n").prefix(2).joined(separator: " ")
    }
}
