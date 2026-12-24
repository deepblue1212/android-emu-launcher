import Foundation

/// launchd 托管的守护状态
enum DaemonState: Equatable, Sendable {
    case notLoaded                 // 没有加载（未开启常驻）
    case loadedNoProcess           // 已加载但进程没在跑（等待拉起/已退出）
    case running(pid: Int)         // 进程在跑
    case error(String)             // 读取失败

    var isLoaded: Bool {
        switch self {
        case .notLoaded: return false
        default: return true
        }
    }
    var pid: Int? {
        if case .running(let p) = self { return p }
        return nil
    }
    var display: String {
        switch self {
        case .notLoaded: return "未开启常驻"
        case .loadedNoProcess: return "已托管 · 等待拉起"
        case .running(let p): return "已托管 · PID \(p)"
        case .error(let m): return "状态读取失败：\(m)"
        }
    }
}

/// 一台模拟器的守护配置
struct DaemonConfig: Sendable, Equatable {
    var avd: String
    var port: Int = 5554
    var gpu: String = "swiftshader_indirect"
    var memoryMB: Int = 4096
    var cores: Int = 4
    var coldBoot: Bool = true          // true = -no-snapshot-load
    var extraArgs: String = ""
    var noAudio: Bool = true
    var noBootAnim: Bool = true

    var slug: String { Daemon.slug(avd) }
}

enum Daemon {
    /// 主 AVD 沿用老 label，保证已有部署不被打断；其它 AVD 各用各的
    static func label(for avd: String) -> String {
        let primary = UserDefaults.standard.string(forKey: "primaryAVD") ?? "whhx_test"
        if avd == primary || avd == "whhx_test" {
            return "com.hongfu.flynniu.emulator"
        }
        return "com.hongfu.flynniu.emulator.\(slug(avd))"
    }
    static func slug(_ avd: String) -> String {
        let s = avd.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if !s.isEmpty { return s }
        // 纯中文等非 ASCII 名字：用稳定哈希兜底，保证文件名合法
        var h: UInt64 = 1469598103934665603
        for b in avd.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return "avd-" + String(h % 100000, radix: 16)
    }
    static func plistPath(_ avd: String) -> String {
        "\(Env.home)/Library/LaunchAgents/\(label(for: avd)).plist"
    }
    static func scriptPath(_ avd: String) -> String {
        if label(for: avd) == "com.hongfu.flynniu.emulator" {
            return Env.daemonScript
        }
        return "\(Env.home)/whhx/emu-daemon-\(slug(avd)).sh"
    }
    /// launchd 抓的 stdout / stderr（模拟器本体输出都在这儿）
    static func outPath(_ avd: String) -> String {
        Env.logDir + "/emulator-\(slug(avd)).out"
    }
    static func errPath(_ avd: String) -> String {
        Env.logDir + "/emulator-\(slug(avd)).err"
    }
    /// 守护脚本自己写的事件日志
    static func emuLogPath(_ avd: String) -> String {
        Env.logDir + "/daemon-\(slug(avd)).log"
    }

    // MARK: - 生成脚本与 plist

    static func scriptText(_ c: DaemonConfig) -> String {
        var flags = ["-avd \(c.avd)", "-port \(c.port)"]
        // 冷启动才禁用快照；否则走 quickboot（默认会加载快照，启动快很多）
        if c.coldBoot { flags.append("-no-snapshot-load") }
        if c.noBootAnim { flags.append("-no-boot-anim") }
        flags.append("-gpu \(c.gpu)")
        // 免 root 拿 permissive：避免 adb root 重启 adbd 的竞态
        flags.append("-selinux permissive")
        flags.append("-memory \(c.memoryMB)")
        flags.append("-cores \(c.cores)")
        if c.noAudio { flags.append("-no-audio") }
        flags.append("-netdelay none -netspeed full")
        flags.append("-no-metrics")
        if !c.extraArgs.isEmpty { flags.append(c.extraArgs) }
        let argLine = flags.joined(separator: " ")
        let serial = "emulator-\(c.port)"
        let logDir = "\(Env.home)/Library/Logs/FlyNiuEmu"

        return """
        #!/bin/bash
        # 由「安卓模拟启动器」自动生成 —— 版本 \(Env.daemonVersion)
        # 手改会在下次启动 App 时被覆盖；要自定义请改 App 里的启动参数。
        set -uo pipefail
        export ANDROID_HOME="\(Env.sdk)"
        export ANDROID_SDK_ROOT="\(Env.sdk)"
        export JAVA_HOME="\(JDKLocator.path)"
        export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        ADB="$ANDROID_HOME/platform-tools/adb"
        EMU="$ANDROID_HOME/emulator/emulator"
        AVD="\(c.avd)"
        SERIAL="\(serial)"
        LOGDIR="\(logDir)"
        LOG="$LOGDIR/daemon-\(c.slug).log"
        STAMP="$LOGDIR/.restart-\(c.slug).stamps"
        LOCK="$LOGDIR/.lock-\(c.slug)"
        mkdir -p "$LOGDIR"
        log() { printf '%s %s\\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

        # 日志轮转：超过 5MB 只留尾部 1MB
        if [ -f "$LOG" ] && [ "$(stat -f%z "$LOG" 2>/dev/null || echo 0)" -gt 5242880 ]; then
          tail -c 1048576 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG"
        fi

        # 崩溃熔断：10 分钟内重启 3 次就退避，避免 launchd 无限拉起烧 CPU
        NOW=$(date +%s)
        touch "$STAMP"
        awk -v now="$NOW" '$1 > now-600' "$STAMP" > "$STAMP.tmp" 2>/dev/null && mv "$STAMP.tmp" "$STAMP"
        COUNT=$(wc -l < "$STAMP" 2>/dev/null | tr -d ' ')
        if [ "${COUNT:-0}" -ge 3 ]; then
          log "10 分钟内已重启 ${COUNT} 次，退避 300 秒后正常退出（不再被拉起）"
          sleep 300
          exit 0
        fi
        echo "$NOW" >> "$STAMP"

        # 单实例锁：防止同一 AVD 被拉起两份
        if ! mkdir "$LOCK" 2>/dev/null; then
          OWNER=$(cat "$LOCK/pid" 2>/dev/null || echo "")
          if [ -n "$OWNER" ] && kill -0 "$OWNER" 2>/dev/null; then
            log "已有守护进程 pid=$OWNER，本实例退出"
            exit 0
          fi
          rm -rf "$LOCK"
          mkdir "$LOCK" 2>/dev/null || exit 0
        fi
        echo $$ > "$LOCK/pid"
        trap 'rm -rf "$LOCK"' EXIT INT TERM

        if [ ! -x "$EMU" ]; then
          log "找不到模拟器程序: $EMU"
          exit 1
        fi

        device_state() { "$ADB" -s "$SERIAL" get-state 2>/dev/null | tr -d '\\r\\n'; }

        STATE=$(device_state)
        if [ "$STATE" = "device" ] || [ "$STATE" = "offline" ]; then
          log "检测到 $SERIAL 已在线（$STATE），等待它退出"
          while :; do
            S=$(device_state)
            [ "$S" = "device" ] || [ "$S" = "offline" ] || break
            sleep 10
          done
          log "$SERIAL 已离线，准备重新拉起"
        fi

        # 清理上次异常退出留下的锁文件
        if ! pgrep -f "qemu-system-aarch64 .*-avd $AVD" >/dev/null 2>&1; then
          rm -f "$HOME/.android/avd/$AVD.avd"/*.lock 2>/dev/null
        fi

        log "启动 emulator -avd $AVD -port \(c.port)"
        exec "$EMU" \(argLine)
        """
    }
    static func plistText(_ c: DaemonConfig) -> String {
        let lab = label(for: c.avd)
        let script = scriptPath(c.avd)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(lab)</string>
            <key>ProgramArguments</key>
            <array>
                <string>/bin/bash</string>
                <string>\(script)</string>
            </array>
            <key>EnvironmentVariables</key>
            <dict>
                <key>HOME</key><string>\(Env.home)</string>
                <key>ANDROID_HOME</key><string>\(Env.sdk)</string>
                <key>ANDROID_SDK_ROOT</key><string>\(Env.sdk)</string>
                <key>JAVA_HOME</key><string>\(JDKLocator.path)</string>
            </dict>
            <key>RunAtLoad</key><true/>
            <key>KeepAlive</key>
            <dict><key>SuccessfulExit</key><false/></dict>
            <key>ThrottleInterval</key><integer>15</integer>
            <key>ExitTimeOut</key><integer>60</integer>
            <key>StandardOutPath</key><string>\(outPath(c.avd))</string>
            <key>StandardErrorPath</key><string>\(errPath(c.avd))</string>
            <key>ProcessType</key><string>Adaptive</string>
            <key>LimitLoadToSessionType</key><string>Aqua</string>
        </dict>
        </plist>
        """
    }

    /// 把脚本/plist 写成最新版（内容不同才写，避免无谓重启）
    @discardableResult
    static func materialize(_ c: DaemonConfig) -> (script: Bool, plist: Bool) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: "\(Env.home)/whhx", withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: "\(Env.home)/Library/LaunchAgents", withIntermediateDirectories: true)

        func writeIfChanged(_ path: String, _ text: String, mode: Int) -> Bool {
            if let old = try? String(contentsOfFile: path, encoding: .utf8), old == text { return false }
            do {
                try text.write(toFile: path, atomically: true, encoding: .utf8)
                try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
                return true
            } catch { return false }
        }

        let s = writeIfChanged(scriptPath(c.avd), scriptText(c), mode: 0o755)
        let p = writeIfChanged(plistPath(c.avd), plistText(c), mode: 0o644)
        return (s, p)
    }

    // MARK: - launchctl

    static func state(_ avd: String) async -> DaemonState {
        let lab = label(for: avd)
        let r = await ProcessRunner.run("launchctl print gui/\(getuid())/\(lab) 2>&1", timeout: 15)
        if r.code != 0 {
            if r.combined.contains("Could not find service") || r.combined.contains("no such process") {
                return .notLoaded
            }
            return .notLoaded
        }
        // state = running / not running
        var pid: Int? = nil
        for line in r.out.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("pid = ") { pid = Int(l.dropFirst(6)) }
        }
        if r.out.contains("state = running") {
            return .running(pid: pid ?? -1)
        }
        return .loadedNoProcess
    }

    /// 幂等加载：已加载则不重复 bootstrap
    @discardableResult
    static func load(_ avd: String) async -> (ok: Bool, message: String) {
        let lab = label(for: avd)
        let st = await state(avd)
        if st.isLoaded {
            if case .loadedNoProcess = st {
                let r = await ProcessRunner.run("launchctl kickstart -k gui/\(getuid())/\(lab) 2>&1", timeout: 30)
                return (r.code == 0, r.code == 0 ? "已重新拉起" : r.combined)
            }
            return (true, "已在托管中")
        }
        let r = await ProcessRunner.run("launchctl bootstrap gui/\(getuid()) \(Env.q(plistPath(avd))) 2>&1", timeout: 60)
        if r.code != 0 {
            let msg = r.combined
            // 5: Input/output error 通常表示"已经加载"，按成功处理
            if msg.contains("Input/output error") { return (true, "已加载") }
            return (false, msg.isEmpty ? "bootstrap 失败（退出码 \(r.code)）" : msg)
        }
        _ = await ProcessRunner.run("launchctl enable gui/\(getuid())/\(lab) 2>&1", timeout: 20)
        return (true, "已开启常驻")
    }

    @discardableResult
    static func unload(_ avd: String) async -> (ok: Bool, message: String) {
        let lab = label(for: avd)
        let st = await state(avd)
        guard st.isLoaded else { return (true, "本来就没开启") }
        let r = await ProcessRunner.run("launchctl bootout gui/\(getuid())/\(lab) 2>&1", timeout: 40)
        return (r.code == 0, r.code == 0 ? "已关闭常驻" : r.combined)
    }

    /// 列出所有由本 App 托管的 launchd 服务
    static func allManaged() async -> [String] {
        let r = await ProcessRunner.run("launchctl list 2>/dev/null | grep -E 'com\\.hongfu\\.flynniu\\.emulator' | awk '{print $3}'", timeout: 20)
        return r.out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// 日志尾部
    static func tail(_ path: String, lines: Int = 200) -> String {
        guard FileManager.default.fileExists(atPath: path) else { return "" }
        let r = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        let arr = r.split(separator: "\n", omittingEmptySubsequences: false)
        return arr.suffix(lines).joined(separator: "\n")
    }
}
