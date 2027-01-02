import Foundation
import Darwin

// MARK: - Mole-Inspired Smart App Uninstaller (Pure Foundation + Darwin, Trash-First, Strict Bundle-ID Match)
// Zero background memory or timers; scans strictly on demand when the user opens Maintenance -> 卸载 or runs CLI.

enum PulseBarUninstaller {
    struct LeftoverItem: Identifiable, Hashable {
        let id: String      // standardized path
        let path: String
        let kind: String    // "支持文件", "缓存", "偏好设置", "容器", "日志", "启动项", "状态"
        let bytes: Int64
    }

    struct InstalledApp: Identifiable, Hashable {
        let id: String      // application path
        let name: String
        let bundleID: String
        let version: String
        let appPath: String
        let appBytes: Int64
        let appTruncated: Bool
        let leftovers: [LeftoverItem]
        let isRunning: Bool
        let isRemovable: Bool

        var leftoverBytes: Int64 {
            leftovers.reduce(Int64(0)) { $0 + $1.bytes }
        }
        var totalBytes: Int64 {
            appBytes + leftoverBytes
        }
    }

    struct UninstallReport {
        let dryRun: Bool
        let ok: Bool
        let appName: String
        let trashedCount: Int
        let reclaimedBytes: Int64
        let failedPaths: [String]
        let skippedByWhitelist: [String]
        let whitelistError: String?
        let message: String
    }

    private static let selfBundleID = "dev.gaecoli.pulsebar"

    private static func validBundleID(_ id: String) -> Bool {
        guard !id.isEmpty, !id.hasPrefix("com.apple."), id != selfBundleID else { return false }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.")
        return id.unicodeScalars.allSatisfy { allowed.contains($0) }
            && !id.split(separator: ".", omittingEmptySubsequences: false).contains(where: { $0.isEmpty })
    }

    static func listInstalledApps(
        home: String = NSHomeDirectory(),
        appDirs: [String]? = nil,
        runningBundleIDs: Set<String> = []
    ) -> [InstalledApp] {
        let fm = FileManager.default
        let dirs = appDirs ?? ["/Applications", "\(home)/Applications"]

        var candidates: [(entry: String, appPath: String)] = []
        func findApps(in dir: String, depth: Int) {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for entry in entries where !entry.hasPrefix(".") {
                let path = (dir as NSString).appendingPathComponent(entry)
                guard isRealDirectory(path) else { continue }
                if entry.hasSuffix(".app") {
                    candidates.append((entry, path))
                } else if depth < 2 && isAppContainerDirectory(path) {
                    findApps(in: path, depth: depth + 1)
                }
            }
        }
        for dir in dirs {
            guard isRealDirectory(dir) else { continue }
            findApps(in: (dir as NSString).standardizingPath, depth: 0)
        }

        // Scan each app + its leftovers in parallel across cores (3-4x faster!)
        let candCount = candidates.count
        let slotResults = UnsafeMutablePointer<InstalledApp?>.allocate(capacity: candCount)
        slotResults.initialize(repeating: nil, count: candCount)
        defer {
            slotResults.deinitialize(count: candCount)
            slotResults.deallocate()
        }
        DispatchQueue.concurrentPerform(iterations: candCount) { idx in
            let item = candidates[idx]
            let appPath = item.appPath
            let entry = item.entry
            let localFM = FileManager.default
            autoreleasepool {
                var st = stat()
                guard Darwin.lstat(appPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return }

                let plistPath = "\(appPath)/Contents/Info.plist"
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
                      let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                      let bundleID = dict["CFBundleIdentifier"] as? String,
                      validBundleID(bundleID) else { return }

                let rawName = (dict["CFBundleDisplayName"] as? String)
                    ?? (dict["CFBundleName"] as? String)
                    ?? String(entry.dropLast(4))
                let displayName = resolveLocalizedAppName(appPath: appPath, fallback: rawName, fm: localFM)
                let version = (dict["CFBundleShortVersionString"] as? String)
                    ?? (dict["CFBundleVersion"] as? String)
                    ?? ""

                let (appBytes, truncated) = PulseBarHygiene.directoryBytesBounded(
                    appPath, fm: localFM, maxEntries: 15_000, maxSeconds: 0.08
                )
                let leftovers = scanLeftovers(bundleID: bundleID, home: home)
                let removable = localFM.isDeletableFile(atPath: appPath)
                    || appPath.hasPrefix("/Applications/")
                    || appPath.hasPrefix("\(home)/Applications/")

                slotResults[idx] = InstalledApp(
                    id: appPath,
                    name: displayName,
                    bundleID: bundleID,
                    version: version,
                    appPath: appPath,
                    appBytes: appBytes,
                    appTruncated: truncated,
                    leftovers: leftovers,
                    isRunning: runningBundleIDs.contains(bundleID),
                    isRemovable: removable
                )
            }
        }

        var seen = Set<String>()
        var results: [InstalledApp] = []
        results.reserveCapacity(candCount)
        for i in 0..<candCount {
            if let app = slotResults[i], seen.insert(app.appPath).inserted {
                results.append(app)
            }
        }

        results.sort {
            if $0.totalBytes != $1.totalBytes { return $0.totalBytes > $1.totalBytes }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return results
    }

    private static func resolveLocalizedAppName(appPath: String, fallback: String, fm: FileManager) -> String {
        for lproj in ["zh-Hans.lproj", "zh_CN.lproj"] {
            let stringsPath = "\(appPath)/Contents/Resources/\(lproj)/InfoPlist.strings"
            if let dict = NSDictionary(contentsOfFile: stringsPath) as? [String: Any] {
                if let name = (dict["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    return name
                }
                if let name = (dict["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    return name
                }
            }
        }
        let sysName = fm.displayName(atPath: appPath)
        let stripped = sysName.hasSuffix(".app") ? String(sysName.dropLast(4)) : sysName
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func isRealDirectory(_ path: String) -> Bool {
        var st = stat()
        return Darwin.lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func isAppContainerDirectory(_ path: String) -> Bool {
        if (path as NSString).pathExtension.lowercased() == "localized" { return true }
        do {
            let values = try URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.isPackageKey])
            return values.isPackage == false
        } catch {
            return false
        }
    }

    private static func validAppPath(_ app: InstalledApp, home: String) -> Bool {
        let path = (app.appPath as NSString).standardizingPath
        let parent = (path as NSString).deletingLastPathComponent
        let userApps = ((home as NSString).standardizingPath as NSString).appendingPathComponent("Applications")
        let roots = ["/Applications", userApps]
        guard let root = roots.first(where: { parent == $0 || parent.hasPrefix($0 + "/") }),
              isRealDirectory(root) else { return false }
        let relativeParent = parent == root ? "" : String(parent.dropFirst(root.count + 1))
        let components = relativeParent.split(separator: "/")
        guard components.count <= 2 else { return false }
        var ancestor = root
        for component in components {
            ancestor = (ancestor as NSString).appendingPathComponent(String(component))
            guard isRealDirectory(ancestor), isAppContainerDirectory(ancestor) else { return false }
        }
        guard validBundleID(app.bundleID), path == app.appPath,
              path != "/Applications/PulseBar.app",
              path.hasSuffix(".app"), isRealDirectory(path) else { return false }
        guard isRealDirectory("\(path)/Contents") else { return false }
        let plist = "\(path)/Contents/Info.plist"
        var plistStat = stat()
        guard Darwin.lstat(plist, &plistStat) == 0, (plistStat.st_mode & S_IFMT) == S_IFREG else { return false }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: plist)),
              let info = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else { return false }
        return (info["CFBundleIdentifier"] as? String) == app.bundleID
    }

    private static func permittedLeftovers(bundleID: String, home: String) -> [(path: String, kind: String)] {
        let library = ((home as NSString).standardizingPath as NSString).appendingPathComponent("Library")
        return [
            ("\(library)/Application Support/\(bundleID)", "支持文件"),
            ("\(library)/Caches/\(bundleID)", "缓存"),
            ("\(library)/HTTPStorages/\(bundleID)", "网络缓存"),
            ("\(library)/Preferences/\(bundleID).plist", "偏好设置"),
            ("\(library)/Saved Application State/\(bundleID).savedState", "窗口状态"),
            ("\(library)/Containers/\(bundleID)", "沙盒容器"),
            ("\(library)/Logs/\(bundleID)", "日志"),
            ("\(library)/LaunchAgents/\(bundleID).plist", "启动项")
        ]
    }

    private static func validLeftover(_ path: String, allowed: Set<String>, home: String) -> Bool {
        let std = (path as NSString).standardizingPath
        let library = ((home as NSString).standardizingPath as NSString).appendingPathComponent("Library")
        guard path == std, allowed.contains(std), isRealDirectory(library),
              isRealDirectory((std as NSString).deletingLastPathComponent) else { return false }
        var st = stat()
        guard Darwin.lstat(std, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG || (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func protectedByWhitelist(_ path: String, entries: [String]) -> Bool {
        PulseBarHygiene.isPathWhitelisted(path, entries: entries)
            || entries.contains { $0.hasPrefix(path + "/") }
    }

    // Exact bundle-ID candidates are suggestions, not proof of data ownership.
    static func scanLeftovers(bundleID: String, home: String = NSHomeDirectory()) -> [LeftoverItem] {
        guard validBundleID(bundleID) else { return [] }
        let fm = FileManager.default
        var found: [LeftoverItem] = []
        let candidates = permittedLeftovers(bundleID: bundleID, home: home)
        let allowed = Set(candidates.map(\.path))
        let isRealHome = (home as NSString).standardizingPath == (NSHomeDirectory() as NSString).standardizingPath
        let canScanContainers = !isRealHome || PulseBarDiskAnalyzer.hasFullDiskAccess(home: home)
        for (std, kind) in candidates {
            if kind == "沙盒容器" && !canScanContainers { continue }
            guard validLeftover(std, allowed: allowed, home: home) else { continue }
            var st = stat()
            guard Darwin.lstat(std, &st) == 0 else { continue }
            let ftype = st.st_mode & S_IFMT
            let bytes: Int64
            if ftype == S_IFDIR {
                bytes = PulseBarHygiene.directoryBytesBounded(std, fm: fm, maxEntries: 10_000, maxSeconds: 0.05).bytes
            } else {
                bytes = Int64(st.st_size)
            }
            found.append(LeftoverItem(id: std, path: std, kind: kind, bytes: max(0, bytes)))
        }
        found.sort { $0.bytes > $1.bytes }
        return found
    }

    enum PrivilegedMoveResult: Equatable {
        case succeeded
        case userCancelled
        case failed(String)
    }

    static func isPermissionError(_ error: Error) -> Bool {
        var cur: NSError? = error as NSError
        for _ in 0..<4 {
            guard let err = cur else { break }
            if err.domain == NSCocoaErrorDomain && (
                err.code == NSFileWriteNoPermissionError ||
                err.code == NSFileReadNoPermissionError
            ) {
                return true
            }
            if err.domain == NSPOSIXErrorDomain && (
                err.code == Int(EACCES) ||
                err.code == Int(EPERM)
            ) {
                return true
            }
            cur = err.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    // Native macOS SecurityAgent admin-authorized Trash move (reversible via ~/.Trash, zero shell interpolation).
    static func trashWithAdminPrivileges(paths: [String], home: String = NSHomeDirectory()) -> PrivilegedMoveResult {
        guard !paths.isEmpty else { return .succeeded }
        let stdHome = (home as NSString).standardizingPath
        let trashDir = (stdHome as NSString).appendingPathComponent(".Trash")
        let owner = "\(getuid()):\(getgid())"
        let promptText = L(
            "PulseBar 需要管理员权限以将受保护的应用移入废纸篓：",
            "PulseBar needs administrator privileges to move protected app(s) to Trash:"
        )

        // All paths are passed strictly via argv + AppleScript `quoted form of` -> `/bin/sh -c ... _ "$@"` (zero injection).
        let script = """
        on run argv
            set promptText to item 1 of argv
            set trashDir to item 2 of argv
            set ownerSpec to item 3 of argv
            set shBody to "trash=\\"$1\\"; owner=\\"$2\\"; shift 2; /bin/mkdir -p \\"$trash\\" && /usr/sbin/chown \\"$owner\\" \\"$trash\\" 2>/dev/null || true; n=0; for src in \\"$@\\"; do n=$((n+1)); [ ! -L \\"$src\\" ] || exit 21; base=$(/usr/bin/basename \\"$src\\"); dst=\\"$trash/$base\\"; if [ -e \\"$dst\\" ] || [ -L \\"$dst\\" ]; then dst=\\"$trash/$base $(/bin/date +%H%M%S)-$$-$n\\"; fi; /bin/mv -n \\"$src\\" \\"$dst\\" || exit 22; /usr/sbin/chown \\"$owner\\" \\"$dst\\" 2>/dev/null || true; done"
            set cmd to "/bin/sh -c " & quoted form of shBody & " _ " & quoted form of trashDir & " " & quoted form of ownerSpec
            repeat with i from 4 to (count of argv)
                set cmd to cmd & " " & quoted form of (item i of argv)
            end repeat
            do shell script cmd with administrator privileges with prompt promptText
        end run
        """

        let args = ["-e", script, "--", promptText, trashDir, owner] + paths
        let (code, output) = PulseBarSystemOps.runProcess(path: "/usr/bin/osascript", args: args, mergeStderr: true)
        if code == 0 {
            return .succeeded
        }
        let low = output.lowercased()
        if low.contains("-128") || low.contains("user canceled") || low.contains("用户已取消") {
            return .userCancelled
        }
        return .failed(output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // Trash-first uninstaller (reversible via macOS Trash, native admin prompt fallback for root-owned apps).
    static func uninstall(
        app: InstalledApp,
        includeLeftovers: Bool = true,
        dryRun: Bool = false,
        home: String = NSHomeDirectory()
    ) -> UninstallReport {
        performUninstall(
            app: app,
            includeLeftovers: includeLeftovers,
            dryRun: dryRun,
            home: home,
            move: { path in
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            },
            privilegedMove: { paths in
                trashWithAdminPrivileges(paths: paths, home: home)
            }
        )
    }

    #if PULSEBAR_TESTING
    static func uninstallForTesting(
        app: InstalledApp,
        includeLeftovers: Bool,
        home: String,
        move: (String) throws -> Void,
        privilegedMove: (([String]) -> PrivilegedMoveResult)? = nil
    ) -> UninstallReport {
        performUninstall(
            app: app,
            includeLeftovers: includeLeftovers,
            dryRun: false,
            home: home,
            move: move,
            privilegedMove: privilegedMove
        )
    }

    static func uninstallBatchForTesting(
        apps: [InstalledApp],
        includeLeftovers: Bool,
        home: String,
        move: (String) throws -> Void,
        privilegedMove: ([String]) -> PrivilegedMoveResult
    ) -> (okCount: Int, reclaimedBytes: Int64, message: String) {
        performUninstallBatch(
            apps: apps,
            includeLeftovers: includeLeftovers,
            home: home,
            move: move,
            privilegedMove: privilegedMove
        )
    }
    #endif

    private struct PreparedTarget {
        let path: String
        let bytes: Int64
        let isApp: Bool
        let isLaunchAgent: Bool
    }

    private struct PreparedAppPlan {
        let app: InstalledApp
        let allowed: Set<String>
        let activeTargets: [PreparedTarget]
        let skippedWL: [String]
        let earlyFailure: UninstallReport?
    }

    private static func preparePlan(
        app: InstalledApp,
        includeLeftovers: Bool,
        dryRun: Bool,
        home: String
    ) -> PreparedAppPlan {
        guard validAppPath(app, home: home) else {
            return PreparedAppPlan(
                app: app, allowed: [], activeTargets: [], skippedWL: [],
                earlyFailure: UninstallReport(dryRun: dryRun, ok: false, appName: app.name, trashedCount: 0, reclaimedBytes: 0, failedPaths: [app.appPath], skippedByWhitelist: [], whitelistError: nil, message: "应用路径或标识无效、受保护或已变化，已中止卸载")
            )
        }

        let (whitelist, wlErr) = PulseBarHygiene.loadWhitelist(home: home)
        if let wlErr {
            return PreparedAppPlan(
                app: app, allowed: [], activeTargets: [], skippedWL: [],
                earlyFailure: UninstallReport(dryRun: dryRun, ok: false, appName: app.name, trashedCount: 0, reclaimedBytes: 0, failedPaths: [], skippedByWhitelist: [], whitelistError: wlErr, message: "卸载中止：\(wlErr)")
            )
        }

        if protectedByWhitelist(app.appPath, entries: whitelist) {
            return PreparedAppPlan(
                app: app, allowed: [], activeTargets: [], skippedWL: [app.appPath],
                earlyFailure: UninstallReport(dryRun: dryRun, ok: false, appName: app.name, trashedCount: 0, reclaimedBytes: 0, failedPaths: [], skippedByWhitelist: [app.appPath], whitelistError: nil, message: "应用受白名单保护，未卸载")
            )
        }

        let allowedEntries = permittedLeftovers(bundleID: app.bundleID, home: home)
        let allowed = Set(allowedEntries.map(\.path))
        var targets: [PreparedTarget] = [PreparedTarget(path: app.appPath, bytes: app.appBytes, isApp: true, isLaunchAgent: false)]
        if includeLeftovers {
            for lf in app.leftovers {
                guard validLeftover(lf.path, allowed: allowed, home: home) else {
                    return PreparedAppPlan(
                        app: app, allowed: allowed, activeTargets: [], skippedWL: [],
                        earlyFailure: UninstallReport(dryRun: dryRun, ok: false, appName: app.name, trashedCount: 0, reclaimedBytes: 0, failedPaths: [lf.path], skippedByWhitelist: [], whitelistError: nil, message: "关联文件已变化或路径无效，请重新扫描")
                    )
                }
                let isLaunchAgent = allowedEntries.contains { $0.path == lf.path && $0.kind == "启动项" }
                targets.append(PreparedTarget(path: lf.path, bytes: lf.bytes, isApp: false, isLaunchAgent: isLaunchAgent))
            }
        }

        var skippedWL: [String] = []
        var activeTargets: [PreparedTarget] = []
        for t in targets {
            let std = (t.path as NSString).standardizingPath
            if protectedByWhitelist(std, entries: whitelist) {
                skippedWL.append(std)
            } else {
                activeTargets.append(PreparedTarget(path: std, bytes: t.bytes, isApp: t.isApp, isLaunchAgent: t.isLaunchAgent))
            }
        }
        return PreparedAppPlan(app: app, allowed: allowed, activeTargets: activeTargets, skippedWL: skippedWL, earlyFailure: nil)
    }

    private static func bootoutLaunchAgentIfLoaded(path: String, uid: uid_t) -> Bool {
        let label = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let domain = "gui/\(uid)/\(label)"
        let (loaded, _) = PulseBarSystemOps.runProcess(path: "/bin/launchctl", args: ["print", domain], mergeStderr: true)
        if loaded == 0 {
            let (code, _) = PulseBarSystemOps.runProcess(path: "/bin/launchctl", args: ["bootout", domain], mergeStderr: true)
            return code == 0
        }
        return true
    }

    private static func performUninstall(
        app: InstalledApp,
        includeLeftovers: Bool,
        dryRun: Bool,
        home: String,
        move: (String) throws -> Void,
        privilegedMove: (([String]) -> PrivilegedMoveResult)?
    ) -> UninstallReport {
        let plan = preparePlan(app: app, includeLeftovers: includeLeftovers, dryRun: dryRun, home: home)
        if let early = plan.earlyFailure { return early }

        if dryRun {
            let bytes = plan.activeTargets.reduce(Int64(0)) { $0 + $1.bytes }
            return UninstallReport(
                dryRun: true,
                ok: true,
                appName: app.name,
                trashedCount: plan.activeTargets.count,
                reclaimedBytes: bytes,
                failedPaths: [],
                skippedByWhitelist: plan.skippedWL,
                whitelistError: nil,
                message: "预览：将移入废纸篓 \(plan.activeTargets.count) 项（\(PulseBarHygiene.fmtBytes(bytes))）"
            )
        }

        let uid = getuid()
        var trashed = 0
        var reclaimed: Int64 = 0
        var failed: [String] = []
        var permBlockedLeftovers: [PreparedTarget] = []
        var cancelledByUser = false

        for t in plan.activeTargets {
            if t.isApp ? !validAppPath(app, home: home) : !validLeftover(t.path, allowed: plan.allowed, home: home) {
                failed.append(t.path)
                if t.isApp { break }
                continue
            }
            do {
                try move(t.path)
                trashed += 1
                reclaimed += t.bytes
                if t.isLaunchAgent && !bootoutLaunchAgentIfLoaded(path: t.path, uid: uid) {
                    failed.append(t.path)
                }
            } catch {
                if isPermissionError(error), let priv = privilegedMove {
                    if t.isApp {
                        // Escalate the app bundle immediately via native macOS admin dialog before touching leftovers
                        guard validAppPath(app, home: home) else {
                            failed.append(t.path)
                            break
                        }
                        switch priv([t.path]) {
                        case .succeeded:
                            trashed += 1
                            reclaimed += t.bytes
                        case .userCancelled:
                            cancelledByUser = true
                            failed.append(t.path)
                            break
                        case .failed:
                            failed.append(t.path)
                            break
                        }
                        if !failed.isEmpty { break }
                    } else {
                        permBlockedLeftovers.append(t)
                    }
                } else {
                    failed.append(t.path)
                    if t.isApp { break }
                }
            }
        }

        // Batch any permission-blocked leftovers into a single admin prompt
        if !permBlockedLeftovers.isEmpty, let priv = privilegedMove {
            let validBlocked = permBlockedLeftovers.filter { validLeftover($0.path, allowed: plan.allowed, home: home) }
            if !validBlocked.isEmpty {
                switch priv(validBlocked.map(\.path)) {
                case .succeeded:
                    for t in validBlocked {
                        trashed += 1
                        reclaimed += t.bytes
                        if t.isLaunchAgent && !bootoutLaunchAgentIfLoaded(path: t.path, uid: uid) {
                            failed.append(t.path)
                        }
                    }
                case .userCancelled:
                    cancelledByUser = true
                    failed.append(contentsOf: validBlocked.map(\.path))
                case .failed:
                    failed.append(contentsOf: validBlocked.map(\.path))
                }
            }
            let invalidBlocked = permBlockedLeftovers.filter { !validLeftover($0.path, allowed: plan.allowed, home: home) }
            failed.append(contentsOf: invalidBlocked.map(\.path))
        }

        let ok = failed.isEmpty && plan.skippedWL.isEmpty
        let msg: String
        if ok {
            msg = "已将 \(app.name) 及 \(max(0, trashed - 1)) 项关联文件移入废纸篓（\(PulseBarHygiene.fmtBytes(reclaimed))，清空后释放空间）"
        } else if cancelledByUser && trashed == 0 {
            msg = "已取消管理员授权，未卸载 \(app.name)"
        } else if failed.isEmpty && !plan.skippedWL.isEmpty {
            msg = "应用已移入废纸篓，\(plan.skippedWL.count) 项关联文件受白名单保护并已保留"
        } else if trashed > 0 {
            msg = "部分移入废纸篓（\(trashed) 项），\(failed.count) 项处理失败或未授权"
        } else {
            msg = "无法移除 \(app.name)（可能受系统 SIP 保护或被占用）"
        }
        return UninstallReport(
            dryRun: false,
            ok: ok,
            appName: app.name,
            trashedCount: trashed,
            reclaimedBytes: reclaimed,
            failedPaths: failed,
            skippedByWhitelist: plan.skippedWL,
            whitelistError: nil,
            message: msg
        )
    }

    static func uninstallBatch(
        apps: [InstalledApp],
        includeLeftovers: Bool = true,
        home: String = NSHomeDirectory()
    ) -> (okCount: Int, reclaimedBytes: Int64, message: String) {
        performUninstallBatch(
            apps: apps,
            includeLeftovers: includeLeftovers,
            home: home,
            move: { path in
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            },
            privilegedMove: { paths in
                trashWithAdminPrivileges(paths: paths, home: home)
            }
        )
    }

    // Batch uninstall: tries standard Trash first, then escalates ALL permission-blocked apps in ONE single admin prompt!
    private static func performUninstallBatch(
        apps: [InstalledApp],
        includeLeftovers: Bool,
        home: String,
        move: (String) throws -> Void,
        privilegedMove: ([String]) -> PrivilegedMoveResult
    ) -> (okCount: Int, reclaimedBytes: Int64, message: String) {
        if apps.count <= 1 {
            guard let firstApp = apps.first else { return (0, 0, "") }
            let report = withoutActuallyEscaping(privilegedMove) { escapingPriv in
                performUninstall(app: firstApp, includeLeftovers: includeLeftovers, dryRun: false, home: home, move: move, privilegedMove: escapingPriv)
            }
            return (report.ok ? 1 : 0, report.reclaimedBytes, report.message)
        }

        let uid = getuid()
        let plans = apps.map { preparePlan(app: $0, includeLeftovers: includeLeftovers, dryRun: false, home: home) }

        var reports: [UninstallReport?] = Array(repeating: nil, count: plans.count)
        var appMoved: [Bool] = Array(repeating: false, count: plans.count)
        var trashedCounts: [Int] = Array(repeating: 0, count: plans.count)
        var reclaimedArr: [Int64] = Array(repeating: 0, count: plans.count)
        var failedArr: [[String]] = Array(repeating: [], count: plans.count)
        var permBlockedApps: [(idx: Int, target: PreparedTarget)] = []

        // Phase 1: Try non-privileged trash for each app bundle
        for (i, plan) in plans.enumerated() {
            if let early = plan.earlyFailure {
                reports[i] = early
                continue
            }
            guard let appTarget = plan.activeTargets.first(where: \.isApp) else { continue }
            guard validAppPath(plan.app, home: home) else {
                failedArr[i].append(appTarget.path)
                continue
            }
            do {
                try move(appTarget.path)
                appMoved[i] = true
                trashedCounts[i] += 1
                reclaimedArr[i] += appTarget.bytes
            } catch {
                if isPermissionError(error) {
                    permBlockedApps.append((i, appTarget))
                } else {
                    failedArr[i].append(appTarget.path)
                }
            }
        }

        // Phase 2: Elevate ALL permission-blocked app bundles in ONE native macOS admin prompt
        var anyCancelled = false
        if !permBlockedApps.isEmpty {
            let validApps = permBlockedApps.filter { validAppPath(plans[$0.idx].app, home: home) }
            if !validApps.isEmpty {
                switch privilegedMove(validApps.map(\.target.path)) {
                case .succeeded:
                    for item in validApps {
                        appMoved[item.idx] = true
                        trashedCounts[item.idx] += 1
                        reclaimedArr[item.idx] += item.target.bytes
                    }
                case .userCancelled:
                    anyCancelled = true
                    for item in validApps { failedArr[item.idx].append(item.target.path) }
                case .failed:
                    for item in validApps { failedArr[item.idx].append(item.target.path) }
                }
            }
        }

        // Phase 3: Trash leftovers for every app whose bundle moved cleanly
        var permBlockedLeftovers: [(idx: Int, target: PreparedTarget)] = []
        for (i, plan) in plans.enumerated() where appMoved[i] && reports[i] == nil {
            for t in plan.activeTargets where !t.isApp {
                guard validLeftover(t.path, allowed: plan.allowed, home: home) else {
                    failedArr[i].append(t.path)
                    continue
                }
                do {
                    try move(t.path)
                    trashedCounts[i] += 1
                    reclaimedArr[i] += t.bytes
                    if t.isLaunchAgent && !bootoutLaunchAgentIfLoaded(path: t.path, uid: uid) {
                        failedArr[i].append(t.path)
                    }
                } catch {
                    if isPermissionError(error) {
                        permBlockedLeftovers.append((i, t))
                    } else {
                        failedArr[i].append(t.path)
                    }
                }
            }
        }

        if !permBlockedLeftovers.isEmpty {
            let validLeft = permBlockedLeftovers.filter { validLeftover($0.target.path, allowed: plans[$0.idx].allowed, home: home) }
            if !validLeft.isEmpty {
                switch privilegedMove(validLeft.map(\.target.path)) {
                case .succeeded:
                    for item in validLeft {
                        trashedCounts[item.idx] += 1
                        reclaimedArr[item.idx] += item.target.bytes
                        if item.target.isLaunchAgent && !bootoutLaunchAgentIfLoaded(path: item.target.path, uid: uid) {
                            failedArr[item.idx].append(item.target.path)
                        }
                    }
                case .userCancelled:
                    anyCancelled = true
                    for item in validLeft { failedArr[item.idx].append(item.target.path) }
                case .failed:
                    for item in validLeft { failedArr[item.idx].append(item.target.path) }
                }
            }
        }

        var finalReports: [UninstallReport] = []
        for (i, plan) in plans.enumerated() {
            if let early = reports[i] {
                finalReports.append(early)
                continue
            }
            let ok = failedArr[i].isEmpty && plan.skippedWL.isEmpty
            let msg: String
            if ok {
                msg = "已移入废纸篓"
            } else if anyCancelled && trashedCounts[i] == 0 {
                msg = "已取消管理员授权"
            } else if trashedCounts[i] > 0 {
                msg = "部分移入废纸篓（\(trashedCounts[i]) 项）"
            } else {
                msg = "无法移除"
            }
            finalReports.append(UninstallReport(
                dryRun: false, ok: ok, appName: plan.app.name,
                trashedCount: trashedCounts[i], reclaimedBytes: reclaimedArr[i],
                failedPaths: failedArr[i], skippedByWhitelist: plan.skippedWL,
                whitelistError: nil, message: msg
            ))
        }

        let okCount = finalReports.filter(\.ok).count
        let bytes = finalReports.reduce(Int64(0)) { $0 + $1.reclaimedBytes }
        let failed = finalReports.count - okCount
        if failed > 0 {
            if okCount == 0 && anyCancelled {
                return (0, 0, "已取消管理员授权，未卸载所选应用")
            }
            let details = finalReports.filter { !$0.ok }.map { "\($0.appName)：\($0.message)" }.joined(separator: "；")
            return (okCount, bytes, "完成 \(okCount) 个，\(failed) 个未完成：\(details)")
        }
        return (okCount, bytes, "已将 \(okCount) 个应用移入废纸篓（\(PulseBarHygiene.fmtBytes(bytes))，清空后释放空间）")
    }
}
