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
        var seen = Set<String>()
        var results: [InstalledApp] = []

        for dir in dirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries where entry.hasSuffix(".app") {
                autoreleasepool {
                    let appPath = "\(dir)/\(entry)"
                    var st = stat()
                    guard Darwin.lstat(appPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return }

                    let plistPath = "\(appPath)/Contents/Info.plist"
                    guard let data = try? Data(contentsOf: URL(fileURLWithPath: plistPath)),
                          let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
                          let bundleID = dict["CFBundleIdentifier"] as? String,
                          !bundleID.isEmpty,
                          !bundleID.hasPrefix("com.apple."),
                          bundleID != selfBundleID,
                          seen.insert(bundleID).inserted else { return }

                    let rawName = (dict["CFBundleDisplayName"] as? String)
                        ?? (dict["CFBundleName"] as? String)
                        ?? String(entry.dropLast(4))
                    let displayName = resolveLocalizedAppName(appPath: appPath, fallback: rawName, fm: fm)
                    let version = (dict["CFBundleShortVersionString"] as? String)
                        ?? (dict["CFBundleVersion"] as? String)
                        ?? ""

                    let (appBytes, truncated) = PulseBarHygiene.directoryBytesBounded(
                        appPath, fm: fm, maxEntries: 15_000, maxSeconds: 0.08
                    )
                    let leftovers = scanLeftovers(bundleID: bundleID, appName: rawName, home: home)
                    let removable = fm.isDeletableFile(atPath: appPath)

                    results.append(InstalledApp(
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
                    ))
                }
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
    static func scanLeftovers(bundleID: String, appName: String, home: String = NSHomeDirectory()) -> [LeftoverItem] {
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
        addIfExists("\(home)/Library/Containers/\(bundleID)", kind: "沙盒容器")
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
        if let entries = try? fm.contentsOfDirectory(atPath: agentsDir) {
            for name in entries where name.hasSuffix(".plist") && (name == "\(bundleID).plist" || name.hasPrefix("\(bundleID).")) {
                addIfExists("\(agentsDir)/\(name)", kind: "启动项")
            }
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
                failed.append(t.path)
            }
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
}
