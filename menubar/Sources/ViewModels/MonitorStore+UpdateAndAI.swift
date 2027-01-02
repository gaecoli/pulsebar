import SwiftUI
import AppKit
import CryptoKit

extension MonitorStore {
    func runStdoutProcess(path: String, args: [String], timeoutSeconds: TimeInterval = PulseBarPolicy.defaultProcessTimeoutSec) -> (Int32, String) {
        PulseBarSystemOps.runProcess(path: path, args: args, mergeStderr: false, timeoutSeconds: timeoutSeconds)
    }

    func systemProxyCurlArgs() -> [String] {
        let (code, out) = runStdoutProcess(path: "/usr/sbin/scutil", args: ["--proxy"])
        guard code == 0, !out.isEmpty else { return [] }
        var map: [String: String] = [:]
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { map[parts[0]] = parts[1] }
        }
        if map["HTTPSEnable"] == "1", let host = map["HTTPSProxy"], let port = map["HTTPSPort"], !host.isEmpty, !port.isEmpty {
            return ["--proxy", "http://\(host):\(port)"]
        }
        if map["HTTPEnable"] == "1", let host = map["HTTPProxy"], let port = map["HTTPPort"], !host.isEmpty, !port.isEmpty {
            return ["--proxy", "http://\(host):\(port)"]
        }
        if map["SOCKSEnable"] == "1", let host = map["SOCKSProxy"], let port = map["SOCKSPort"], !host.isEmpty, !port.isEmpty {
            return ["--proxy", "socks5h://\(host):\(port)"]
        }
        return []
    }

    // Zero-CFNetwork auto-update check (Sparkle-like launch + periodic check, zero extra framework/RSS):
    // 1. Primary: GitHub `releases/latest` HEAD redirect (zero API quota)
    // 2. Fallback: `gaecoli/homebrew-tap` Cask feed (also provides SHA-256 integrity hash!)
    func checkForUpdates(manual: Bool) {
        if !manual && Date().timeIntervalSince(lastUpdateCheck) < autoUpdateCheckInterval { return }
        updateQueue.async { [weak self] in
            guard let self else { return }
            let proxyArgs = self.systemProxyCurlArgs()
            var detectedVer: String?
            var detectedTag: String?
            var detectedSHA: String?

            // 1) Primary: Cask feed gives BOTH version & SHA-256 in a single tiny GET (cache-busted on manual check)
            let caskURL = manual
                ? "https://raw.githubusercontent.com/gaecoli/homebrew-tap/main/Casks/pulsebar.rb?t=\(Int(Date().timeIntervalSince1970))"
                : "https://raw.githubusercontent.com/gaecoli/homebrew-tap/main/Casks/pulsebar.rb"
            let (caskCode, caskText) = self.runStdoutProcess(
                path: "/usr/bin/curl",
                args: proxyArgs + ["-fsSL", "-m", "12", "-A", "PulseBar/\(self.currentVersion)", caskURL],
                timeoutSeconds: PulseBarPolicy.updateCheckTimeoutSec
            )
            if caskCode == 0 {
                for line in caskText.split(separator: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("version \""), let end = trimmed.dropFirst(9).firstIndex(of: "\"") {
                        let v = String(trimmed.dropFirst(9)[..<end]).trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                        if !v.isEmpty { detectedVer = v; detectedTag = "v\(v)" }
                    } else if trimmed.hasPrefix("sha256 \""), let end = trimmed.dropFirst(8).firstIndex(of: "\"") {
                        let s = String(trimmed.dropFirst(8)[..<end]).trimmingCharacters(in: .whitespaces)
                        if s.count == 64 { detectedSHA = s }
                    }
                }
            }

            // 2) Fallback: GitHub releases/latest HEAD redirect (zero API quota)
            if detectedVer == nil {
                let (code, finalURL) = self.runStdoutProcess(
                    path: "/usr/bin/curl",
                    args: proxyArgs + ["-fsSLI", "-m", "12", "-A", "PulseBar/\(self.currentVersion)", "-o", "/dev/null", "-w", "%{url_effective}", "https://github.com/gaecoli/pulsebar/releases/latest"],
                    timeoutSeconds: PulseBarPolicy.updateCheckTimeoutSec
                )
                if code == 0, let range = finalURL.range(of: "/releases/tag/") {
                    let tag = String(finalURL[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/ \n\r"))
                    let ver = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                    if !ver.isEmpty {
                        detectedTag = tag
                        detectedVer = ver
                    }
                }
            }

            guard let ver = detectedVer, let tag = detectedTag else {
                // Retry after short failure backoff rather than burning the full 6h update window
                self.lastUpdateCheck = Date().addingTimeInterval(-(self.autoUpdateCheckInterval - PulseBarPolicy.updateFailureBackoffSec))
                if manual { self.showToast(L("检查更新失败（请确认网络/代理）", "Update check failed (check network/proxy)")) }
                return
            }
            self.lastUpdateCheck = Date()
            UserDefaults.standard.set(self.lastUpdateCheck.timeIntervalSince1970, forKey: "PulseBarLastUpdateCheckAt")
            let zipURL = "https://github.com/gaecoli/pulsebar/releases/download/\(tag)/PulseBar-\(tag)-arm64.zip"
            DispatchQueue.main.async {
                self.latestVersion = ver
                self.updateAssetURL = zipURL
                self.expectedZipSHA256 = detectedSHA
                UserDefaults.standard.set(ver, forKey: "PulseBarLatestVersion")
                if WorkerIPC.isWorkerMode {
                    WorkerIPC.post(WorkerIPC.prefsChanged)
                }
                AppDelegate.sharedDelegate?.refreshStatusItemBadge()
                if manual {
                    if self.hasUpdate {
                        self.showToast(L("发现新版本 v\(ver)", "Update available: v\(ver)"))
                    } else {
                        self.showToast(L("已是最新 v\(self.currentVersion)", "Up to date (v\(self.currentVersion))"))
                    }
                } else if self.hasUpdate && self.notifiedVersion != ver {
                    self.notifiedVersion = ver
                    self.postUpdateNotification(version: ver)
                }
            }
        }
    }

    func postUpdateNotification(version: String) {
        bgQueue.async { [weak self] in
            let script = "display notification \"PulseBar v\(version) 已发布，点击菜单栏即可一键升级\" with title \"PulseBar 更新\""
            _ = self?.runQuickProcess(path: "/usr/bin/osascript", args: ["-e", script])
        }
    }

    func performSelfUpgrade() {
        guard !isUpdating else { return }
        guard confirmAction(L("升级 PulseBar？", "Upgrade PulseBar?"), detail: L("将下载更新、清理旧缓存并重新启动应用。", "Downloads the update, cleans old caches and restarts the app.")) else { return }
        isUpdating = true
        let targetVer = latestVersion ?? "latest"
        let zipURL = updateAssetURL
        showToast(L("正在升级至 v\(targetVer)…", "Upgrading to v\(targetVer)…"))
        updateQueue.async { [weak self] in
            guard let self else { return }
            let brewBin = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew")
                ? "/opt/homebrew/bin/brew" : "/usr/local/bin/brew"
            if FileManager.default.isExecutableFile(atPath: brewBin) {
                let (chk, _) = self.runQuickProcess(path: brewBin, args: ["list", "--cask", "pulsebar"], timeoutSeconds: 15.0)
                if chk == 0 {
                    _ = self.runQuickProcess(path: brewBin, args: ["update"], timeoutSeconds: PulseBarPolicy.upgradeProcessTimeoutSec)
                    let (upCode, _) = self.runQuickProcess(path: brewBin, args: ["upgrade", "--cask", "pulsebar"], timeoutSeconds: PulseBarPolicy.upgradeProcessTimeoutSec)
                    if upCode == 0 {
                        _ = self.runQuickProcess(path: brewBin, args: ["cleanup", "--prune=all", "pulsebar"], timeoutSeconds: 30.0)
                        _ = PulseBarHygiene.cleanup()
                        self.relaunchApp()
                        return
                    }
                }
            }
            guard let dl = zipURL, !dl.isEmpty else {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast(L("未找到安装包", "Installer package not found"))
                return
            }
            let expectedSHA = (self.expectedZipSHA256 ?? "").lowercased()
            let fm = FileManager.default
            let tmpDir = fm.temporaryDirectory.appendingPathComponent("pulsebar-upgrade-\(UUID().uuidString)", isDirectory: true)
            let zipURL = tmpDir.appendingPathComponent("PulseBar.zip")
            let outDir = tmpDir.appendingPathComponent("out", isDirectory: true)
            defer { try? fm.removeItem(at: tmpDir) }

            do {
                try fm.createDirectory(at: outDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast(L("创建临时目录失败", "Could not create temp folder"))
                return
            }

            // 1. Download via curl with explicit argument array and generous download timeout (zero shell interpolation)
            var curlArgs = ["-fsSL", "--max-time", "\(Int(PulseBarPolicy.upgradeProcessTimeoutSec))"]
            curlArgs.append(contentsOf: self.systemProxyCurlArgs())
            curlArgs.append(contentsOf: ["--", dl, "-o", zipURL.path])
            let (dlCode, _) = self.runQuickProcess(path: "/usr/bin/curl", args: curlArgs, timeoutSeconds: PulseBarPolicy.upgradeProcessTimeoutSec + 5.0)
            guard dlCode == 0, let zipData = try? Data(contentsOf: zipURL), !zipData.isEmpty else {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast(L("下载失败，请试 brew upgrade --cask gaecoli/tap/pulsebar", "Download failed — try brew upgrade --cask gaecoli/tap/pulsebar"))
                return
            }

            // 2. Verify SHA-256 strictly in-process with CryptoKit (fail closed on mismatch)
            if !expectedSHA.isEmpty {
                let actualSHA = SHA256.hash(data: zipData).map { String(format: "%02x", $0) }.joined()
                guard actualSHA == expectedSHA else {
                    DispatchQueue.main.async { self.isUpdating = false }
                    self.showToast(L("SHA-256 校验失败，已中止升级", "SHA-256 mismatch — upgrade aborted"))
                    return
                }
            }

            // 3. Extract via ditto with explicit arguments
            let (uzCode, _) = self.runQuickProcess(path: "/usr/bin/ditto", args: ["-xk", zipURL.path, outDir.path], timeoutSeconds: PulseBarPolicy.extractProcessTimeoutSec)
            let newAppURL = outDir.appendingPathComponent("PulseBar.app")
            let newBinURL = newAppURL.appendingPathComponent("Contents/MacOS/PulseBar")
            guard uzCode == 0, fm.isExecutableFile(atPath: newBinURL.path) else {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast(L("解压校验失败", "Archive extraction failed"))
                return
            }

            // 4. Clean legacy LaunchAgents directly without shell
            let uid = getuid()
            for label in ["com.peter.muse-monitor", "com.peter.muse-exporter", "com.peter.pulsebar", "dev.gaecoli.pulsebar"] {
                _ = self.runQuickProcess(path: "/bin/launchctl", args: ["bootout", "gui/\(uid)/\(label)"])
            }
            _ = self.runQuickProcess(path: "/usr/bin/pkill", args: ["-x", "pulsebar-daemon"])

            // 5. Replace /Applications/PulseBar.app safely
            let destURL = URL(fileURLWithPath: "/Applications/PulseBar.app")
            try? fm.removeItem(at: destURL)
            do {
                try fm.moveItem(at: newAppURL, to: destURL)
            } catch {
                DispatchQueue.main.async { self.isUpdating = false }
                self.showToast(L("替换应用失败，请检查权限", "Could not replace app bundle"))
                return
            }
            _ = self.runQuickProcess(path: "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", destURL.path])
            if fm.isWritableFile(atPath: "/opt/homebrew/bin") {
                let linkPath = "/opt/homebrew/bin/pulsebar"
                try? fm.removeItem(atPath: linkPath)
                try? fm.createSymbolicLink(atPath: linkPath, withDestinationPath: "/Applications/PulseBar.app/Contents/MacOS/PulseBar")
            }
            _ = PulseBarHygiene.cleanup()
            self.relaunchApp()
        }
    }

    func relaunchApp() {
        ledger.flushState(force: true)
        showToast(L("升级完成，正在重启…", "Upgrade complete — relaunching…"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if WorkerIPC.isWorkerMode {
                WorkerIPC.post(WorkerIPC.quitAll)
            }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-n", "/Applications/PulseBar.app"]
            try? proc.run()
            NSApplication.shared.terminate(nil)
        }
    }

    func sleepDisplay() {
        bgQueue.async { [weak self] in
            _ = self?.runQuickProcess(path: "/usr/bin/pmset", args: ["displaysleepnow"])
        }
    }

    var currentAITZ: (tz: String, locale: String, label: String) {
        if let info = summary?.network?.aiExitTZ, let tz = info.tz, !tz.isEmpty {
            let loc = info.locale ?? "en_US.UTF-8"
            let place = [info.country, info.city].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "·")
            return (tz, loc, place.isEmpty ? tz : "\(place) · \(tz)")
        }
        return ("America/Los_Angeles", "en_US.UTF-8", "US · America/Los_Angeles")
    }

    func toggleAutoGuardApp(_ app: AIAppOption) {
        if autoGuardedBundleIDs.contains(app.bundleID) {
            autoGuardedBundleIDs.remove(app.bundleID)
            UserDefaults.standard.set(Array(autoGuardedBundleIDs), forKey: "PulseBarAutoGuardBundleIDs")
            showToast(L("已取消对齐 \(app.name)", "Disabled auto-align for \(app.name)"))
        } else {
            autoGuardedBundleIDs.insert(app.bundleID)
            UserDefaults.standard.set(Array(autoGuardedBundleIDs), forKey: "PulseBarAutoGuardBundleIDs")
            showToast(L("已开启 \(app.name) 自动对齐", "Enabled auto-align for \(app.name)"))
        }
    }

    func isAppAutoGuarded(_ bundleID: String) -> Bool {
        autoGuardedBundleIDs.contains(bundleID)
    }

    struct AIAppOption: Identifiable, Hashable {
        let id: String
        let name: String
        let bundleID: String
        let appPath: String
    }

    func refreshInstalledAppsAsync(force: Bool = false) {
        if !force && !availableAIApps.isEmpty && Date().timeIntervalSince(lastAppsScan) < 120 {
            return
        }
        lastAppsScan = Date()
        let sessionGen = panelSessionGen
        let runningBIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let guarded = autoGuardedBundleIDs
        let selfBID = Bundle.main.bundleIdentifier ?? "dev.gaecoli.pulsebar"

        bgQueue.async { [weak self] in
            var found: [AIAppOption] = []
            autoreleasepool {
                let fm = FileManager.default
                let dirs = ["/Applications", (NSHomeDirectory() as NSString).appendingPathComponent("Applications")]
                var seenBID = Set<String>()
                for dir in dirs {
                    guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                    for item in items where item.hasSuffix(".app") {
                        autoreleasepool {
                            let appPath = (dir as NSString).appendingPathComponent(item)
                            let plistPath = (appPath as NSString).appendingPathComponent("Contents/Info.plist")
                            guard let dict = NSDictionary(contentsOfFile: plistPath),
                                  let bid = dict["CFBundleIdentifier"] as? String,
                                  !bid.isEmpty, bid != selfBID,
                                  seenBID.insert(bid).inserted else { return }
                            let rawName = (dict["CFBundleDisplayName"] as? String)
                                ?? (dict["CFBundleName"] as? String)
                                ?? String(item.dropLast(4))
                            found.append(AIAppOption(id: bid, name: String(rawName), bundleID: String(bid), appPath: appPath))
                        }
                    }
                }
            }
            found.sort { a, b in
                let ga = guarded.contains(a.bundleID), gb = guarded.contains(b.bundleID)
                if ga != gb { return ga }
                let ra = runningBIDs.contains(a.bundleID), rb = runningBIDs.contains(b.bundleID)
                if ra != rb { return ra }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
            DispatchQueue.main.async {
                guard let self, self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.availableAIApps = found
            }
        }
    }

    func launchIsolatedApp(_ app: AIAppOption) {
        let info = currentAITZ
        let safeTZ = info.tz.replacingOccurrences(of: "'", with: "")
        let safeLoc = info.locale.replacingOccurrences(of: "'", with: "")
        let targetURL = URL(fileURLWithPath: app.appPath).standardizedFileURL
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == app.bundleID || $0.bundleURL?.standardizedFileURL == targetURL
        }
        let wasRunning = !running.isEmpty
        if wasRunning {
            showToast(L("正在以 \(safeTZ) 重启 \(app.name)…", "Relaunching \(app.name) with \(safeTZ)…"))
            for r in running { r.terminate() }
        }
        appOpQueue.async { [weak self] in
            guard let self else { return }
            if wasRunning {
                for _ in 0..<35 {
                    if running.allSatisfy({ $0.isTerminated }) { break }
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }
            let (code, _) = self.runQuickProcess(
                path: "/usr/bin/open",
                args: ["--env", "TZ=\(safeTZ)", "--env", "LC_ALL=\(safeLoc)", "-a", app.appPath]
            )
            if code == 0 {
                self.showToast(wasRunning
                    ? L("已重启 \(app.name) (\(safeTZ))", "Relaunched \(app.name) (\(safeTZ))")
                    : L("已启动 \(app.name) (\(safeTZ))", "Launched \(app.name) (\(safeTZ))"))
            } else {
                self.showToast(L("启动 \(app.name) 失败", "Failed to launch \(app.name)"))
            }
        }
    }

    struct TerminalOption: Identifiable, Hashable {
        let id: String
        let name: String
        let appPath: String
    }

    var availableTerminals: [TerminalOption] {
        let candidates: [TerminalOption] = [
            TerminalOption(id: "cmux", name: "cmux", appPath: "/Applications/cmux.app"),
            TerminalOption(id: "iterm", name: "iTerm", appPath: "/Applications/iTerm.app"),
            TerminalOption(id: "ghostty", name: "Ghostty", appPath: "/Applications/Ghostty.app"),
            TerminalOption(id: "warp", name: "Warp", appPath: "/Applications/Warp.app"),
            TerminalOption(id: "wezterm", name: "WezTerm", appPath: "/Applications/WezTerm.app"),
            TerminalOption(id: "terminal", name: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app")
        ]
        return candidates.filter { FileManager.default.fileExists(atPath: $0.appPath) }
    }

    func launchIsolatedTerminal(appID: String? = nil) {
        let info = currentAITZ
        let chosenID = appID ?? availableTerminals.first?.id ?? "terminal"
        bgQueue.async { [weak self] in
            guard let self else { return }
            let safeTZ = info.tz.replacingOccurrences(of: "'", with: "")
            let safeLoc = info.locale.replacingOccurrences(of: "'", with: "")

            if chosenID == "cmux" {
                let cmuxBin = FileManager.default.fileExists(atPath: "/opt/homebrew/bin/cmux")
                    ? "/opt/homebrew/bin/cmux"
                    : "/Applications/cmux.app/Contents/Resources/bin/cmux"
                if FileManager.default.isExecutableFile(atPath: cmuxBin) {
                    let cmd = "export TZ='\(safeTZ)' LC_ALL='\(safeLoc)'; clear; echo '🦅 PulseBar 隔离终端 -> TZ='\"$TZ\"' ('\"$(date '+%Z %z')\"')'; echo ''"
                    let (code, _) = self.runQuickProcess(
                        path: cmuxBin,
                        args: ["new-workspace", "--name", "隔离 (\(safeTZ))", "--focus", "true", "--command", cmd]
                    )
                    if code == 0 {
                        _ = self.runQuickProcess(path: "/usr/bin/open", args: ["-a", "cmux"])
                        self.showToast(L("已打开 cmux (\(safeTZ))", "Opened cmux (\(safeTZ))"))
                        return
                    }
                }
            }

            let dir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/PulseBar", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let cmdURL = dir.appendingPathComponent("isolated-\(Int(Date().timeIntervalSince1970)).command")
            let body = """
            #!/bin/zsh
            export TZ='\(safeTZ)'
            export LC_ALL='\(safeLoc)'
            rm -f "$0"
            clear
            echo "🦅 PulseBar 隔离终端 -> TZ=$TZ ($(date '+%Z %z'))"
            echo ""
            exec /bin/zsh -i
            """
            do {
                try body.write(to: cmdURL, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cmdURL.path)
                let appName: String
                switch chosenID {
                case "iterm": appName = "iTerm"
                case "ghostty": appName = "Ghostty"
                case "warp": appName = "Warp"
                case "wezterm": appName = "WezTerm"
                case "cmux": appName = "cmux"
                default: appName = "Terminal"
                }
                let (code, _) = self.runQuickProcess(path: "/usr/bin/open", args: ["-a", appName, cmdURL.path])
                self.showToast(code == 0
                    ? L("已打开 \(appName) (\(safeTZ))", "Opened \(appName) (\(safeTZ))")
                    : L("打开 \(appName) 失败", "Failed to open \(appName)"))
            } catch {
                self.showToast(L("创建终端脚本失败", "Failed to create terminal script"))
            }
        }
    }

    func launchIsolatedChrome() {
        let info = currentAITZ
        let safeTZ = info.tz.replacingOccurrences(of: "'", with: "")
        let safeLoc = info.locale.replacingOccurrences(of: "'", with: "")
        let lang = safeLoc.components(separatedBy: ".").first?.replacingOccurrences(of: "_", with: "-") ?? "en-US"
        let profileDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/PulseBar/ai-chrome-profile").path
        let extDir = Bundle.main.resourceURL?.appendingPathComponent("chrome-ext").path ?? ""
        bgQueue.async { [weak self] in
            guard let self else { return }
            _ = ChromeShieldService.installNativeHostManifests()
            let fm = FileManager.default
            for rel in ["Default/Cache", "Default/Code Cache", "Default/GPUCache", "Default/Service Worker/CacheStorage", "GrShaderCache", "GraphiteDawnCache", "ShaderCache"] {
                try? fm.removeItem(atPath: (profileDir as NSString).appendingPathComponent(rel))
            }
            var args = [
                "--env", "TZ=\(safeTZ)",
                "--env", "LC_ALL=\(safeLoc)",
                "-na", "Google Chrome",
                "--args",
                "--user-data-dir=\(profileDir)",
                "--lang=\(lang)",
                "--disk-cache-size=10485760",
                "--media-cache-size=1048576"
            ]
            if !extDir.isEmpty && fm.fileExists(atPath: extDir) {
                args.append("--load-extension=\(extDir)")
            }
            let (code, _) = self.runQuickProcess(path: "/usr/bin/open", args: args)
            let shield = ChromeShieldService.status()
            DispatchQueue.main.async {
                self.chromeShieldStatus = shield
            }
            self.showToast(code == 0 ? L("已启动隔离浏览器 (\(safeTZ))", "Launched isolated browser (\(safeTZ))") : L("启动浏览器失败", "Failed to launch browser"))
        }
    }

    func installChromeShieldSync() {
        bgQueue.async { [weak self] in
            guard let self else { return }
            let browsers = ChromeShieldService.installNativeHostManifests()
            let shield = ChromeShieldService.status()
            let parsed = self.ledger.runDiagnostics()
            DispatchQueue.main.async {
                self.chromeShieldStatus = shield
                self.doctorLines = parsed
                if browsers.isEmpty {
                    self.showToast(L("安装 0 端口联动失败", "Failed to install Native Messaging host"))
                } else {
                    self.showToast(L("已启用 0 端口联动（\(browsers.joined(separator: " / "))）", "Native Messaging enabled (\(browsers.joined(separator: ", ")))"))
                }
            }
        }
    }

    func revealChromeExtensionFolder() {
        bgQueue.async { [weak self] in
            guard let self else { return }
            _ = ChromeShieldService.installNativeHostManifests()
            let shield = ChromeShieldService.status()
            DispatchQueue.main.async {
                self.chromeShieldStatus = shield
                if let dir = shield.extensionPath {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: dir)
                    self.showToast(L("已在 Finder 打开扩展目录，可在 chrome://extensions 加载", "Opened chrome-ext folder — load unpacked in chrome://extensions"))
                } else {
                    self.showToast(L("未找到内置扩展目录", "Bundled chrome-ext folder not found"))
                }
            }
        }
    }
}
