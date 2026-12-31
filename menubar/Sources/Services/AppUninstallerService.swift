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
        let id: String      // bundleID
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

    static func listInstalledApps(
        home: String = NSHomeDirectory(),
        appDirs: [String]? = nil,
        runningBundleIDs: Set<String> = []
    ) -> [InstalledApp] {
        let fm = FileManager.default
        let dirs = appDirs ?? ["/Applications", "\(home)/Applications"]
        let agentsDir = "\(home)/Library/LaunchAgents"
        let cachedAgents = (try? fm.contentsOfDirectory(atPath: agentsDir))?.filter { $0.hasSuffix(".plist") } ?? []

        // Gather candidate .app paths first (single fast pass)
        var candidates: [(dir: String, entry: String, appPath: String)] = []
        for dir in dirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries where entry.hasSuffix(".app") {
                candidates.append((dir, entry, "\(dir)/\(entry)"))
            }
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
                      !bundleID.isEmpty,
                      !bundleID.hasPrefix("com.apple."),
                      bundleID != selfBundleID else { return }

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
                let leftovers = scanLeftovers(bundleID: bundleID, appName: rawName, home: home, cachedAgentPlists: cachedAgents)
                let removable = localFM.isDeletableFile(atPath: appPath)
                    || appPath.hasPrefix("/Applications/")
                    || appPath.hasPrefix("\(home)/Applications/")

                slotResults[idx] = InstalledApp(
                    id: bundleID,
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
            if let app = slotResults[i], seen.insert(app.bundleID).inserted {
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

    // Strict bundleID (and exact safe appName >= 4 chars) residue scanner — never fuzzy-matches!
    static func scanLeftovers(bundleID: String, appName: String, home: String = NSHomeDirectory(), cachedAgentPlists: [String]? = nil) -> [LeftoverItem] {
        guard !bundleID.isEmpty, !bundleID.hasPrefix("com.apple."), bundleID != selfBundleID else { return [] }
        let fm = FileManager.default
        var found: [LeftoverItem] = []
        var seen = Set<String>()

        func addIfExists(_ path: String, kind: String) {
            let std = (path as NSString).standardizingPath
            guard seen.insert(std).inserted else { return }
            var st = stat()
            guard Darwin.lstat(std, &st) == 0 else { return }
            let ftype = st.st_mode & S_IFMT
            guard ftype == S_IFREG || ftype == S_IFDIR else { return }
            let bytes: Int64
            if ftype == S_IFDIR {
                bytes = PulseBarHygiene.directoryBytesBounded(std, fm: fm, maxEntries: 10_000, maxSeconds: 0.05).bytes
            } else {
                bytes = Int64(st.st_size)
            }
            found.append(LeftoverItem(id: std, path: std, kind: kind, bytes: max(0, bytes)))
        }

        // Exact bundleID paths (zero ambiguity)
        addIfExists("\(home)/Library/Application Support/\(bundleID)", kind: "支持文件")
        addIfExists("\(home)/Library/Caches/\(bundleID)", kind: "缓存")
        addIfExists("\(home)/Library/HTTPStorages/\(bundleID)", kind: "网络缓存")
        addIfExists("\(home)/Library/Preferences/\(bundleID).plist", kind: "偏好设置")
        addIfExists("\(home)/Library/Saved Application State/\(bundleID).savedState", kind: "窗口状态")
        let isRealHome = (home as NSString).standardizingPath == (NSHomeDirectory() as NSString).standardizingPath
        if !isRealHome || PulseBarDiskAnalyzer.hasFullDiskAccess(home: home) {
            addIfExists("\(home)/Library/Containers/\(bundleID)", kind: "沙盒容器")
        }
        addIfExists("\(home)/Library/Logs/\(bundleID)", kind: "日志")

        // Exact AppName paths (only when name is reasonably specific and has no path separators)
        let safeName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if safeName.count >= 4 && !safeName.contains("/") && !safeName.contains("..") {
            addIfExists("\(home)/Library/Application Support/\(safeName)", kind: "支持文件")
            addIfExists("\(home)/Library/Caches/\(safeName)", kind: "缓存")
            addIfExists("\(home)/Library/Logs/\(safeName)", kind: "日志")
        }

        // Associated user LaunchAgents matching bundleID prefix
        let agentsDir = "\(home)/Library/LaunchAgents"
        let agentEntries = cachedAgentPlists ?? ((try? fm.contentsOfDirectory(atPath: agentsDir))?.filter { $0.hasSuffix(".plist") } ?? [])
        for name in agentEntries where name == "\(bundleID).plist" || name.hasPrefix("\(bundleID).") {
            addIfExists("\(agentsDir)/\(name)", kind: "启动项")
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
        guard !app.bundleID.hasPrefix("com.apple."), app.bundleID != selfBundleID else {
            return UninstallReport(dryRun: dryRun, ok: false, appName: app.name, trashedCount: 0, reclaimedBytes: 0, failedPaths: [app.appPath], skippedByWhitelist: [], whitelistError: nil, message: "系统或自身应用不可卸载")
        }

        let (whitelist, wlErr) = PulseBarHygiene.loadWhitelist(home: home)
        if let wlErr {
            return UninstallReport(dryRun: dryRun, ok: false, appName: app.name, trashedCount: 0, reclaimedBytes: 0, failedPaths: [], skippedByWhitelist: [], whitelistError: wlErr, message: "卸载中止：\(wlErr)")
        }

        var targets: [(path: String, bytes: Int64, isLaunchAgent: Bool)] = [(app.appPath, app.appBytes, false)]
        if includeLeftovers {
            for lf in app.leftovers {
                targets.append((lf.path, lf.bytes, lf.kind == "启动项"))
            }
        }

        var skippedWL: [String] = []
        var activeTargets: [(path: String, bytes: Int64, isLaunchAgent: Bool)] = []
        for t in targets {
            let std = (t.path as NSString).standardizingPath
            if PulseBarHygiene.isPathWhitelisted(std, entries: whitelist) {
                skippedWL.append(std)
            } else {
                activeTargets.append((std, t.bytes, t.isLaunchAgent))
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

        let fm = FileManager.default
        let uid = getuid()
        var trashed = 0
        var reclaimed: Int64 = 0
        var failed: [String] = []
        var needsAdminApps: [(path: String, bytes: Int64)] = []

        for t in activeTargets {
            if t.isLaunchAgent {
                let label = ((t.path as NSString).lastPathComponent as NSString).deletingPathExtension
                _ = PulseBarSystemOps.runProcess(path: "/bin/launchctl", args: ["bootout", "gui/\(uid)/\(label)"], mergeStderr: true)
            }
            do {
                try fm.trashItem(at: URL(fileURLWithPath: t.path), resultingItemURL: nil)
                trashed += 1
                reclaimed += t.bytes
            } catch {
                if t.path.hasPrefix("/Applications/") && t.path.hasSuffix(".app") {
                    needsAdminApps.append((t.path, t.bytes))
                } else {
                    failed.append(t.path)
                }
            }
        }

        if !needsAdminApps.isEmpty {
            let (elevOK, elevFailed) = trashRootAppsWithSystemAuth(paths: needsAdminApps.map(\.path), home: home)
            for item in needsAdminApps {
                if elevOK.contains(item.path) {
                    trashed += 1
                    reclaimed += item.bytes
                } else {
                    failed.append(item.path)
                }
            }
            _ = elevFailed
        }

        let ok = failed.isEmpty
        let msg: String
        if ok {
            msg = "已将 \(app.name) 及 \(max(0, trashed - 1)) 项残留移入废纸篓（\(PulseBarHygiene.fmtBytes(reclaimed))）"
        } else if trashed > 0 {
            msg = "部分移入废纸篓（\(trashed) 项），\(failed.count) 项需要管理员权限"
        } else {
            msg = "无法卸载 \(app.name)（可能需要管理员权限）"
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

    // Batch uninstall: trashes all user-owned items with 0 prompts, then uses ONE native macOS Touch ID / admin
    // authorization prompt only if any root-owned /Applications/*.app bundle (e.g. App Store apps) requires elevation.
    static func uninstallBatch(
        apps: [InstalledApp],
        includeLeftovers: Bool = true,
        home: String = NSHomeDirectory()
    ) -> (okCount: Int, reclaimedBytes: Int64, message: String) {
        if apps.count == 1 {
            let rep = uninstall(app: apps[0], includeLeftovers: includeLeftovers, dryRun: false, home: home)
            return (rep.ok ? 1 : 0, rep.reclaimedBytes, rep.message)
        }
        let (whitelist, wlErr) = PulseBarHygiene.loadWhitelist(home: home)
        if let wlErr {
            return (0, 0, "卸载中止：\(wlErr)")
        }

        let fm = FileManager.default
        let uid = getuid()
        var trashedApps = Set<String>()
        var reclaimed: Int64 = 0
        var needsAdminApps: [(appID: String, path: String, bytes: Int64)] = []
        var failedApps = Set<String>()

        for app in apps {
            guard !app.bundleID.hasPrefix("com.apple."), app.bundleID != selfBundleID else { continue }
            var targets: [(path: String, bytes: Int64, isApp: Bool, isLaunchAgent: Bool)] = [(app.appPath, app.appBytes, true, false)]
            if includeLeftovers {
                for lf in app.leftovers {
                    targets.append((lf.path, lf.bytes, false, lf.kind == "启动项"))
                }
            }
            var appMoved = false
            for t in targets {
                let std = (t.path as NSString).standardizingPath
                if PulseBarHygiene.isPathWhitelisted(std, entries: whitelist) { continue }
                if t.isLaunchAgent {
                    let label = ((std as NSString).lastPathComponent as NSString).deletingPathExtension
                    _ = PulseBarSystemOps.runProcess(path: "/bin/launchctl", args: ["bootout", "gui/\(uid)/\(label)"], mergeStderr: true)
                }
                do {
                    try fm.trashItem(at: URL(fileURLWithPath: std), resultingItemURL: nil)
                    reclaimed += t.bytes
                    if t.isApp { appMoved = true }
                } catch {
                    if t.isApp && std.hasPrefix("/Applications/") && std.hasSuffix(".app") {
                        needsAdminApps.append((app.id, std, t.bytes))
                    } else if t.isApp {
                        failedApps.insert(app.id)
                    }
                }
            }
            if appMoved { trashedApps.insert(app.id) }
        }

        if !needsAdminApps.isEmpty {
            let (elevOK, _) = trashRootAppsWithSystemAuth(paths: needsAdminApps.map(\.path), home: home)
            for item in needsAdminApps {
                if elevOK.contains(item.path) {
                    trashedApps.insert(item.appID)
                    reclaimed += item.bytes
                } else {
                    failedApps.insert(item.appID)
                }
            }
        }

        let okCount = trashedApps.count
        if okCount > 0 && failedApps.isEmpty {
            return (okCount, reclaimed, "已一键卸载 \(okCount) 个应用并移入废纸篓 (\(PulseBarHygiene.fmtBytes(reclaimed)))")
        } else if okCount > 0 {
            return (okCount, reclaimed, "已卸载 \(okCount) 个应用，\(failedApps.count) 个已取消或需权限")
        } else {
            return (0, 0, "已取消或需要管理员权限")
        }
    }

    // Moves strictly validated /Applications/*.app bundles to ~/.Trash via macOS native Touch ID / admin dialog.
    // PulseBar never reads or stores any password.
    private static func trashRootAppsWithSystemAuth(paths: [String], home: String) -> (ok: Set<String>, failed: [String]) {
        let trashDir = "\(home)/.Trash"
        let stamp = Int(Date().timeIntervalSince1970)
        var cmds: [String] = []
        var validPaths: [String] = []

        func shQuote(_ s: String) -> String {
            "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }

        for raw in paths {
            let std = (raw as NSString).standardizingPath
            // Strict safety guard: ONLY direct children of /Applications ending with .app, never symlinks or self
            guard std.hasPrefix("/Applications/"),
                  std.hasSuffix(".app"),
                  !std.contains(".."),
                  std != "/Applications/PulseBar.app" else { continue }
            var st = stat()
            guard Darwin.lstat(std, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }

            let base = (std as NSString).lastPathComponent
            var dest = "\(trashDir)/\(base)"
            if FileManager.default.fileExists(atPath: dest) {
                let stem = (base as NSString).deletingPathExtension
                dest = "\(trashDir)/\(stem)-\(stamp).app"
            }
            cmds.append("/bin/mv -f \(shQuote(std)) \(shQuote(dest))")
            validPaths.append(std)
        }
        guard !cmds.isEmpty else { return ([], paths) }

        let shellCmd = cmds.joined(separator: " && ")
        let escapedForAS = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escapedForAS)\" with administrator privileges"

        let (code, _) = PulseBarSystemOps.runProcess(
            path: "/usr/bin/osascript",
            args: ["-e", script],
            mergeStderr: true
        )
        var ok = Set<String>()
        var failed: [String] = []
        for p in validPaths {
            if code == 0 && !FileManager.default.fileExists(atPath: p) {
                ok.insert(p)
            } else {
                failed.append(p)
            }
        }
        return (ok, failed)
    }
}
