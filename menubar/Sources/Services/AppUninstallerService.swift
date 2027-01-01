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

    // Trash-first uninstaller (reversible via macOS Trash, respects ~/.config/pulsebar/whitelist).
    static func uninstall(
        app: InstalledApp,
        includeLeftovers: Bool = true,
        dryRun: Bool = false,
        home: String = NSHomeDirectory()
    ) -> UninstallReport {
        performUninstall(app: app, includeLeftovers: includeLeftovers, dryRun: dryRun, home: home) { path in
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        }
    }

    #if PULSEBAR_TESTING
    static func uninstallForTesting(app: InstalledApp, includeLeftovers: Bool, home: String, move: (String) throws -> Void) -> UninstallReport {
        performUninstall(app: app, includeLeftovers: includeLeftovers, dryRun: false, home: home, move: move)
    }
    #endif

    private static func performUninstall(
        app: InstalledApp,
        includeLeftovers: Bool,
        dryRun: Bool,
        home: String,
        move: (String) throws -> Void
    ) -> UninstallReport {
        guard validAppPath(app, home: home) else {
            return UninstallReport(dryRun: dryRun, ok: false, appName: app.name, trashedCount: 0, reclaimedBytes: 0, failedPaths: [app.appPath], skippedByWhitelist: [], whitelistError: nil, message: "应用路径或标识无效、受保护或已变化，已中止卸载")
        }

        let (whitelist, wlErr) = PulseBarHygiene.loadWhitelist(home: home)
        if let wlErr {
            return UninstallReport(dryRun: dryRun, ok: false, appName: app.name, trashedCount: 0, reclaimedBytes: 0, failedPaths: [], skippedByWhitelist: [], whitelistError: wlErr, message: "卸载中止：\(wlErr)")
        }

        if protectedByWhitelist(app.appPath, entries: whitelist) {
            return UninstallReport(dryRun: dryRun, ok: false, appName: app.name, trashedCount: 0, reclaimedBytes: 0, failedPaths: [], skippedByWhitelist: [app.appPath], whitelistError: nil, message: "应用受白名单保护，未卸载")
        }

        let allowedEntries = permittedLeftovers(bundleID: app.bundleID, home: home)
        let allowed = Set(allowedEntries.map(\.path))
        var targets: [(path: String, bytes: Int64, isApp: Bool, isLaunchAgent: Bool)] = [(app.appPath, app.appBytes, true, false)]
        if includeLeftovers {
            for lf in app.leftovers {
                guard validLeftover(lf.path, allowed: allowed, home: home) else {
                    return UninstallReport(dryRun: dryRun, ok: false, appName: app.name, trashedCount: 0, reclaimedBytes: 0, failedPaths: [lf.path], skippedByWhitelist: [], whitelistError: nil, message: "关联文件已变化或路径无效，请重新扫描")
                }
                let isLaunchAgent = allowedEntries.contains { $0.path == lf.path && $0.kind == "启动项" }
                targets.append((lf.path, lf.bytes, false, isLaunchAgent))
            }
        }

        var skippedWL: [String] = []
        var activeTargets: [(path: String, bytes: Int64, isApp: Bool, isLaunchAgent: Bool)] = []
        for t in targets {
            let std = (t.path as NSString).standardizingPath
            if protectedByWhitelist(std, entries: whitelist) {
                skippedWL.append(std)
            } else {
                activeTargets.append((std, t.bytes, t.isApp, t.isLaunchAgent))
            }
        }

        if dryRun {
            let bytes = activeTargets.reduce(Int64(0)) { $0 + $1.bytes }
            return UninstallReport(
                dryRun: true,
                ok: true,
                appName: app.name,
                trashedCount: activeTargets.count,
                reclaimedBytes: bytes,
                failedPaths: [],
                skippedByWhitelist: skippedWL,
                whitelistError: nil,
                message: "预览：将移入废纸篓 \(activeTargets.count) 项（\(PulseBarHygiene.fmtBytes(bytes))）"
            )
        }

        let uid = getuid()
        var trashed = 0
        var reclaimed: Int64 = 0
        var failed: [String] = []
        for t in activeTargets {
            if t.isApp ? !validAppPath(app, home: home) : !validLeftover(t.path, allowed: allowed, home: home) {
                failed.append(t.path)
                if t.isApp { break }
                continue
            }
            do {
                try move(t.path)
                trashed += 1
                reclaimed += t.bytes
                if t.isLaunchAgent {
                    let label = ((t.path as NSString).lastPathComponent as NSString).deletingPathExtension
                    let domain = "gui/\(uid)/\(label)"
                    let (loaded, _) = PulseBarSystemOps.runProcess(path: "/bin/launchctl", args: ["print", domain], mergeStderr: true)
                    if loaded == 0 {
                        let (code, _) = PulseBarSystemOps.runProcess(path: "/bin/launchctl", args: ["bootout", domain], mergeStderr: true)
                        if code != 0 { failed.append(t.path) }
                    }
                }
            } catch {
                failed.append(t.path)
                if t.isApp { break }
            }
        }

        let ok = failed.isEmpty && skippedWL.isEmpty
        let msg: String
        if ok {
            msg = "已将 \(app.name) 及 \(max(0, trashed - 1)) 项关联文件移入废纸篓（\(PulseBarHygiene.fmtBytes(reclaimed))，清空后释放空间）"
        } else if failed.isEmpty && !skippedWL.isEmpty {
            msg = "应用已移入废纸篓，\(skippedWL.count) 项关联文件受白名单保护并已保留"
        } else if trashed > 0 {
            msg = "部分移入废纸篓（\(trashed) 项），\(failed.count) 项处理失败或启动项未停止"
        } else {
            msg = "无法移除 \(app.name)，请检查权限或在 Finder 中卸载"
        }
        return UninstallReport(
            dryRun: false,
            ok: ok,
            appName: app.name,
            trashedCount: trashed,
            reclaimedBytes: reclaimed,
            failedPaths: failed,
            skippedByWhitelist: skippedWL,
            whitelistError: nil,
            message: msg
        )
    }

    static func uninstallBatch(
        apps: [InstalledApp],
        includeLeftovers: Bool = true,
        home: String = NSHomeDirectory()
    ) -> (okCount: Int, reclaimedBytes: Int64, message: String) {
        let reports = apps.map { uninstall(app: $0, includeLeftovers: includeLeftovers, home: home) }
        let okCount = reports.filter(\.ok).count
        let bytes = reports.reduce(Int64(0)) { $0 + $1.reclaimedBytes }
        if reports.count == 1, let report = reports.first {
            return (okCount, bytes, report.message)
        }
        let failed = reports.count - okCount
        if failed > 0 {
            let details = reports.filter { !$0.ok }.map { "\($0.appName)：\($0.message)" }.joined(separator: "；")
            return (okCount, bytes, "完成 \(okCount) 个，\(failed) 个未完成：\(details)")
        }
        return (okCount, bytes, "已将 \(okCount) 个应用移入废纸篓（\(PulseBarHygiene.fmtBytes(bytes))，清空后释放空间）")
    }
}
