import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension MonitorStore {
    func openMaintenanceTab(_ tab: MonitorTab = .clean) {
        selectedTab = tab
        refreshMaintenance(force: false)
    }

    // 5-second throttled lazy loader: checks throttle before launching redundant tab scans
    func refreshMaintenance(force: Bool = false) {
        let now = Date()
        let withinThrottle = !force && now.timeIntervalSince(lastMaintenanceScan) < PulseBarPolicy.maintenanceThrottleSec
        if withinThrottle {
            // Still ensure current tab's primary list isn't empty on tab switch inside the 5s window
            if selectedTab == .uninstall && installedAppsForUninstall.isEmpty {
                refreshUninstallApps(force: false)
            } else if selectedTab == .clean {
                if purgeArtifacts.isEmpty { refreshPurgeArtifacts(force: false) }
                if diskAnalysis == nil {
                    scanDiskSpace(path: lastDiskPath, force: false)
                    prewarmQuickDiskScopes()
                }
            } else if selectedTab == .startup && listeningPorts.isEmpty && !isScanningPorts {
                refreshListeningPorts()
            }
            if !doctorLines.isEmpty && analyzeReport != nil { return }
        }

        if selectedTab == .uninstall || force {
            refreshUninstallApps(force: force)
        }
        if selectedTab == .clean || force {
            refreshPurgeArtifacts(force: force)
            if force || diskAnalysis == nil {
                scanDiskSpace(path: diskAnalysis?.rootPath ?? lastDiskPath, force: force)
                prewarmQuickDiskScopes()
            }
        }
        if selectedTab == .startup && listeningPorts.isEmpty && !isScanningPorts {
            refreshListeningPorts()
        }
        lastMaintenanceScan = now
        let sessionGen = panelSessionGen
        bgQueue.async { [weak self] in
            guard let self, self.isPanelVisibleThreadSafe else { return }
            _ = self.ledger.scanIncremental()
            let parsed = self.ledger.runDiagnostics()
            let analysis = PulseBarHygiene.analyze()
            let startups = PulseBarSystemOps.listStartupItems(includeSystemAgents: false)
            let shield = ChromeShieldService.status()
            DispatchQueue.main.async {
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.doctorLines = parsed
                self.analyzeReport = analysis
                self.startupItems = startups
                self.chromeShieldStatus = shield
                self.hasCompletedInitialMaintenance = true
            }
        }
    }

    func scanDiskSpace(path: String, force: Bool = false) {
        let target = (path as NSString).standardizingPath
        lastDiskPath = target
        let sessionGen = panelSessionGen
        diskLock.lock()
        diskScanGen &+= 1
        let myGen = diskScanGen
        let cached = !force ? diskCache[target] : nil
        diskLock.unlock()

        // Instant 0ms switch when directory was scanned within diskCacheTTLSec
        if let cached, Date().timeIntervalSince(cached.ts) < PulseBarPolicy.diskCacheTTLSec {
            DispatchQueue.main.async {
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.diskLock.lock()
                let isCurrent = (self.diskScanGen == myGen)
                self.diskLock.unlock()
                guard isCurrent else { return }
                self.diskAnalysis = cached.report
                self.isScanningDisk = false
            }
            return
        }

        // Phase 0 (<0.5ms): Instantly render the target directory listing (Mole live_scan UX)
        let shallow = PulseBarDiskAnalyzer.quickListDirectory(target)
        DispatchQueue.main.async {
            guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
            self.diskLock.lock()
            let isCurrent = (self.diskScanGen == myGen)
            self.diskLock.unlock()
            guard isCurrent else { return }
            self.diskAnalysis = shallow
            self.isScanningDisk = !shallow.isFinal
        }
        if shallow.isFinal {
            diskLock.lock()
            if self.diskScanGen == myGen && self.isPanelVisibleThreadSafe {
                diskCache[target] = (shallow, Date())
            }
            diskLock.unlock()
            return
        }

        // Phase 1: Stream multi-core POSIX directory sizes without blocking UI
        final class WeakStoreBox: @unchecked Sendable {
            weak var store: MonitorStore?
            init(_ s: MonitorStore) { self.store = s }
        }
        let storeBox = WeakStoreBox(self)
        diskQueue.async { [weak self] in
            guard let self else { return }
            let isCancelledCheck: @Sendable () -> Bool = {
                guard let s = storeBox.store else { return true }
                s.diskLock.lock()
                let cancelled = (s.diskScanGen != myGen)
                s.diskLock.unlock()
                return cancelled
            }
            let report = PulseBarDiskAnalyzer.scanDirectory(
                target,
                isCancelled: isCancelledCheck,
                onProgress: { partial in
                    guard !isCancelledCheck() else { return }
                    DispatchQueue.main.async {
                        guard let s = storeBox.store, s.visiblePanels > 0, s.panelSessionGen == sessionGen, !isCancelledCheck() else { return }
                        s.diskAnalysis = partial
                    }
                }
            )
            self.diskLock.lock()
            let stillCurrent = (self.diskScanGen == myGen) && report.isFinal && self.isPanelVisibleThreadSafe
            if stillCurrent {
                if self.diskCache.count >= PulseBarPolicy.diskCacheMaxEntries {
                    if let oldestKey = self.diskCache.min(by: { $0.value.ts < $1.value.ts })?.key {
                        self.diskCache.removeValue(forKey: oldestKey)
                    }
                }
                self.diskCache[target] = (report, Date())
            }
            self.diskLock.unlock()
            guard stillCurrent else { return }
            DispatchQueue.main.async {
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen, !isCancelledCheck() else { return }
                self.diskAnalysis = report
                self.isScanningDisk = false
            }
        }
    }

    func prewarmQuickDiskScopes() {
        // Lightweight single-flight prewarm only for /Applications; bound to diskScanGen with atomic check-and-insert.
        diskLock.lock()
        if isPrewarmingDisk {
            diskLock.unlock()
            return
        }
        isPrewarmingDisk = true
        let myGen = diskScanGen
        diskLock.unlock()
        final class WeakBox: @unchecked Sendable {
            weak var store: MonitorStore?
            init(_ s: MonitorStore) { self.store = s }
        }
        let box = WeakBox(self)
        let scopes = ["/Applications"]
        bgQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            defer {
                if let s = box.store {
                    s.diskLock.lock()
                    s.isPrewarmingDisk = false
                    s.diskLock.unlock()
                }
            }
            guard let self, self.isPanelVisibleThreadSafe else { return }
            let isCancelledCheck: @Sendable () -> Bool = {
                guard let s = box.store, s.isPanelVisibleThreadSafe else { return true }
                s.diskLock.lock()
                let cancelled = (s.diskScanGen != myGen)
                s.diskLock.unlock()
                return cancelled
            }
            for raw in scopes {
                if isCancelledCheck() { return }
                let std = (raw as NSString).standardizingPath
                self.diskLock.lock()
                let hasFresh = self.diskCache[std].map { Date().timeIntervalSince($0.ts) < PulseBarPolicy.diskCacheTTLSec } ?? false
                self.diskLock.unlock()
                if hasFresh { continue }
                let rep = PulseBarDiskAnalyzer.scanDirectory(std, isCancelled: isCancelledCheck)
                if rep.isFinal {
                    self.diskLock.lock()
                    let stillValid = (self.diskScanGen == myGen) && self.isPanelVisibleThreadSafe
                    if stillValid {
                        if self.diskCache.count >= PulseBarPolicy.diskCacheMaxEntries {
                            if let oldestKey = self.diskCache.min(by: { $0.value.ts < $1.value.ts })?.key {
                                self.diskCache.removeValue(forKey: oldestKey)
                            }
                        }
                        self.diskCache[std] = (rep, Date())
                    }
                    self.diskLock.unlock()
                }
            }
        }
    }

    func trashDiskEntry(_ entry: PulseBarDiskAnalyzer.Entry) {
        guard !isMaintaining else { return }
        isMaintaining = true
        let sessionGen = panelSessionGen
        let curRoot = diskAnalysis?.rootPath ?? NSHomeDirectory()
        diskQueue.async { [weak self] in
            guard let self else { return }
            let res = PulseBarDiskAnalyzer.trashEntry(entry)
            let stillSameSession = (self.panelSessionGen == sessionGen)
            if stillSameSession {
                self.diskLock.lock()
                self.diskCache.removeAll()
                self.diskLock.unlock()
            }
            let updated = PulseBarDiskAnalyzer.scanDirectory(curRoot)
            let analysis = PulseBarHygiene.analyze()
            self.diskLock.lock()
            if self.isPanelVisibleThreadSafe && self.panelSessionGen == sessionGen {
                self.diskCache[curRoot] = (updated, Date())
            }
            self.diskLock.unlock()
            DispatchQueue.main.async {
                self.isMaintaining = false
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.diskAnalysis = updated
                self.analyzeReport = analysis
                self.showToast(res.message)
            }
        }
    }

    func refreshUninstallApps(force: Bool = false) {
        guard !isScanningApps else { return }
        if !force && !installedAppsForUninstall.isEmpty && Date().timeIntervalSince(lastUninstallScan) < PulseBarPolicy.uninstallCacheTTLSec {
            return
        }
        isScanningApps = true
        lastUninstallScan = Date()
        let sessionGen = panelSessionGen
        let runningBIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        bgQueue.async { [weak self] in
            let list = PulseBarUninstaller.listInstalledApps(runningBundleIDs: runningBIDs)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.panelSessionGen == sessionGen { self.isScanningApps = false }
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.installedAppsForUninstall = list
            }
        }
    }

    func uninstallApp(_ app: PulseBarUninstaller.InstalledApp, includeLeftovers: Bool = true) {
        uninstallApps([app], includeLeftovers: includeLeftovers)
    }

    func uninstallApps(_ apps: [PulseBarUninstaller.InstalledApp], includeLeftovers: Bool = true) {
        let targets = apps.filter(\.isRemovable)
        guard !isMaintaining, !targets.isEmpty else { return }
        isMaintaining = true
        let sessionGen = panelSessionGen
        let targetPaths = Set(targets.map { URL(fileURLWithPath: $0.appPath).standardizedFileURL.path })
        let running = NSWorkspace.shared.runningApplications.filter {
            guard let path = $0.bundleURL?.standardizedFileURL.path else { return false }
            return targetPaths.contains(path)
        }
        if !running.isEmpty {
            let label = targets.count == 1 ? targets[0].name : L("\(running.count) 个运行中的应用", "\(running.count) running apps")
            showToast(L("正在关闭 \(label)…", "Quitting \(label)…"))
            for r in running { r.terminate() }
        }
        appOpQueue.async { [weak self] in
            guard let self else { return }
            if !running.isEmpty {
                for _ in 0..<25 {
                    if running.allSatisfy({ $0.isTerminated }) { break }
                    Thread.sleep(forTimeInterval: 0.1)
                }
            }
            let runningBIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            let blocked = targets.filter { runningBIDs.contains($0.bundleID) }
            let ready = targets.filter { !runningBIDs.contains($0.bundleID) }
            let batch = ready.isEmpty ? (okCount: 0, reclaimedBytes: Int64(0), message: "") : PulseBarUninstaller.uninstallBatch(apps: ready, includeLeftovers: includeLeftovers)
            let message = blocked.isEmpty ? batch.message : [batch.message, L("仍在运行，未卸载：\(blocked.map(\.name).joined(separator: "、"))", "Still running; not removed: \(blocked.map(\.name).joined(separator: ", "))")].filter { !$0.isEmpty }.joined(separator: "；")
            let updated = PulseBarUninstaller.listInstalledApps(runningBundleIDs: runningBIDs)
            DispatchQueue.main.async {
                self.isMaintaining = false
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.installedAppsForUninstall = updated
                self.showToast(message)
            }
        }
    }

    func refreshPurgeArtifacts(force: Bool = false) {
        guard !isScanningPurge else { return }
        if !force && !purgeArtifacts.isEmpty { return }
        isScanningPurge = true
        let sessionGen = panelSessionGen
        bgQueue.async { [weak self] in
            let list = PulseBarPurge.scan()
            DispatchQueue.main.async {
                guard let self else { return }
                if self.panelSessionGen == sessionGen { self.isScanningPurge = false }
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.purgeArtifacts = list
            }
        }
    }

    func purgeArtifactsAction(_ items: [PulseBarPurge.Artifact]) {
        guard confirmAction(L("清理 \(items.count) 项构建产物？", "Clean \(items.count) build artifacts?"), detail: L("项目可能需要重新构建或下载依赖。", "Projects may need to rebuild or download dependencies.")) else { return }
        guard !isMaintaining, !items.isEmpty else { return }
        isMaintaining = true
        let sessionGen = panelSessionGen
        bgQueue.async { [weak self] in
            guard let self else { return }
            let rep = PulseBarPurge.purge(artifacts: items, dryRun: false)
            let updated = PulseBarPurge.scan()
            DispatchQueue.main.async {
                self.isMaintaining = false
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.purgeArtifacts = updated
                self.showToast(rep.message)
            }
        }
    }

    func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        DispatchQueue.main.async {
            if FileManager.default.fileExists(atPath: path) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                self.showToast(L("路径不存在", "Path not found"))
            }
        }
    }

    func openInTerminal(path: String) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
            showToast(L("路径不存在", "Path not found"))
            return
        }
        let dirURL = isDir.boolValue ? URL(fileURLWithPath: path) : URL(fileURLWithPath: path).deletingLastPathComponent()
        let termURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let cfg = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([dirURL], withApplicationAt: termURL, configuration: cfg) { _, err in
            if err != nil {
                DispatchQueue.main.async {
                    self.showToast(L("无法打开终端", "Could not open Terminal"))
                }
            }
        }
    }

    func copyAIUsageMarkdown() {
        guard !ledger.ledgerRecoveryBlocked else {
            showToast(ledger.ledgerUnavailabilityError
                      ?? L("账本恢复受阻，已取消复制", "Ledger recovery blocked; copy cancelled"))
            return
        }
        let md = ledger.exportUsageMarkdown()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(md, forType: .string)
        showToast(L("已复制 AI 用量 Markdown", "Copied AI usage Markdown"))
    }

    func refreshMemoryBreakdown() {
        memBreakdown = machService.sampleMemoryBreakdown()
    }

    func refreshComputeBreakdown() {
        computeBreakdown = machService.sampleComputeBreakdown()
    }

    func refreshLocalNetworkInfo() {
        localNetInfo = machService.sampleLocalNetwork()
    }

    func refreshDuplicateFiles() {
        guard !isScanningDuplicates else { return }
        isScanningDuplicates = true
        let sessionGen = panelSessionGen
        let root = diskAnalysis?.rootPath ?? lastDiskPath
        diskQueue.async { [weak self] in
            let groups = PulseBarDiskAnalyzer.scanDuplicateFiles(root: root)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.panelSessionGen == sessionGen { self.isScanningDuplicates = false }
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.duplicateGroups = groups
            }
        }
    }

    func refreshLargeFiles() {
        guard !isScanningLargeFiles else { return }
        isScanningLargeFiles = true
        let sessionGen = panelSessionGen
        let root = diskAnalysis?.rootPath ?? lastDiskPath
        diskQueue.async { [weak self] in
            let files = PulseBarDiskAnalyzer.scanTopLargeFiles(root: root)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.panelSessionGen == sessionGen { self.isScanningLargeFiles = false }
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.largeFiles = files
            }
        }
    }

    func refreshListeningPorts() {
        guard !isScanningPorts else { return }
        isScanningPorts = true
        let sessionGen = panelSessionGen
        bgQueue.async { [weak self] in
            let ports = PulseBarSystemOps.listListeningPorts()
            DispatchQueue.main.async {
                guard let self else { return }
                if self.panelSessionGen == sessionGen { self.isScanningPorts = false }
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.listeningPorts = ports
            }
        }
    }

    func stopListeningPort(_ port: PulseBarSystemOps.ListeningPort) {
        guard confirmAction(L("停止 \(port.process)（端口 \(port.port)）？", "Stop \(port.process) on port \(port.port)?"), detail: L("连接将中断，未保存的工作可能丢失。", "Connections will close and unsaved changes may be lost.")) else { return }
        guard stoppingPortIDs.insert(port.id).inserted else { return }
        let sessionGen = panelSessionGen
        appOpQueue.async { [weak self] in
            defer {
                DispatchQueue.main.async {
                    self?.stoppingPortIDs.remove(port.id)
                }
            }
            guard let self else { return }
            let ok = PulseBarSystemOps.stopListeningPort(
                pid: port.pid,
                expectedProcess: port.process,
                expectedPort: port.port,
                expectedStartTimeSec: port.startTimeSec
            )
            if ok {
                self.showToast(L("已终止 \(port.process) (:\(port.port))", "Stopped \(port.process) (:\(port.port))"))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self, self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                    self.refreshListeningPorts()
                }
            } else {
                self.showToast(L("无法终止 PID \(port.pid)（进程已变化或需权限）", "Could not stop PID \(port.pid) (changed or requires privileges)"))
            }
        }
    }

    func exportAIUsageCSV() {
        guard !ledger.ledgerRecoveryBlocked else {
            showToast(ledger.ledgerUnavailabilityError
                      ?? L("账本恢复受阻，已取消导出", "Ledger recovery blocked; export cancelled"))
            return
        }
        let csv = ledger.exportUsageCSV()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "pulsebar-ai-usage.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                DispatchQueue.main.async {
                    self.showToast(L("已导出 AI 用量 CSV", "Exported AI usage CSV"))
                }
            } catch {
                DispatchQueue.main.async {
                    self.showToast(L("导出失败", "Export failed"))
                }
            }
        }
    }

    func runSafeClean(includeInstallers: Bool) {
        if includeInstallers && !confirmAction(L("清理缓存及安装包？", "Clean caches and installers?"), detail: L("将清理缓存、推出空闲镜像，并将下载目录内的安装包移入废纸篓。", "Cleans caches, ejects idle images and moves installers from Downloads to Trash.")) { return }
        guard !isMaintaining else { return }
        isMaintaining = true
        let sessionGen = panelSessionGen
        bgQueue.async { [weak self] in
            guard let self else { return }
            let report = PulseBarHygiene.cleanup(
                includeSystem: true,
                includeInstallers: includeInstallers,
                dryRun: false
            )
            let analysis = PulseBarHygiene.analyze()
            let parsed = self.ledger.runDiagnostics()
            DispatchQueue.main.async {
                self.isMaintaining = false
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.analyzeReport = analysis
                self.doctorLines = parsed
                if let err = report.whitelistError {
                    self.showToast(L("清理中止：\(err)", "Cleanup aborted: \(err)"))
                } else if report.removedCount == 0 {
                    if report.skippedMounted.isEmpty {
                        self.showToast(L("已经很干净了", "Already clean"))
                    } else {
                        let names = report.skippedMounted.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
                        self.showToast(L("镜像正在使用无法推出：\(names)", "Disk image in use, cannot eject: \(names)"))
                    }
                } else if report.ejectedCount > 0 {
                    self.showToast(L("已自动推出 \(report.ejectedCount) 个镜像并清理 \(report.removedCount) 项 (\(PulseBarHygiene.fmtBytes(report.reclaimedBytes)))", "Ejected \(report.ejectedCount) images and cleaned \(report.removedCount) items (\(PulseBarHygiene.fmtBytes(report.reclaimedBytes)))"))
                } else {
                    let verb = report.trashedCount > 0 ? L("已清理/移入废纸篓", "Cleaned / trashed") : L("已清理", "Cleaned")
                    self.showToast("\(verb) \(report.removedCount) \(L("项", "items")) (\(PulseBarHygiene.fmtBytes(report.reclaimedBytes)))")
                }
            }
        }
    }

    func runOptimize() {
        guard confirmAction(L("执行系统优化？", "Optimize the system?"), detail: L("将清理旧缓存并刷新 DNS 和快速查看缓存。", "Removes old caches and refreshes DNS and Quick Look.")) else { return }
        guard !isMaintaining else { return }
        isMaintaining = true
        let sessionGen = panelSessionGen
        bgQueue.async { [weak self] in
            guard let self else { return }
            let report = PulseBarSystemOps.optimize(dryRun: false)
            let parsed = self.ledger.runDiagnostics()
            let analysis = PulseBarHygiene.analyze()
            let failed = report.steps.filter { !$0.ok }.count
            DispatchQueue.main.async {
                self.isMaintaining = false
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.doctorLines = parsed
                self.analyzeReport = analysis
                self.showToast(failed == 0
                    ? L("系统优化完成 (\(report.steps.count) 项)", "Optimization complete (\(report.steps.count) steps)")
                    : L("优化完成，\(failed) 项跳过", "Optimization complete, \(failed) skipped"))
            }
        }
    }

    func toggleStartupItem(_ item: PulseBarSystemOps.StartupItem) {
        guard confirmAction(L("更改启动项状态？", "Change startup item?"), detail: L("此操作会更改服务的自动启动设置。", "This changes whether the service starts automatically.")) else { return }
        guard !isMaintaining else { return }
        isMaintaining = true
        let sessionGen = panelSessionGen
        bgQueue.async { [weak self] in
            guard let self else { return }
            let res = PulseBarSystemOps.setStartupItemEnabled(item, enabled: !item.enabled)
            let list = PulseBarSystemOps.listStartupItems(includeSystemAgents: false)
            DispatchQueue.main.async {
                self.isMaintaining = false
                guard self.visiblePanels > 0, self.panelSessionGen == sessionGen else { return }
                self.startupItems = list
                self.showToast(res.message)
            }
        }
    }

}
