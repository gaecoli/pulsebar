import Foundation
import Darwin

// MARK: - Zero-Subprocess Hygiene, Mole-Inspired Preview/Whitelist & Post-Upgrade Cleanup
// Pure Foundation + Darwin (~0.1ms, zero extra RSS, zero timers).
// Single source of truth shared by app startup/upgrade, `doctor`, `clean`, and `scripts/install.sh`.

enum PulseBarHygiene {
    enum Scope: String {
        case `self` = "self"             // PulseBar's own stale caches, legacy dirs/agents & pulsebar brew cache
        case system = "system"         // Conservative extras: old crash logs (>14d) & old brew downloads (>7d)
        case installers = "installers" // ~/Downloads/*.{dmg,pkg,iso} — review-only; Trash on explicit --installers
    }

    struct Item {
        let path: String
        let kind: String
        let scope: Scope
        let bytes: Int64
    }

    struct ScanResult {
        let items: [Item]
        let skippedByWhitelist: [String]
        let whitelistError: String?
    }

    struct CleanupReport {
        let dryRun: Bool
        let removedCount: Int
        let trashedCount: Int
        let ejectedCount: Int
        let reclaimedBytes: Int64
        let skippedByWhitelist: [String]
        let skippedMounted: [String]
        let whitelistError: String?
        let details: [String]
    }

    struct MountedImage {
        let imagePath: String
        let device: String
        let mountPoints: [String]
    }

    struct AnalyzeCategory {
        let id: String
        let label: String
        let detail: String
        let itemCount: Int
        let bytes: Int64
        let cleanableByDefault: Bool // false = review-only (installers, dev caches, Trash)
        let openPath: String?
        let truncated: Bool
    }

    struct AnalyzeReport {
        let categories: [AnalyzeCategory]
        let safeCleanBytes: Int64
        let installerBytes: Int64
        let reviewOnlyBytes: Int64
        let whitelistCount: Int
        let whitelistError: String?
    }

    private static let devCacheCandidates: [(label: String, relPath: String)] = [
        ("Xcode DerivedData", "Library/Developer/Xcode/DerivedData"),
        ("Xcode Archives", "Library/Developer/Xcode/Archives"),
        ("iOS Simulators", "Library/Developer/CoreSimulator/Devices"),
        ("Xcode Caches", "Library/Caches/com.apple.dt.Xcode"),
        ("Docker Data", "Library/Containers/com.docker.docker/Data/vms"),
        ("OrbStack", ".orbstack"),
        ("Homebrew Cache", "Library/Caches/Homebrew"),
        ("npm Cache", ".npm/_cacache"),
        ("pnpm Store", "Library/pnpm/store"),
        ("Bun Cache", ".bun/install/cache"),
        ("pip Cache", "Library/Caches/pip"),
        ("uv Cache", ".cache/uv"),
        ("Poetry Cache", "Library/Caches/pypoetry"),
        ("Yarn Cache", "Library/Caches/Yarn"),
        ("Gradle Cache", ".gradle/caches"),
        ("Maven Repo", ".m2/repository"),
        ("Go Build Cache", "Library/Caches/go-build"),
        ("Cargo Cache", ".cargo/registry/cache")
    ]

    private static let legacyLaunchAgents = [
        "com.peter.muse-monitor.plist",
        "com.peter.muse-exporter.plist",
        "com.peter.pulsebar.plist",
        "dev.gaecoli.pulsebar.plist"
    ]

    private static let obsoleteCacheFiles = [
        "live.json",
        "detail.json",
        "latest-summary.json",
        "pulsebar.sock",
        "exporter.lock"
    ]

    private static let tempArchiveExtensions: Set<String> = ["zip", "dmg", "pkg", "tmp", "part"]
    private static let downloadInstallerExtensions: Set<String> = ["dmg", "pkg", "iso"]
    private static let generalBrewAgeSeconds: TimeInterval = 7 * 86400
    private static let crashLogAgeSeconds: TimeInterval = 14 * 86400

    static func whitelistPath(home: String = NSHomeDirectory()) -> String {
        "\(home)/.config/pulsebar/whitelist"
    }

    // Fail-closed whitelist loader (mirrors Mole's safety rule: stop rather than delete blindly if unreadable).
    static func loadWhitelist(home: String = NSHomeDirectory()) -> (entries: [String], error: String?) {
        let path = whitelistPath(home: home)
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else {
            return ([], nil)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            return ([], "whitelist is not a regular file: \(path)")
        }
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            return ([], "failed to read whitelist: \(path)")
        }
        var entries: [String] = []
        for rawLine in content.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let expanded = trimmed.hasPrefix("~/")
                ? "\(home)/\(trimmed.dropFirst(2))"
                : (trimmed == "~" ? home : trimmed)
            let normalized = (expanded as NSString).standardizingPath
            if !normalized.isEmpty { entries.append(normalized) }
        }
        return (entries, nil)
    }

    static func isPathWhitelisted(_ path: String, entries: [String]) -> Bool {
        guard !entries.isEmpty else { return false }
        let std = (path as NSString).standardizingPath
        for w in entries {
            if std == w || std.hasPrefix(w.hasSuffix("/") ? w : "\(w)/") {
                return true
            }
        }
        return false
    }

    static func inspect(home: String = NSHomeDirectory(), now: TimeInterval = Date().timeIntervalSince1970) -> [Item] {
        scan(home: home, includeSystem: false, includeInstallers: false, now: now).items
    }

    static func scan(
        home: String = NSHomeDirectory(),
        includeSystem: Bool = true,
        includeInstallers: Bool = true,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> ScanResult {
        let (whitelist, wlErr) = loadWhitelist(home: home)
        if let wlErr {
            return ScanResult(items: [], skippedByWhitelist: [], whitelistError: wlErr)
        }

        let fm = FileManager.default
        var items: [Item] = []
        var skipped: [String] = []
        var seen = Set<String>()

        func consider(_ path: String, kind: String, scope: Scope, bytes: Int64) {
            let std = (path as NSString).standardizingPath
            guard seen.insert(std).inserted else { return }
            if isPathWhitelisted(std, entries: whitelist) {
                skipped.append(std)
                return
            }
            items.append(Item(path: std, kind: kind, scope: scope, bytes: max(0, bytes)))
        }

        func addIfExists(_ path: String, kind: String, scope: Scope) {
            var st = stat()
            guard Darwin.lstat(path, &st) == 0 else { return }
            let bytes = (st.st_mode & S_IFMT) == S_IFDIR ? directoryBytesNoFollow(path, fm: fm) : Int64(st.st_size)
            consider(path, kind: kind, scope: scope, bytes: bytes)
        }

        // 1. Legacy bundle cache dirs (URLSession.shared SQLite leftovers)
        addIfExists("\(home)/Library/Caches/dev.gaecoli.pulsebar", kind: "legacy-cache", scope: .self)
        addIfExists("\(home)/Library/HTTPStorages/dev.gaecoli.pulsebar", kind: "legacy-http", scope: .self)

        // 2. Legacy daemon/JSON leftovers inside ~/.cache/pulsebar/
        let cacheDir = "\(home)/.cache/pulsebar"
        for name in obsoleteCacheFiles {
            addIfExists("\(cacheDir)/\(name)", kind: "legacy-ipc", scope: .self)
        }

        // Only clean zero-byte legacy JSON AFTER ledger.pbl is verified to be a non-empty
        // regular file (not symlink/FIFO/directory) that safely decodes as PBL3.
        // Any non-empty legacy file (valid, corrupt, or non-UTF8) is retained conservatively.
        if AITokenLedgerService.isValidMainBinaryLedger(path: "\(cacheDir)/ledger.pbl") {
            // Conservative migration gate: only empty regular state.json/state.json.bak files are
            // safe to clean; non-empty valid/corrupt legacy files are always retained.
            for legacyPath in [
                "\(cacheDir)/state.json",
                "\(cacheDir)/state.json.bak"
            ] where AITokenLedgerService.legacyLedgerFileStatus(path: legacyPath) == .safeToClean {
                addIfExists(legacyPath, kind: "legacy-json", scope: .self)
            }
            // `~/.cache/mac-muse-exporter` is always retained as a whole (never proposed for automatic
            // or one-click cleanup): it may contain non-JSON-only unique data (notes/history/etc.) that
            // cannot be proven discardable by file extension or per-entry inspection, and partial
            // deletion is never attempted.
        }

        // 3. Stale temp files in ~/Library/Caches/PulseBar/ (never touch ai-chrome-profile!)
        let pbCache = "\(home)/Library/Caches/PulseBar"
        if let entries = try? fm.contentsOfDirectory(atPath: pbCache) {
            for name in entries {
                let full = "\(pbCache)/\(name)"
                if name.hasPrefix("isolated-") && name.hasSuffix(".command") {
                    var st = stat()
                    if Darwin.lstat(full, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG {
                        if now - TimeInterval(st.st_mtimespec.tv_sec) >= 60 {
                            consider(full, kind: "stale-script", scope: .self, bytes: Int64(st.st_size))
                        }
                    }
                    continue
                }
                let ext = (name as NSString).pathExtension.lowercased()
                if tempArchiveExtensions.contains(ext) {
                    addIfExists(full, kind: "stale-installer", scope: .self)
                }
            }
        }

        // 4. Legacy LaunchAgents (single-process v2+ uses SMAppService)
        let agentsDir = "\(home)/Library/LaunchAgents"
        for plist in legacyLaunchAgents {
            addIfExists("\(agentsDir)/\(plist)", kind: "legacy-agent", scope: .self)
        }

        // 5. Homebrew cached PulseBar installers (downloads/ and Cask/)
        for sub in ["downloads", "Cask"] {
            let dir = "\(home)/Library/Caches/Homebrew/\(sub)"
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in entries where name.lowercased().contains("pulsebar") {
                addIfExists("\(dir)/\(name)", kind: "brew-pulsebar", scope: .self)
            }
        }

        // 6. Optional conservative system extras (explicit `pulsebar clean` only — never on startup!)
        if includeSystem {
            for sub in ["downloads", "Cask"] {
                let dir = "\(home)/Library/Caches/Homebrew/\(sub)"
                guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for name in entries where !name.lowercased().contains("pulsebar") {
                    let full = "\(dir)/\(name)"
                    var st = stat()
                    guard Darwin.lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                    if now - TimeInterval(st.st_mtimespec.tv_sec) >= generalBrewAgeSeconds {
                        consider(full, kind: "brew-stale", scope: .system, bytes: Int64(st.st_size))
                    }
                }
            }

            let crashDir = "\(home)/Library/Logs/DiagnosticReports"
            if let entries = try? fm.contentsOfDirectory(atPath: crashDir) {
                for name in entries {
                    let full = "\(crashDir)/\(name)"
                    var st = stat()
                    guard Darwin.lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                    if now - TimeInterval(st.st_mtimespec.tv_sec) >= crashLogAgeSeconds {
                        consider(full, kind: "crash-log", scope: .system, bytes: Int64(st.st_size))
                    }
                }
            }
        }

        // 7. Shallow ~/Downloads installer scan (regular non-symlink .dmg/.pkg/.iso only; review-only by default!)
        if includeInstallers {
            let dlDir = "\(home)/Downloads"
            if let entries = try? fm.contentsOfDirectory(atPath: dlDir) {
                for name in entries {
                    let ext = (name as NSString).pathExtension.lowercased()
                    guard downloadInstallerExtensions.contains(ext) else { continue }
                    let full = "\(dlDir)/\(name)"
                    var st = stat()
                    guard Darwin.lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                    consider(full, kind: "download-installer", scope: .installers, bytes: Int64(st.st_size))
                }
            }
        }

        return ScanResult(items: items, skippedByWhitelist: skipped, whitelistError: nil)
    }

    @discardableResult
    static func cleanup(
        home: String = NSHomeDirectory(),
        includeSystem: Bool = false,
        includeInstallers: Bool = false,
        dryRun: Bool = false,
        permanentInstallers: Bool = false,
        mountedImages: Set<String>? = nil,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> CleanupReport {
        let result = scan(home: home, includeSystem: includeSystem, includeInstallers: includeInstallers, now: now)
        if let err = result.whitelistError {
            return CleanupReport(
                dryRun: dryRun,
                removedCount: 0,
                trashedCount: 0,
                ejectedCount: 0,
                reclaimedBytes: 0,
                skippedByWhitelist: [],
                skippedMounted: [],
                whitelistError: err,
                details: []
            )
        }

        let fm = FileManager.default
        let mountedMap: [String: MountedImage] = (includeInstallers && !dryRun && mountedImages == nil)
            ? detectMountedDMGs()
            : [:]
        let forcedMounted: Set<String> = mountedImages ?? []

        var removed = 0
        var trashed = 0
        var ejected = 0
        var reclaimed: Int64 = 0
        var skippedMounted: [String] = []
        var details: [String] = []
        details.reserveCapacity(result.items.count)

        for item in result.items {
            var didEject = false
            if item.scope == .installers && !dryRun {
                if forcedMounted.contains(item.path) {
                    skippedMounted.append(item.path)
                    details.append("skip(mounted): \((item.path as NSString).lastPathComponent)")
                    continue
                }
                if let img = mountedMap[item.path] {
                    if ejectMountedDMG(img) {
                        ejected += 1
                        didEject = true
                    } else {
                        skippedMounted.append(item.path)
                        let mp = img.mountPoints.first ?? img.device
                        details.append("skip(busy-mounted): \((item.path as NSString).lastPathComponent) (\(mp))")
                        continue
                    }
                }
            }

            if dryRun {
                let verb = (item.scope == .installers && !permanentInstallers) ? "would-trash" : "would-remove"
                details.append("\(verb) [\(item.kind)]: \((item.path as NSString).lastPathComponent) (\(fmtBytes(item.bytes)))")
                removed += 1
                reclaimed += item.bytes
                continue
            }

            do {
                if item.scope == .installers && !permanentInstallers {
                    try fm.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                    trashed += 1
                    removed += 1
                    reclaimed += item.bytes
                    let prefix = didEject ? "ejected+trashed" : "trashed"
                    details.append("\(prefix) [\(item.kind)]: \((item.path as NSString).lastPathComponent) (\(fmtBytes(item.bytes)))")
                } else {
                    try fm.removeItem(atPath: item.path)
                    removed += 1
                    reclaimed += item.bytes
                    let prefix = didEject ? "ejected+removed" : "removed"
                    details.append("\(prefix) [\(item.kind)]: \((item.path as NSString).lastPathComponent) (\(fmtBytes(item.bytes)))")
                }
            } catch {
                continue
            }
        }

        return CleanupReport(
            dryRun: dryRun,
            removedCount: removed,
            trashedCount: trashed,
            ejectedCount: ejected,
            reclaimedBytes: reclaimed,
            skippedByWhitelist: result.skippedByWhitelist,
            skippedMounted: skippedMounted,
            whitelistError: nil,
            details: details
        )
    }

    // Read-only disk waste analyzer (0 subprocesses, never follows symlinks, never deletes).
    static func analyze(
        home: String = NSHomeDirectory(),
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> AnalyzeReport {
        let isRealHome = (home as NSString).standardizingPath == (NSHomeDirectory() as NSString).standardizingPath
        let hasFDA = !isRealHome || PulseBarDiskAnalyzer.hasFullDiskAccess(home: home)
        // Avoid unsolicited ~/Downloads TCC popup during automatic analysis when Full Disk Access is not yet granted.
        let scanRes = scan(home: home, includeSystem: true, includeInstallers: hasFDA, now: now)
        if let err = scanRes.whitelistError {
            return AnalyzeReport(categories: [], safeCleanBytes: 0, installerBytes: 0, reviewOnlyBytes: 0, whitelistCount: 0, whitelistError: err)
        }

        let fm = FileManager.default
        var categories: [AnalyzeCategory] = []

        func bucket(_ id: String, _ label: String, _ detail: String, cleanable: Bool, openPath: String? = nil, filter: (Item) -> Bool) -> Int64 {
            let matched = scanRes.items.filter(filter)
            guard !matched.isEmpty else { return 0 }
            let total = matched.reduce(Int64(0)) { $0 + $1.bytes }
            categories.append(AnalyzeCategory(id: id, label: label, detail: detail, itemCount: matched.count, bytes: total, cleanableByDefault: cleanable, openPath: openPath, truncated: false))
            return total
        }

        let selfBytes = bucket("self", "PulseBar 旧残留", "旧缓存 / 迁移遗留 / 旧启动代理", cleanable: true, openPath: "\(home)/.cache/pulsebar") { $0.scope == .self }
        let brewBytes = bucket("brew-stale", "Homebrew 超期缓存", "超过 7 天的下载包与 bottle", cleanable: true, openPath: "\(home)/Library/Caches/Homebrew/downloads") { $0.kind == "brew-stale" }
        let logBytes = bucket("crash-log", "超期崩溃日志", "超过 14 天的系统诊断日志", cleanable: true, openPath: "\(home)/Library/Logs/DiagnosticReports") { $0.kind == "crash-log" }
        let installerBytes = bucket("installers", "下载目录安装包", "自动推出闲置 DMG 后移入废纸篓（使用中会跳过）", cleanable: false, openPath: "\(home)/Downloads") { $0.scope == .installers }

        var reviewBytes: Int64 = 0
        for (label, rel) in devCacheCandidates {
            // Avoid macOS 14+ "access data from other apps" TCC prompt on Library/Containers when FDA is off
            if !hasFDA && rel.hasPrefix("Library/Containers/") { continue }
            let full = "\(home)/\(rel)"
            var st = stat()
            guard Darwin.lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }
            let (bytes, trunc) = directoryBytesBounded(full, fm: fm)
            guard bytes >= 1024 * 1024 else { continue } // Hide tiny <1MB noise
            reviewBytes += bytes
            categories.append(AnalyzeCategory(id: "dev:\(rel)", label: label, detail: "开发缓存 · 点击在 Finder 中打开", itemCount: 1, bytes: bytes, cleanableByDefault: false, openPath: full, truncated: trunc))
        }

        if hasFDA {
            let trashPath = "\(home)/.Trash"
            var trashSt = stat()
            if Darwin.lstat(trashPath, &trashSt) == 0, (trashSt.st_mode & S_IFMT) == S_IFDIR {
                let (trashBytes, trunc) = directoryBytesBounded(trashPath, fm: fm)
                if trashBytes >= 1024 * 1024 {
                    reviewBytes += trashBytes
                    categories.append(AnalyzeCategory(id: "trash", label: "废纸篓", detail: "如需释放请手动清空 · 点击打开", itemCount: 1, bytes: trashBytes, cleanableByDefault: false, openPath: trashPath, truncated: trunc))
                }
            }
        }

        categories.sort {
            if $0.cleanableByDefault != $1.cleanableByDefault { return $0.cleanableByDefault }
            return $0.bytes > $1.bytes
        }

        return AnalyzeReport(
            categories: categories,
            safeCleanBytes: selfBytes + brewBytes + logBytes,
            installerBytes: installerBytes,
            reviewOnlyBytes: reviewBytes,
            whitelistCount: scanRes.skippedByWhitelist.count,
            whitelistError: nil
        )
    }

    static func fmtBytes(_ bytes: Int64) -> String {
        let tb: Int64 = 1024 * 1024 * 1024 * 1024
        let gb: Int64 = 1024 * 1024 * 1024
        let mb: Int64 = 1024 * 1024
        if bytes >= 1000 * gb {
            return String(format: "%.2f TB", Double(bytes) / Double(tb))
        }
        if bytes >= 1000 * mb {
            return String(format: "%.2f GB", Double(bytes) / Double(gb))
        }
        if bytes >= 1000 * 1024 {
            return String(format: "%.1f MB", Double(bytes) / Double(mb))
        }
        if bytes >= 1000 {
            return String(format: "%.1f KB", Double(bytes) / 1024.0)
        }
        return "\(bytes) B"
    }

    static func detectMountedDMGs() -> [String: MountedImage] {
        let (code, text) = PulseBarSystemOps.runProcess(path: "/usr/bin/hdiutil", args: ["info"], mergeStderr: false)
        guard code == 0, !text.isEmpty else { return [:] }
        var result: [String: MountedImage] = [:]
        var curPath: String?
        var curDevice: String?
        var curMounts: [String] = []

        func flush() {
            if let path = curPath, let dev = curDevice {
                result[path] = MountedImage(imagePath: path, device: dev, mountPoints: curMounts)
            }
            curPath = nil
            curDevice = nil
            curMounts = []
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.hasPrefix("====") {
                flush()
                continue
            }
            if line.hasPrefix("image-path") {
                if let colon = line.firstIndex(of: ":") {
                    let p = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !p.isEmpty { curPath = (p as NSString).standardizingPath }
                }
            } else if line.hasPrefix("/dev/disk") {
                let cols = line.split(separator: "\t", omittingEmptySubsequences: true)
                if let first = cols.first {
                    let dev = first.trimmingCharacters(in: .whitespaces)
                    if curDevice == nil { curDevice = dev }
                }
                for col in cols.dropFirst() {
                    let trimmed = col.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("/Volumes/") {
                        curMounts.append(trimmed)
                    }
                }
            }
        }
        flush()
        return result
    }

    // Safely eject a mounted DMG without -force: macOS automatically refuses if any app/file on the volume is busy.
    private static func ejectMountedDMG(_ img: MountedImage) -> Bool {
        let (code, _) = PulseBarSystemOps.runProcess(
            path: "/usr/sbin/diskutil",
            args: ["eject", img.device],
            mergeStderr: true
        )
        return code == 0
    }

    static func directoryBytesBounded(
        _ root: String,
        fm: FileManager = .default,
        maxEntries: Int = 25_000,
        maxSeconds: TimeInterval = 0.12
    ) -> (bytes: Int64, truncated: Bool) {
        var total: Int64 = 0
        var visited = 0
        let deadlineNs = DispatchTime.now().uptimeNanoseconds + UInt64(maxSeconds * 1_000_000_000)
        var stack: [String] = [root]
        while let dir = stack.popLast() {
            if visited >= maxEntries || DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                return (total, true)
            }
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in entries {
                visited += 1
                if visited > maxEntries {
                    return (total, true)
                }
                if (visited & 0xFF) == 0 && DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                    return (total, true)
                }
                let full = "\(dir)/\(name)"
                var st = stat()
                guard Darwin.lstat(full, &st) == 0 else { continue }
                let ftype = st.st_mode & S_IFMT
                if ftype == S_IFDIR {
                    stack.append(full)
                } else if ftype == S_IFREG {
                    total += Int64(st.st_size)
                }
            }
        }
        return (total, false)
    }

    private static func directoryBytesNoFollow(_ root: String, fm: FileManager) -> Int64 {
        directoryBytesBounded(root, fm: fm, maxEntries: 25_000, maxSeconds: 0.12).bytes
    }
}
