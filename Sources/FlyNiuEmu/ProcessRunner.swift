import Foundation

/// 命令执行结果
struct CommandResult: Sendable {
    let code: Int32
    let out: String
    let err: String
    let timedOut: Bool

    var combined: String {
        let a = out.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = err.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + "\n" + b
    }
    var ok: Bool { code == 0 && !timedOut }
    /// 输出里出现这些词也算成功（有些工具不返回 0）
    func okOr(_ needles: [String]) -> Bool {
        ok || needles.contains { combined.contains($0) }
    }
}

/// 异步进程执行器。
/// 关键点：把命令包进 bash 并开启 job control（set -m），子进程会落在独立进程组；
/// 超时时向整个进程组发信号，避免 adb/emulator 变成孤儿进程。
enum ProcessRunner {

    /// 基础环境（GUI 进程拿不到用户 shell 的 PATH，必须自己拼）
    static func environment(extra: [String: String] = [:]) -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        let sdk = "\(home)/Library/Android/sdk"
        let jdk = JDKLocator.path
        var paths = [
            "\(jdk)/bin",
            "\(sdk)/platform-tools",
            "\(sdk)/emulator",
            "\(sdk)/cmdline-tools/latest/bin",
            "\(sdk)/tools/bin",
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        if let existing = e["PATH"] {
            paths.append(existing)
        }
        e["PATH"] = paths.joined(separator: ":")
        e["ANDROID_HOME"] = sdk
        e["ANDROID_SDK_ROOT"] = sdk
        e["JAVA_HOME"] = jdk
        e["LANG"] = "en_US.UTF-8"
        e["LC_ALL"] = "en_US.UTF-8"
        // 防止 adb 在 GUI 环境下找不到 socket
        if e["HOME"] == nil { e["HOME"] = home }
        for (k, v) in extra { e[k] = v }
        return e
    }

    /// 执行命令，异步返回。
    static func run(
        _ command: String,
        timeout: TimeInterval = 120,
        env: [String: String] = [:],
        currentDirectory: String? = nil
    ) async -> CommandResult {
        await withCheckedContinuation { (cont: CheckedContinuation<CommandResult, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            // 注意：这里不能加 `set -m`。
            // 打开 job control 会让每条子命令各自成为独立进程组，kill(-pgid) 就清不干净；
            // 不加的话所有子进程继承 bash 的进程组，超时时一个 kill(-pgid) 能整组清理。
            p.arguments = ["-lc", command]
            p.environment = environment(extra: env)
            if let d = currentDirectory { p.currentDirectoryURL = URL(fileURLWithPath: d) }

            let outPipe = Pipe()
            let errPipe = Pipe()
            p.standardOutput = outPipe
            p.standardError = errPipe
            p.standardInput = FileHandle.nullDevice

            // 用线程安全的收集器，边读边收，避免 64KB 管道缓冲区写满导致死锁
            let box = OutputBox()
            outPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil } else { box.appendOut(d) }
            }
            errPipe.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                if d.isEmpty { h.readabilityHandler = nil } else { box.appendErr(d) }
            }

            let state = OnceFlag()
            let finish: (Int32, Bool) -> Void = { code, timedOut in
                guard state.claim() else { return }
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                // 把管道里残留的内容读干净
                let restOut = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
                let restErr = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                if !restOut.isEmpty { box.appendOut(restOut) }
                if !restErr.isEmpty { box.appendErr(restErr) }
                cont.resume(returning: CommandResult(
                    code: code,
                    out: box.outString,
                    err: box.errString,
                    timedOut: timedOut
                ))
            }

            p.terminationHandler = { proc in finish(proc.terminationStatus, false) }

            do {
                try p.run()
            } catch {
                box.appendErr(Data("启动失败: \(error.localizedDescription)".utf8))
                finish(-1, false)
                return
            }

            let pid = p.processIdentifier
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                guard p.isRunning else { return }
                // 先礼后兵：查真实 PGID（不一定是 bash 的 PID），对整组发信号，
                // 否则 adb/emulator 会变成孤儿进程。
                let pgid = ProcessRunner.pgid(of: pid)
                let killGroup: (Int32) -> Void = { sig in
                    if pgid > 0 { kill(-pgid, sig) }
                    kill(pid, sig)
                }
                killGroup(SIGTERM)
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                    if p.isRunning {
                        killGroup(SIGKILL)
                    }
                }
                finish(-2, true)
            }
        }
    }

    /// 只取 stdout 的便捷写法
    static func text(_ command: String, timeout: TimeInterval = 60) async -> String {
        await run(command, timeout: timeout).out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 取进程的组 ID（失败返回 -1）
    static func pgid(of pid: Int32) -> Int32 {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.stride
        let r = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
        if r == size { return Int32(bitPattern: info.pbi_pgid) }
        // 兜底：用 ps
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-o", "pgid=", "-p", "\(pid)"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        let s = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Int32(s) ?? -1
    }
}

/// 线程安全的输出收集器
final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var outData = Data()
    private var errData = Data()
    private let cap = 512 * 1024

    func appendOut(_ d: Data) { lock.lock(); outData.append(d); trim(&outData); lock.unlock() }
    func appendErr(_ d: Data) { lock.lock(); errData.append(d); trim(&errData); lock.unlock() }
    private func trim(_ d: inout Data) {
        if d.count > cap { d = d.suffix(cap) }
    }
    var outString: String { lock.lock(); defer { lock.unlock() }; return String(decoding: outData, as: UTF8.self) }
    var errString: String { lock.lock(); defer { lock.unlock() }; return String(decoding: errData, as: UTF8.self) }
}

/// 只允许执行一次的标记（防止 terminationHandler 与超时分支重复 resume）
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// 查找可用的 JDK（模拟器需要，找不到也不致命）
enum JDKLocator {
    static let path: String = {
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/jdk/jdk17/Contents/Home",
            "\(home)/jdk/jdk21/Contents/Home",
            "/Library/Java/JavaVirtualMachines/jdk-17.jdk/Contents/Home",
            "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"
        ]
        for c in candidates where FileManager.default.fileExists(atPath: c + "/bin/java") {
            return c
        }
        return candidates[0]
    }()
}
