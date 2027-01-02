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

    private static func stripAppExtension(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > 4, trimmed.lowercased().hasSuffix(".app") {
            return String(trimmed.dropLast(4))
        }
        return trimmed
    }

    private static func resolveLocalizedAppName(appPath: String, fallback: String, fm: FileManager) -> String {
        for lproj in ["zh-Hans.lproj", "zh_CN.lproj"] {
            let stringsPath = "\(appPath)/Contents/Resources/\(lproj)/InfoPlist.strings"
            if let dict = NSDictionary(contentsOfFile: stringsPath) as? [String: Any] {
                if let name = dict["CFBundleDisplayName"] as? String {
                    let clean = stripAppExtension(name)
                    if !clean.isEmpty { return clean }
                }
                if let name = dict["CFBundleName"] as? String {
                    let clean = stripAppExtension(name)
                    if !clean.isEmpty { return clean }
                }
            }
        }
        let cleanSys = stripAppExtension(fm.displayName(atPath: appPath))
        return cleanSys.isEmpty ? stripAppExtension(fallback) : cleanSys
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

    static let adminAuthTimeoutSec: TimeInterval = 180.0

    enum PrivilegedMoveResult: Equatable {
        case succeeded
        case partial(Int) // confirmed prefix of the ordered input
        case userCancelled
        case failed(String)
    }

    #if PULSEBAR_TESTING
    private static let testRunnerLock = NSLock()
    nonisolated(unsafe) private static var _adminProcessRunner: ((String, [String], TimeInterval) -> (Int32, String))?
    static func setAdminProcessRunnerForTesting(_ runner: ((String, [String], TimeInterval) -> (Int32, String))?) {
        testRunnerLock.lock()
        _adminProcessRunner = runner
        testRunnerLock.unlock()
    }
    #endif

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

    /// Defense-in-depth gate for admin elevation: ONLY direct `/Applications/<Name>.app` bundles
    /// that are real non-symlink directories owned by a non-current user (e.g. root:wheel), never PulseBar itself.
    static func isEligibleForAdminElevation(_ path: String, currentUID: uid_t = getuid()) -> Bool {
        let std = (path as NSString).standardizingPath
        guard path == std,
              std.hasPrefix("/Applications/"),
              std.hasSuffix(".app"),
              std != "/Applications/PulseBar.app" else { return false }
        let parent = (std as NSString).deletingLastPathComponent
        guard parent == "/Applications" else { return false }
        var st = stat()
        guard Darwin.lstat(std, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        // Require non-current-user ownership (root/admin-installed bundle)
        return st.st_uid != currentUID
    }

    /// Verifies (in unprivileged user context) that `<home>/.Trash` exists as a real non-symlink directory owned by current user.
    private static func ensureSafeUserTrashDir(home: String, currentUID: uid_t = getuid()) -> String? {
        let stdHome = (home as NSString).standardizingPath
        var homeSt = stat()
        guard Darwin.lstat(stdHome, &homeSt) == 0,
              (homeSt.st_mode & S_IFMT) == S_IFDIR else { return nil }
        let trashDir = (stdHome as NSString).appendingPathComponent(".Trash")
        var trashSt = stat()
        if Darwin.lstat(trashDir, &trashSt) != 0 {
            guard errno == ENOENT else { return nil }
            try? FileManager.default.createDirectory(atPath: trashDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            guard Darwin.lstat(trashDir, &trashSt) == 0 else { return nil }
        }
        guard (trashSt.st_mode & S_IFMT) == S_IFDIR,
              trashSt.st_uid == currentUID else { return nil }
        return trashDir
    }

    // Native macOS SecurityAgent admin-authorized Trash move:
    // - Strict minimal scope: direct /Applications/*.app owned by non-current user only
    // - Zero root `mkdir`/`chown` on user home (eliminates ~/.Trash symlink chown escalation)
    // - Validates ~/.Trash non-symlink & uid ownership both before and inside privileged shell
    // - Interactive 180s timeout so SecurityAgent password/Touch ID dialog is never killed at 8s
    static func trashWithAdminPrivileges(paths: [String], home: String = NSHomeDirectory()) -> PrivilegedMoveResult {
        guard !paths.isEmpty else { return .succeeded }
        let uid = getuid()
        guard paths.allSatisfy({ isEligibleForAdminElevation($0, currentUID: uid) }) else {
            return .failed("目标不在允许管理员移入废纸篓的 /Applications 根目录范围内")
        }
        guard let trashDir = ensureSafeUserTrashDir(home: home, currentUID: uid) else {
            return .failed("用户废纸篓目录状态异常（非本人目录或为符号链接），已中止提权")
        }

        let promptText = L(
            "PulseBar 需要管理员权限以将受保护的应用移入废纸篓：",
            "PulseBar needs administrator privileges to move protected app(s) to Trash:"
        )

        // All arguments passed strictly via argv + AppleScript `quoted form of` -> `/bin/sh -c ... _ "$@"` (zero injection).
        // Root script NEVER calls mkdir/chown on user home; it re-verifies $trash is a real dir owned by $uid,
        // re-verifies each $src is a direct /Applications/*.app non-symlink dir, and moves with `mv -n`.
        let script = """
        on run argv
            set promptText to item 1 of argv
            set trashDir to item 2 of argv
            set expectedUID to item 3 of argv
            set shBody to "trash=\\"$1\\"; uid=\\"$2\\"; shift 2; [ ! -L \\"$trash\\" ] && [ -d \\"$trash\\" ] || exit 23; [ \\"$(/usr/bin/stat -f '%u' \\"$trash\\")\\" = \\"$uid\\" ] || exit 23; moved=0; n=0; for src in \\"$@\\"; do n=$((n+1)); ( case \\"$src\\" in /Applications/*.app) ;; *) exit 24 ;; esac; [ \\"$(/usr/bin/dirname \\"$src\\")\\" = \\"/Applications\\" ] || exit 24; [ ! -L \\"$src\\" ] && [ -d \\"$src\\" ] || exit 21; base=$(/usr/bin/basename \\"$src\\"); dst=\\"$trash/$base\\"; if [ -e \\"$dst\\" ] || [ -L \\"$dst\\" ]; then dst=\\"$trash/$base $(/bin/date +%H%M%S)-$$-$n\\"; fi; [ ! -e \\"$dst\\" ] && [ ! -L \\"$dst\\" ] || exit 25; /bin/mv -n \\"$src\\" \\"$dst\\" || exit 22; [ ! -e \\"$src\\" ] && [ -d \\"$dst\\" ] ) || break; moved=$n; done; echo moved=${moved:-0}"
            set cmd to "/bin/sh -c " & quoted form of shBody & " _ " & quoted form of trashDir & " " & quoted form of expectedUID
            repeat with i from 4 to (count of argv)
                set cmd to cmd & " " & quoted form of (item i of argv)
            end repeat
            return do shell script cmd with administrator privileges with prompt promptText
        end run
        """

        let args = ["-e", script, "--", promptText, trashDir, "\(uid)"] + paths
        let code: Int32
        let output: String
        #if PULSEBAR_TESTING
        testRunnerLock.lock()
        let customRunner = _adminProcessRunner
        testRunnerLock.unlock()
        if let customRunner {
            (code, output) = customRunner("/usr/bin/osascript", args, adminAuthTimeoutSec)
        } else {
            (code, output) = PulseBarSystemOps.runProcess(
                path: "/usr/bin/osascript",
                args: args,
                mergeStderr: true,
                timeoutSeconds: adminAuthTimeoutSec
            )
        }
        #else
        (code, output) = PulseBarSystemOps.runProcess(
            path: "/usr/bin/osascript",
            args: args,
            mergeStderr: true,
            timeoutSeconds: adminAuthTimeoutSec
        )
        #endif

        if code == 0 {
            let marker = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard marker.hasPrefix("moved="), let count = Int(marker.dropFirst("moved=".count)),
                  count > 0, count <= paths.count,
                  paths.prefix(count).allSatisfy({ !FileManager.default.fileExists(atPath: $0) }) else {
                return .failed("部分应用未能移出原目录")
            }
            if count < paths.count { return .partial(count) }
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
        eligible: (String) -> Bool = { _ in true },
        privilegedMove: ([String]) -> PrivilegedMoveResult
    ) -> (okCount: Int, reclaimedBytes: Int64, message: String) {
        performUninstallBatch(
            apps: apps,
            includeLeftovers: includeLeftovers,
            home: home,
            move: move,
            eligible: eligible,
            privilegedMove: { paths in
                guard paths.allSatisfy(eligible) else { return .failed("ineligible batch") }
                return privilegedMove(paths)
            }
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
                // Only app bundles may escalate via native macOS admin authorization; never run root on ~/Library leftovers
                if t.isApp, isPermissionError(error), let priv = privilegedMove {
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
                    case .partial, .failed:
                        failed.append(t.path)
                    }
                    if !failed.isEmpty { break }
                } else {
                    failed.append(t.path)
                    if t.isApp { break }
                }
            }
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
            eligible: { isEligibleForAdminElevation($0) },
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
        eligible: (String) -> Bool,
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
            var validApps: [(idx: Int, target: PreparedTarget)] = []
            for item in permBlockedApps {
                if validAppPath(plans[item.idx].app, home: home), eligible(item.target.path) {
                    validApps.append(item)
                } else {
                    failedArr[item.idx].append(item.target.path)
                }
            }
            if !validApps.isEmpty {
                let movedCount: Int
                switch privilegedMove(validApps.map(\.target.path)) {
                case .succeeded: movedCount = validApps.count
                case .partial(let count): movedCount = count
                case .userCancelled:
                    anyCancelled = true
                    movedCount = 0
                case .failed: movedCount = 0
                }
                for (index, item) in validApps.enumerated() {
                    guard index < movedCount else {
                        failedArr[item.idx].append(item.target.path)
                        continue
                    }
                    appMoved[item.idx] = true
                    trashedCounts[item.idx] += 1
                    reclaimedArr[item.idx] += item.target.bytes
                }
            }
        }

        // Phase 3: Trash user-space leftovers for every app whose bundle moved cleanly (never root-escalated)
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
                    failedArr[i].append(t.path)
                }
            }
        }

        var finalReports: [UninstallReport] = []
        for (i, plan) in plans.enumerated() {
            if let early = reports[i] {
                finalReports.append(early)
                continue
            }
            let ok = appMoved[i] && failedArr[i].isEmpty && plan.skippedWL.isEmpty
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
