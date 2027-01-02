import Foundation
import Darwin

// MARK: - Safe Non-Sudo System Maintenance & Startup Item Manager
// Pure Foundation + Darwin (~0.5ms idle overhead = 0; runs strictly on demand).
// Single source of truth shared by `MonitorStore`, `PopoverView`, and `HeadlessCLI`.

enum PulseBarSystemOps {
    struct OptimizeStep {
        let name: String
        let ok: Bool
        let detail: String
    }

    struct OptimizeReport {
        let dryRun: Bool
        let steps: [OptimizeStep]
    }

    struct StartupItem: Identifiable, Hashable {
        let id: String          // launchd label
        let label: String
        let program: String
        let plistPath: String
        let enabled: Bool
        let running: Bool
        let runAtLoad: Bool
        let scope: String       // "user" or "system"
        let editable: Bool      // true only for user LaunchAgents that aren't com.apple.*
    }

    struct ToggleResult {
        let ok: Bool
        let message: String
    }

    // Shared DNS flush (system + Surge if present)
    static func flushDNS() -> (ok: Bool, detail: String) {
        let (code, _) = runProcess(path: "/usr/bin/dscacheutil", args: ["-flushcache"])
        let surgeCLI = "/Applications/Surge.app/Contents/Applications/surge-cli"
        var surgeOK = false
        if FileManager.default.isExecutableFile(atPath: surgeCLI) {
            let (sCode, _) = runProcess(path: surgeCLI, args: ["flush", "dns"])
            surgeOK = (sCode == 0)
        }
        if code == 0 && surgeOK {
            return (true, "系统与 Surge DNS 已刷新")
        } else if code == 0 {
            return (true, "系统 DNS 已刷新")
        }
        return (false, "DNS 刷新失败")
    }

    // Bounded, non-sudo routine optimization (inspired by `mo optimize`).
    static func optimize(dryRun: Bool = false, home: String = NSHomeDirectory()) -> OptimizeReport {
        var steps: [OptimizeStep] = []

        if dryRun {
            let hy = PulseBarHygiene.cleanup(home: home, includeSystem: false, includeInstallers: false, dryRun: true)
            let hyDetail = hy.whitelistError ?? (hy.removedCount == 0 ? "已干净 (0 项)" : "将清理 \(hy.removedCount) 项 (\(PulseBarHygiene.fmtBytes(hy.reclaimedBytes)))")
            steps.append(OptimizeStep(name: "PulseBar 缓存自检", ok: hy.whitelistError == nil, detail: hyDetail))
            steps.append(OptimizeStep(name: "DNS 缓存刷新", ok: true, detail: "将执行 dscacheutil -flushcache" + (FileManager.default.isExecutableFile(atPath: "/Applications/Surge.app/Contents/Applications/surge-cli") ? " + surge-cli flush dns" : "")))
            steps.append(OptimizeStep(name: "QuickLook 缩略图缓存", ok: true, detail: "将执行 qlmanage -r cache"))
            steps.append(OptimizeStep(name: "内存页回收", ok: true, detail: "将执行 malloc_zone_pressure_relief"))
            return OptimizeReport(dryRun: true, steps: steps)
        }

        // 1. Clean PulseBar's own stale caches/legacy items (fail-closed on whitelist error)
        let hy = PulseBarHygiene.cleanup(home: home, includeSystem: false, includeInstallers: false, dryRun: false)
        if let err = hy.whitelistError {
            steps.append(OptimizeStep(name: "PulseBar 缓存自检", ok: false, detail: err))
        } else {
            let msg = hy.removedCount == 0
                ? "已干净 (0 项)"
                : "清理 \(hy.removedCount) 项 (\(PulseBarHygiene.fmtBytes(hy.reclaimedBytes)))"
            steps.append(OptimizeStep(name: "PulseBar 缓存自检", ok: true, detail: msg))
        }

        // 2. Refresh DNS (system + Surge)
        let dns = flushDNS()
        steps.append(OptimizeStep(name: "DNS 缓存刷新", ok: dns.ok, detail: dns.detail))

        // 3. Reset QuickLook thumbnail cache (safe, non-sudo)
        let qlBin = "/usr/bin/qlmanage"
        if FileManager.default.isExecutableFile(atPath: qlBin) {
            let (qlCode, _) = runProcess(path: qlBin, args: ["-r", "cache"])
            steps.append(OptimizeStep(name: "QuickLook 缩略图缓存", ok: qlCode == 0, detail: qlCode == 0 ? "缩略图缓存已重建" : "跳过 (exit \(qlCode))"))
        }

        // 4. Reclaim freed Darwin libmalloc pages
        malloc_zone_pressure_relief(nil, 0)
        steps.append(OptimizeStep(name: "内存页回收", ok: true, detail: "已归还空闲堆内存页"))

        return OptimizeReport(dryRun: false, steps: steps)
    }

    // List LaunchAgents safely (user LaunchAgents editable via reversible launchctl disable/enable).
    static func listStartupItems(
        home: String = NSHomeDirectory(),
        includeSystemAgents: Bool = false
    ) -> [StartupItem] {
        let uid = getuid()
        let disabledMap = queryDisabledServices(uid: uid)
        let runningSet = queryRunningServices()
        return parseStartupItems(
            userDir: "\(home)/Library/LaunchAgents",
            systemDir: includeSystemAgents ? "/Library/LaunchAgents" : nil,
            disabledMap: disabledMap,
            runningSet: runningSet
        )
    }

    // Pure parser (unit-testable without spawning launchctl!).
    static func parseStartupItems(
        userDir: String,
        systemDir: String?,
        disabledMap: [String: Bool],
        runningSet: Set<String>
    ) -> [StartupItem] {
        let fm = FileManager.default
        var items: [StartupItem] = []
        var seen = Set<String>()

        func scanDir(_ dir: String, scope: String, editableDir: Bool) {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in entries.sorted() where name.hasSuffix(".plist") {
                let full = "\(dir)/\(name)"
                var st = stat()
                guard Darwin.lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: full)),
                      let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                      let label = dict["Label"] as? String,
                      !label.isEmpty,
                      seen.insert(label).inserted else { continue }

                let program: String
                if let prog = dict["Program"] as? String, !prog.isEmpty {
                    program = (prog as NSString).lastPathComponent
                } else if let args = dict["ProgramArguments"] as? [String], let first = args.first, !first.isEmpty {
                    program = (first as NSString).lastPathComponent
                } else {
                    program = (name as NSString).deletingPathExtension
                }

                let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? false
                let explicitDisabled = (dict["Disabled"] as? Bool) ?? false
                let isDisabled = disabledMap[label] ?? explicitDisabled
                let editable = editableDir && !label.hasPrefix("com.apple.")

                items.append(StartupItem(
                    id: label,
                    label: label,
                    program: program,
                    plistPath: full,
                    enabled: !isDisabled,
                    running: runningSet.contains(label),
                    runAtLoad: runAtLoad,
                    scope: scope,
                    editable: editable
                ))
            }
        }

        scanDir(userDir, scope: "user", editableDir: true)
        if let systemDir {
            scanDir(systemDir, scope: "system", editableDir: false)
        }

        items.sort {
            if $0.editable != $1.editable { return $0.editable }
            if $0.enabled != $1.enabled { return $0.enabled }
            return $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending
        }
        return items
    }

    // Reversible native toggle: never deletes the plist file!
    static func setStartupItemEnabled(_ item: StartupItem, enabled: Bool) -> ToggleResult {
        guard item.editable else {
            return ToggleResult(ok: false, message: "系统项不可修改：\(item.label)")
        }
        guard FileManager.default.fileExists(atPath: item.plistPath) else {
            return ToggleResult(ok: false, message: "找不到 plist：\(item.label)")
        }
        let domain = "gui/\(getuid())"
        let target = "\(domain)/\(item.label)"
        if enabled {
            let (eCode, eOut) = runProcess(path: "/bin/launchctl", args: ["enable", target])
            if eCode != 0 {
                return ToggleResult(ok: false, message: "启用失败：\(eOut.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            _ = runProcess(path: "/bin/launchctl", args: ["bootstrap", domain, item.plistPath])
            return ToggleResult(ok: true, message: "已启用 \(item.program)")
        } else {
            let (dCode, dOut) = runProcess(path: "/bin/launchctl", args: ["disable", target])
            if dCode != 0 {
                return ToggleResult(ok: false, message: "禁用失败：\(dOut.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            _ = runProcess(path: "/bin/launchctl", args: ["bootout", target])
            return ToggleResult(ok: true, message: "已禁用 \(item.program)（可随时恢复）")
        }
    }

    static func parseDisabledOutput(_ text: String) -> [String: Bool] {
        var map: [String: Bool] = [:]
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("\""), let endQuote = line.dropFirst().firstIndex(of: "\"") else { continue }
            let label = String(line[line.index(after: line.startIndex)..<endQuote])
            if line.contains("=> disabled") || line.contains("=> true") {
                map[label] = true
            } else if line.contains("=> enabled") || line.contains("=> false") {
                map[label] = false
            }
        }
        return map
    }

    private static func queryDisabledServices(uid: uid_t) -> [String: Bool] {
        let (code, out) = runProcess(path: "/bin/launchctl", args: ["print-disabled", "gui/\(uid)"])
        guard code == 0 else { return [:] }
        return parseDisabledOutput(out)
    }

    private static func queryRunningServices() -> Set<String> {
        let (code, out) = runProcess(path: "/bin/launchctl", args: ["list"])
        guard code == 0 else { return [] }
        var running = Set<String>()
        for line in out.split(separator: "\n").dropFirst() {
            let cols = line.split(separator: "\t", maxSplits: 2)
            if cols.count == 3, cols[0] != "-" {
                running.insert(String(cols[2]))
            }
        }
        return running
    }

    // Shared bounded POSIX spawn runner (~3.5ms, zero shell, CLOEXEC, process-group timeout kill & output cap).
    // When `mergeStderr` is false, stderr is routed to /dev/null so stdout stays clean for parsers.
    static func runProcess(
        path: String,
        args: [String],
        mergeStderr: Bool = true,
        timeoutSeconds: TimeInterval = PulseBarPolicy.defaultProcessTimeoutSec,
        maxOutputBytes: Int = PulseBarPolicy.maxProcessOutputBytes
    ) -> (Int32, String) {
        var fds: [Int32] = [0, 0]
        guard Darwin.pipe(&fds) == 0 else { return (-1, "") }
        let readFD = fds[0]
        let writeFD = fds[1]
        _ = Darwin.fcntl(readFD, F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(writeFD, F_SETFD, FD_CLOEXEC)
        _ = Darwin.fcntl(readFD, F_SETFL, Darwin.fcntl(readFD, F_GETFL) | O_NONBLOCK)

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        posix_spawn_file_actions_addclose(&fileActions, readFD)
        posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDOUT_FILENO)
        if mergeStderr {
            posix_spawn_file_actions_adddup2(&fileActions, writeFD, STDERR_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        }
        posix_spawn_file_actions_addclose(&fileActions, writeFD)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        let flags = Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)
        posix_spawnattr_setflags(&attr, flags)
        posix_spawnattr_setpgroup(&attr, 0)
        defer { posix_spawnattr_destroy(&attr) }

        let argvStrings = [path] + args
        var cArgs: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        cArgs.append(nil)
        defer { for p in cArgs { free(p) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, &fileActions, &attr, &cArgs, environ)
        Darwin.close(writeFD)
        guard rc == 0 else {
            Darwin.close(readFD)
            return (-1, String(cString: strerror(rc)))
        }

        let effectiveTimeout = max(0.05, timeoutSeconds)
        let deadlineNs = DispatchTime.now().uptimeNanoseconds + UInt64(effectiveTimeout * 1_000_000_000)
        var output = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        var timedOut = false
        var capped = false

        while true {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if nowNs >= deadlineNs {
                timedOut = true
                break
            }
            let remainMs = Int32(min(Int64(Int32.max), Int64((deadlineNs - nowNs) / 1_000_000) + 1))
            var pfd = pollfd(fd: readFD, events: Int16(POLLIN | POLLHUP), revents: 0)
            let pr = Darwin.poll(&pfd, 1, remainMs)
            if pr < 0 {
                if errno == EINTR { continue }
                break
            }
            if pr == 0 {
                timedOut = true
                break
            }
            var eof = false
            while true {
                if DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                    timedOut = true
                    break
                }
                let n = Darwin.read(readFD, &buf, buf.count)
                if n > 0 {
                    if !capped {
                        let remaining = max(0, maxOutputBytes - output.count)
                        if remaining > 0 {
                            output.append(buf, count: min(n, remaining))
                        }
                        if output.count >= maxOutputBytes {
                            capped = true
                        }
                    }
                } else if n == 0 {
                    eof = true
                    break
                } else {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK { break }
                    eof = true
                    break
                }
            }
            if timedOut || eof { break }
        }
        Darwin.close(readFD)

        func reapBounded(_ targetPID: pid_t, graceNs: UInt64, statusOut: inout Int32) -> Bool {
            let limit = DispatchTime.now().uptimeNanoseconds + graceNs
            while true {
                let w = Darwin.waitpid(targetPID, &statusOut, WNOHANG)
                if w == targetPID { return true }
                if w < 0 {
                    if errno == EINTR { continue }
                    return true // ECHILD or invalid PID: nothing left to reap
                }
                if DispatchTime.now().uptimeNanoseconds >= limit { return false }
                usleep(5_000)
            }
        }

        var status: Int32 = 0
        if timedOut {
            // Terminate entire child process group cleanly, then SIGKILL with bounded reap + shared timer reaper (zero blocked threads, zero zombies)
            _ = Darwin.kill(-pid, SIGTERM)
            _ = Darwin.kill(pid, SIGTERM)
            if !reapBounded(pid, graceNs: 120_000_000, statusOut: &status) {
                _ = Darwin.kill(-pid, SIGKILL)
                _ = Darwin.kill(pid, SIGKILL)
                if !reapBounded(pid, graceNs: PulseBarPolicy.finalReapGraceNs, statusOut: &status) {
                    ZombieReaper.shared.track(pid)
                }
            }
            return (-2, String(decoding: output, as: UTF8.self))
        }

        // Wait bounded for exit after pipe EOF (in case child closed stdout before exiting)
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let remainingNs = nowNs < deadlineNs ? (deadlineNs - nowNs) : 50_000_000
        if !reapBounded(pid, graceNs: remainingNs, statusOut: &status) {
            _ = Darwin.kill(-pid, SIGKILL)
            _ = Darwin.kill(pid, SIGKILL)
            if !reapBounded(pid, graceNs: PulseBarPolicy.finalReapGraceNs, statusOut: &status) {
                ZombieReaper.shared.track(pid)
            }
            return (-2, String(decoding: output, as: UTF8.self))
        }

        let exitCode: Int32
        if (status & 0x7f) == 0 {
            exitCode = (status >> 8) & 0xff
        } else {
            exitCode = -1
        }
        // Use lossless UTF-8 replacement decoding so byte-capped mid-character truncation preserves captured output
        return (exitCode, String(decoding: output, as: UTF8.self))
    }

    // MARK: - On-Demand Local Listening TCP Ports (Zero background polling, identity-verified PID termination)

    struct ListeningPort: Identifiable, Hashable {
        enum Exposure: String, Hashable {
            case loopback
            case lanExposed
        }

        var id: String { "\(pid):\(port)" }
        let pid: Int32
        let process: String
        let port: Int
        let address: String
        let startTimeSec: UInt64

        var exposure: Exposure { Self.classifyAddress(address) }
        var isLANExposed: Bool { exposure == .lanExposed }

        static func classifyAddress(_ raw: String) -> Exposure {
            let cleaned = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                .lowercased()
            if cleaned == "127.0.0.1"
                || cleaned == "::1"
                || cleaned == "localhost"
                || cleaned.hasPrefix("127.") {
                return .loopback
            }
            return .lanExposed
        }

        init(pid: Int32, process: String, port: Int, address: String, startTimeSec: UInt64 = 0) {
            self.pid = pid
            self.process = process
            self.port = port
            self.address = address
            self.startTimeSec = startTimeSec
        }
    }

    static func processStartTime(pid: Int32) -> ProcessStart? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let sz = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sz)
        guard ret == sz, info.pbi_start_tvsec > 0 else { return nil }
        return ProcessStart(sec: info.pbi_start_tvsec, usec: info.pbi_start_tvusec)
    }

    static func processStartTimeSec(pid: Int32) -> UInt64? {
        processStartTime(pid: pid)?.sec
    }

    static func listListeningPorts() -> [ListeningPort] {
        let lsof = "/usr/sbin/lsof"
        guard FileManager.default.isExecutableFile(atPath: lsof) else { return [] }
        let (code, out) = runProcess(path: lsof, args: ["-nP", "-iTCP", "-sTCP:LISTEN"], timeoutSeconds: 4.0)
        guard code == 0, !out.isEmpty else { return [] }

        var byKey: [String: ListeningPort] = [:]
        for (idx, rawLine) in out.split(separator: "\n").enumerated() {
            if idx == 0 { continue } // header
            let parts = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 9, let pid = Int32(parts[1]) else { continue }
            let cmd = String(parts[0]).replacingOccurrences(of: "\\x20", with: " ")
            let nameField = String(parts[8])
            guard let colonIdx = nameField.lastIndex(of: ":") else { continue }
            let portStr = String(nameField[nameField.index(after: colonIdx)...])
            guard let port = Int(portStr) else { continue }
            let addr = String(nameField[..<colonIdx])
            let key = "\(pid):\(port)"
            if let existing = byKey[key] {
                if !existing.isLANExposed && ListeningPort.classifyAddress(addr) == .lanExposed {
                    byKey[key] = ListeningPort(pid: pid, process: cmd, port: port, address: addr, startTimeSec: existing.startTimeSec)
                }
            } else {
                let startSec = processStartTimeSec(pid: pid) ?? 0
                byKey[key] = ListeningPort(pid: pid, process: cmd, port: port, address: addr, startTimeSec: startSec)
            }
        }
        return byKey.values.sorted { a, b in
            if a.isLANExposed != b.isLANExposed { return a.isLANExposed }
            return a.port < b.port
        }
    }

    /// Re-verifies process identity, start time & port ownership right before sending SIGTERM (prevents PID reuse accidents).
    static func stopListeningPort(
        pid: Int32,
        expectedProcess: String,
        expectedPort: Int,
        expectedStartTimeSec: UInt64 = 0
    ) -> Bool {
        guard pid > 1, pid != getpid(), !expectedProcess.isEmpty, expectedPort > 0 else { return false }
        if expectedStartTimeSec > 0 {
            guard let liveStart = processStartTimeSec(pid: pid), liveStart == expectedStartTimeSec else {
                return false
            }
        }
        let live = listListeningPorts()
        let matched = live.contains { item in
            item.pid == pid && item.port == expectedPort && item.process == expectedProcess
        }
        guard matched else { return false }
        return Darwin.kill(pid, SIGTERM) == 0
    }
}

// Single shared non-blocking DispatchSourceTimer zombie reaper (zero blocked GCD threads, EINTR-safe, auto-stops when empty).
final class ZombieReaper {
    static let shared = ZombieReaper()
    private let queue = DispatchQueue(label: "dev.gaecoli.pulsebar.reaper", qos: .background)
    private var pendingPIDs = Set<pid_t>()
    private var timer: DispatchSourceTimer?

    func track(_ pid: pid_t) {
        guard pid > 1 else { return }
        queue.async { [self] in
            pendingPIDs.insert(pid)
            ensureTimerRunning()
        }
    }

    #if PULSEBAR_TESTING
    func pendingCount() -> Int {
        queue.sync { pendingPIDs.count }
    }
    #endif

    private func ensureTimerRunning() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(250))
        t.setEventHandler { [self] in
            var remaining = Set<pid_t>()
            for pid in pendingPIDs {
                var st: Int32 = 0
                let w = Darwin.waitpid(pid, &st, WNOHANG)
                if w == 0 || (w < 0 && errno == EINTR) {
                    remaining.insert(pid)
                }
            }
            pendingPIDs = remaining
            if pendingPIDs.isEmpty {
                timer?.cancel()
                timer = nil
            }
        }
        t.resume()
        timer = t
    }
}
