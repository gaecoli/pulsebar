import SwiftUI
import AppKit

// Lightweight bounded icon cache (~16KB per 32pt icon, cleared on panel hide for zero idle RSS).
enum AppIconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 48
        return c
    }()

    static func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let raw = NSWorkspace.shared.icon(forFile: path)
        let target = NSSize(width: 32, height: 32)
        let resized = NSImage(size: target, flipped: false) { rect in
            raw.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        cache.setObject(resized, forKey: key)
        return resized
    }

    static func clear() {
        cache.removeAllObjects()
    }
}
import AppKit

extension PopoverView {
    // MARK: - 3 Dedicated Top-Level Mole Stages (清理优化 / 软件卸载 / 启动与自检)

    var cleanOptimizeStage: some View {
        VStack(spacing: DS.Spacing.md) {
            maintenanceHeroCard
            maintenanceDiskAnalyzerCard
            maintenanceLargeFilesCard
            maintenanceCleanCard
            maintenancePurgeCard
        }
    }

    var uninstallStage: some View {
        VStack(spacing: 8) {
            maintenanceUninstallCard
        }
    }

    var startupDoctorStage: some View {
        VStack(spacing: 8) {
            maintenanceStartupCard
            maintenancePortsCard
            maintenanceDoctorCard
        }
    }

    // MARK: - 1. 健康分 + 4 格一键操作栏

    private var maintenanceHeroCard: some View {
        let hs = store.healthScore
        let scoreColor: Color = hs.score >= 85 ? DS.Palette.success : (hs.score >= 65 ? DS.Palette.warning : DS.Palette.danger)
        let warns = store.doctorLines.filter { !$0.ok }.count
        let safeBytes = store.analyzeReport?.safeCleanBytes ?? 0
        let instBytes = store.analyzeReport?.installerBytes ?? 0
        let purgeBytes = store.purgeArtifacts.reduce(Int64(0)) { $0 + $1.bytes }

        return LiquidGlassCard(padding: 11) {
            VStack(spacing: 9) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .stroke(scoreColor.opacity(0.2), lineWidth: 5)
                            .frame(width: 50, height: 50)
                        Circle()
                            .trim(from: 0, to: CGFloat(hs.score) / 100.0)
                            .stroke(scoreColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 50, height: 50)
                        Text("\(hs.score)")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundStyle(scoreColor)
                    }

                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 6) {
                            Text(L("系统健康分", "Health Score"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(hs.label)
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(scoreColor.opacity(0.16), in: Capsule())
                                .foregroundStyle(scoreColor)
                        }
                        Text(warns == 0 ? L("9 项自检全绿 · 内存与存储状态良好 · 0 后台守护", "All checks passed · Memory & storage healthy · 0 daemons") : L("发现 \(warns) 项自检告警，建议立即处理", "\(warns) warning(s) detected — review recommended"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Button {
                        store.refreshMaintenance(force: true)
                    } label: {
                        Label(L("全量刷新", "Rescan"), systemImage: "arrow.clockwise")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.09), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(L("重新扫描清理项、项目产物、已装软件与启动项 (⌘R)", "Rescan caches, artifacts, apps, and login items (⌘R)"))
                }

                HStack(spacing: 6) {
                    Button {
                        store.runOptimize()
                    } label: {
                        Label(store.isMaintaining ? L("优化中…", "Optimizing…") : L("一键优化", "Optimize"), systemImage: "wand.and.stars")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background(DS.Palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.accent.opacity(0.26), lineWidth: 0.6))
                            .foregroundStyle(DS.Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMaintaining)
                    .help(L("免 sudo 安全优化：清理旧残留 + 刷新 DNS/Surge + QuickLook 缩略图 + 堆内存回收", "No-sudo optimize: clean stale caches + flush DNS + refresh QuickLook + reclaim memory"))

                    Button {
                        confirmCleanCaches = true
                    } label: {
                        let txt = safeBytes > 0 ? L("清理 \(PulseBarHygiene.fmtBytes(safeBytes))", "Clean \(PulseBarHygiene.fmtBytes(safeBytes))") : L("清理缓存", "Clean Caches")
                        Label(txt, systemImage: "trash")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .foregroundStyle(safeBytes > 0 ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMaintaining || safeBytes == 0)
                    .confirmationDialog(
                        L("确认清理 \(PulseBarHygiene.fmtBytes(safeBytes)) 安全缓存？", "Clean \(PulseBarHygiene.fmtBytes(safeBytes)) of safe caches?"),
                        isPresented: $confirmCleanCaches,
                        titleVisibility: .visible
                    ) {
                        Button(L("立即清理", "Clean Now"), role: .destructive) {
                            store.runSafeClean(includeInstallers: false)
                        }
                        Button(L("取消", "Cancel"), role: .cancel) {}
                    }

                    Button {
                        store.runSafeClean(includeInstallers: true)
                    } label: {
                        let txt = instBytes > 0 ? L("清安装包 (\(PulseBarHygiene.fmtBytes(instBytes)))", "Installers (\(PulseBarHygiene.fmtBytes(instBytes)))") : L("无安装包", "No Installers")
                        Label(txt, systemImage: "arrow.up.trash")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background((instBytes > 0 ? Color.orange.opacity(0.18) : Color.white.opacity(0.08)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .foregroundStyle(instBytes > 0 ? .orange : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMaintaining || instBytes == 0)
                    .help(L("将 ~/Downloads/*.{dmg,pkg,iso} 移入废纸篓（闲置已挂载 DMG 会先自动推出）", "Move ~/Downloads/*.{dmg,pkg,iso} to Trash (unmounts idle DMGs first)"))

                    Button {
                        store.purgeArtifactsAction(store.purgeArtifacts)
                    } label: {
                        let txt = purgeBytes > 0 ? L("清产物 (\(PulseBarHygiene.fmtBytes(purgeBytes)))", "Purge (\(PulseBarHygiene.fmtBytes(purgeBytes)))") : L("项目干净", "Projects Clean")
                        Label(txt, systemImage: "shippingbox")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6.5)
                            .background((purgeBytes > 0 ? DS.Palette.indigo.opacity(0.12) : DS.Palette.surfaceSubtle), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .foregroundStyle(purgeBytes > 0 ? DS.Palette.indigo : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMaintaining || purgeBytes == 0)
                    .help(L("将可重建的项目构建产物移入废纸篓（node_modules / target / .build / dist）", "Move rebuildable build artifacts to Trash (node_modules / target / .build / dist)"))
                }
            }
        }
    }

    // MARK: - 1B. 磁盘空间透视（类 Mole / DaisyDisk 交互式目录与大文件分析）

    private func breadcrumbSegments(for path: String, home: String) -> [(label: String, path: String)] {
        let stdHome = (home as NSString).standardizingPath
        let stdPath = (path as NSString).standardizingPath
        var segs: [(String, String)] = []
        if stdPath == stdHome {
            return [("~", stdHome)]
        }
        if stdPath.hasPrefix(stdHome + "/") {
            segs.append(("~", stdHome))
            let rel = String(stdPath.dropFirst(stdHome.count + 1))
            var acc = stdHome
            for part in rel.split(separator: "/") {
                acc += "/\(part)"
                segs.append((String(part), acc))
            }
            return segs
        }
        var acc = ""
        for part in stdPath.split(separator: "/") {
            acc += "/\(part)"
            segs.append((String(part), acc))
        }
        return segs.isEmpty ? [("/", "/")] : segs
    }

    private var maintenanceDiskAnalyzerCard: some View {
        let home = NSHomeDirectory()
        let quickScopes: [(label: String, path: String)] = [
            (L("主目录", "Home"), home),
            (L("下载", "Downloads"), "\(home)/Downloads"),
            (L("桌面", "Desktop"), "\(home)/Desktop"),
            (L("资源库", "Library"), "\(home)/Library"),
            (L("应用", "Apps"), "/Applications")
        ]
        let rep = store.diskAnalysis
        let curPath = rep?.rootPath ?? home
        let crumbs = breadcrumbSegments(for: curPath, home: home)
        let canGoUp = curPath != "/" && curPath != home && curPath != "/Applications"
        let maxBytes = max(rep?.entries.first?.bytes ?? 1, 1)

        return LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: "chart.pie.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                    Text(L("磁盘空间透视", "Disk Lens"))
                        .font(DS.Typography.sectionTitle)
                    if let rep, rep.totalBytes > 0 {
                        Text("\(PulseBarHygiene.fmtBytes(rep.totalBytes)) · \(rep.elapsedMs)ms")
                            .font(DS.Typography.meta)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if store.isScanningDisk {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Spacer()
                    if canGoUp {
                        Button {
                            let parent = (curPath as NSString).deletingLastPathComponent
                            store.scanDiskSpace(path: parent.isEmpty ? home : parent)
                        } label: {
                            Label(L("上一级", "Up"), systemImage: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DS.Palette.accent)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(DS.Palette.accent.opacity(0.12), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        store.revealInFinder(path: curPath)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(DS.Palette.surfaceSubtle, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L("在 Finder 中打开当前目录", "Open current folder in Finder"))
                }

                // Quick-jump scope chips (generous, easy-to-hit pills)
                HStack(spacing: 6) {
                    ForEach(quickScopes, id: \.path) { sc in
                        let active = curPath == (sc.path as NSString).standardizingPath
                        Button {
                            store.scanDiskSpace(path: sc.path)
                        } label: {
                            Text(sc.label)
                                .font(.system(size: 11, weight: active ? .semibold : .medium))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5.5)
                                .background(active ? DS.Palette.accent.opacity(0.14) : DS.Palette.surfaceSubtle, in: Capsule())
                                .overlay(Capsule().strokeBorder(active ? DS.Palette.accent.opacity(0.30) : DS.Palette.hairline, lineWidth: 0.6))
                                .foregroundStyle(active ? DS.Palette.accent : .primary.opacity(0.85))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }

                // Clickable breadcrumb bar (0ms jump to any ancestor)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(Array(crumbs.enumerated()), id: \.offset) { idx, crumb in
                            let isLast = idx == crumbs.count - 1
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.secondary.opacity(0.6))
                            }
                            Button {
                                if !isLast {
                                    store.scanDiskSpace(path: crumb.path)
                                }
                            } label: {
                                Text(crumb.label)
                                    .font(.system(size: 10.5, weight: isLast ? .semibold : .regular))
                                    .foregroundStyle(isLast ? .primary : DS.Palette.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(isLast ? DS.Palette.surfaceSubtle : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(isLast)
                        }
                    }
                }

                if store.isScanningDisk && (rep?.entries.isEmpty ?? true) {
                    Text(L("正在极速扫描目录占用…", "Scanning directory sizes…"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 10)
                } else if let rep, !rep.entries.isEmpty {
                    let denom = max(Double(rep.totalBytes), 1.0)
                    let segPalette: [Color] = [
                        DS.Palette.accent,
                        DS.Palette.indigo,
                        DS.Palette.teal,
                        DS.Palette.success,
                        DS.Palette.warning,
                        DS.Palette.danger
                    ]
                    let sizedTop = Array(rep.entries.filter { $0.bytes > 0 }.prefix(6))
                    if !sizedTop.isEmpty && rep.totalBytes > 0 {
                        VStack(alignment: .leading, spacing: 5) {
                            GeometryReader { geo in
                                let totalW = max(1, geo.size.width - CGFloat(max(0, sizedTop.count - 1)) * 2)
                                let sumTop = sizedTop.reduce(0.0) { $0 + Double($1.bytes) }
                                let rem = max(0.0, denom - sumTop)
                                HStack(spacing: 2) {
                                    ForEach(Array(sizedTop.enumerated()), id: \.element.id) { idx, item in
                                        let frac = Double(item.bytes) / denom
                                        let col = segPalette[idx % segPalette.count]
                                        let isHov = hoveredDiskEntryID == item.id
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(col.opacity(hoveredDiskEntryID == nil || isHov ? 1.0 : 0.35))
                                            .frame(width: max(6, totalW * CGFloat(frac)))
                                            .onHover { inside in
                                                hoveredDiskEntryID = inside ? item.id : (hoveredDiskEntryID == item.id ? nil : hoveredDiskEntryID)
                                            }
                                            .onTapGesture {
                                                if item.isDirectory {
                                                    hoveredDiskEntryID = nil
                                                    store.scanDiskSpace(path: item.path)
                                                }
                                            }
                                            .help("\(item.name) · \(PulseBarHygiene.fmtBytes(item.bytes)) (\(Int(round(frac * 100)))%)")
                                    }
                                    if rem / denom > 0.015 {
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(DS.Palette.trackBg)
                                            .frame(maxWidth: .infinity)
                                            .help(L("其余项目 · \(PulseBarHygiene.fmtBytes(Int64(rem)))", "Other · \(PulseBarHygiene.fmtBytes(Int64(rem)))"))
                                    }
                                }
                            }
                            .frame(height: 18)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                            // Interactive legend chips (click to drill down!)
                            HStack(spacing: 8) {
                                ForEach(Array(sizedTop.prefix(4).enumerated()), id: \.element.id) { idx, item in
                                    let col = segPalette[idx % segPalette.count]
                                    let isHov = hoveredDiskEntryID == item.id
                                    Button {
                                        if item.isDirectory {
                                            hoveredDiskEntryID = nil
                                            store.scanDiskSpace(path: item.path)
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Circle().fill(col).frame(width: 6, height: 6)
                                            Text(item.name)
                                                .font(.system(size: 9.5, weight: isHov ? .semibold : .regular))
                                                .foregroundStyle(isHov ? .primary : .secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .onHover { inside in
                                        hoveredDiskEntryID = inside ? item.id : (hoveredDiskEntryID == item.id ? nil : hoveredDiskEntryID)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    VStack(spacing: 6) {
                        ForEach(rep.entries.prefix(12)) { item in
                            let ratio = min(1.0, max(0.04, Double(item.bytes) / Double(maxBytes)))
                            let sharePct = Double(item.bytes) * 100.0 / denom
                            let isHov = hoveredDiskEntryID == item.id
                            HStack(spacing: 10) {
                                Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(item.isDirectory ? DS.Palette.accent : .secondary)
                                    .frame(width: 22)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(item.isSizing
                                         ? L("正在计算占用…", "Calculating…")
                                         : String(format: L("%@ · 占 %.0f%%", "%@ · %.0f%%"), item.isDirectory ? L("文件夹", "Folder") : L("文件", "File"), sharePct))
                                        .font(.system(size: 10))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }

                                Spacer(minLength: 6)

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(DS.Palette.trackBg)
                                        Capsule()
                                            .fill(LinearGradient(colors: [DS.Palette.accentSoft, DS.Palette.accent], startPoint: .leading, endPoint: .trailing))
                                            .frame(width: item.isSizing ? 12 : max(6, geo.size.width * CGFloat(ratio)))
                                    }
                                }
                                .frame(width: 84, height: 6)

                                Text(item.isSizing ? L("计算中…", "Sizing…") : (PulseBarHygiene.fmtBytes(item.bytes) + (item.truncated ? "+" : "")))
                                    .font(.system(size: 11.5, weight: item.isSizing ? .regular : .semibold))
                                    .foregroundStyle(item.isSizing ? .secondary : .primary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .frame(width: 72, alignment: .trailing)

                                if item.isDirectory {
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(isHov ? DS.Palette.accent : .secondary.opacity(0.65))
                                        .frame(width: 12, height: 12)
                                } else {
                                    Color.clear.frame(width: 12, height: 12)
                                }

                                Button {
                                    store.revealInFinder(path: item.path)
                                } label: {
                                    Image(systemName: "arrow.up.forward.square")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 26, height: 26)
                                        .background(Color.primary.opacity(0.05), in: Circle())
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .help(L("在 Finder 中定位", "Reveal in Finder"))

                                if item.canTrash {
                                    Button {
                                        store.trashDiskEntry(item)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(DS.Palette.danger)
                                            .frame(width: 26, height: 26)
                                            .background(DS.Palette.danger.opacity(0.09), in: Circle())
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(store.isMaintaining)
                                    .help(L("移入废纸篓（可随时还原）", "Move to Trash (reversible)"))
                                } else {
                                    // Keep fixed trailing slot so progress bars & size columns stay pixel-aligned
                                    Color.clear.frame(width: 26, height: 26)
                                }
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8.5)
                            .background(
                                (isHov && item.isDirectory ? DS.Palette.accent.opacity(0.08) : DS.Palette.surfaceSubtle),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isHov && item.isDirectory ? DS.Palette.accent.opacity(0.28) : DS.Palette.hairline, lineWidth: 0.6)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onHover { inside in
                                if inside {
                                    hoveredDiskEntryID = item.id
                                } else if hoveredDiskEntryID == item.id {
                                    hoveredDiskEntryID = nil
                                }
                            }
                            .onTapGesture {
                                if item.isDirectory {
                                    hoveredDiskEntryID = nil
                                    store.scanDiskSpace(path: item.path)
                                }
                            }
                            .contextMenu {
                                Button(L("复制路径", "Copy Path")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(item.path, forType: .string)
                                    store.showToast(L("已复制路径", "Path copied"))
                                }
                                Button(L("在终端中打开", "Open in Terminal")) {
                                    store.openInTerminal(path: item.path)
                                }
                                Button(L("在 Finder 中定位", "Reveal in Finder")) {
                                    store.revealInFinder(path: item.path)
                                }
                                if item.canTrash {
                                    Divider()
                                    Button(L("移入废纸篓", "Move to Trash"), role: .destructive) {
                                        store.trashDiskEntry(item)
                                    }
                                }
                            }
                        }
                    }
                    .animation(.easeOut(duration: 0.14), value: curPath)
                } else {
                    maintenanceCheckRow(ok: true, label: L("当前目录为空", "Empty folder"), detail: L("无子目录或 ≥16 KB 的文件", "No subfolders or files ≥16 KB"))
                }
            }
        }
    }

    // MARK: - 2A. 空间清理与分析（左栏）

    private var maintenanceCleanCard: some View {
        LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                    Text(L("空间清理与分析", "Storage Cleaner"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if let rep = store.analyzeReport, rep.whitelistCount > 0 {
                        Text(L("白名单 \(rep.whitelistCount)", "Protected \(rep.whitelistCount)"))
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if let rep = store.analyzeReport, rep.safeCleanBytes > 0 {
                        Button {
                            let preview = rep.categories.filter { $0.cleanableByDefault }
                                .map { "• \($0.label): \(PulseBarHygiene.fmtBytes($0.bytes))" }
                                .joined(separator: "\n")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(preview, forType: .string)
                            store.showToast(L("已复制清理预览清单（Dry-Run）", "Copied dry-run clean list"))
                        } label: {
                            Label(L("预览", "Dry-Run"), systemImage: "eye")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(DS.Palette.accent)
                        }
                        .buttonStyle(.plain)
                        .help(L("复制将要清理的安全项清单（不删除任何文件）", "Copy safe cleanable item list without deleting"))
                    }
                }

                if let rep = store.analyzeReport {
                    if let err = rep.whitelistError {
                        maintenanceCheckRow(ok: false, label: L("白名单异常", "Whitelist error"), detail: err)
                    } else if rep.categories.isEmpty {
                        maintenanceCheckRow(ok: true, label: L("磁盘非常干净", "Storage is clean"), detail: L("无超期缓存、安装包或大开发缓存", "No stale caches, installers, or dev junk"))
                    } else {
                        VStack(spacing: 4.5) {
                            ForEach(rep.categories, id: \.id) { cat in
                                cleanCategoryRow(cat)
                            }
                        }
                    }
                } else {
                    Text(L("正在扫描…", "Scanning…"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                }
            }
        }
    }

    private func cleanCategoryRow(_ cat: PulseBarHygiene.AnalyzeCategory) -> some View {
        let sizeStr = PulseBarHygiene.fmtBytes(cat.bytes) + (cat.truncated ? "+" : "")
        let badge = cat.cleanableByDefault ? L("可清", "Safe") : (cat.id == "installers" ? L("安装包", "Installer") : L("参考", "Info"))
        let tint: Color = cat.cleanableByDefault ? .blue : (cat.id == "installers" ? .orange : .secondary)
        return HStack(spacing: 5) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(cat.label)
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                    Text(badge)
                        .font(.system(size: 8.5, weight: .semibold))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(tint.opacity(0.15), in: Capsule())
                        .foregroundStyle(tint)
                }
                Text(L("\(cat.itemCount) 项 · \(cat.detail)", "\(cat.itemCount) items · \(cat.detail)"))
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            Text(sizeStr)
                .font(.system(size: 9.8, weight: .bold, design: .monospaced))
                .foregroundStyle(tint)
            if let openPath = cat.openPath {
                Button {
                    store.revealInFinder(path: openPath)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help(L("在 Finder 中打开", "Reveal in Finder"))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 2B. 开机启动项（右栏）

    private var maintenanceStartupCard: some View {
        LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "power.circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Palette.success)
                    Text(L("开机启动项 · \(store.startupItems.count)", "Login Items · \(store.startupItems.count)"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text(L("可逆开关", "Reversible"))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }

                if store.startupItems.isEmpty {
                    maintenanceCheckRow(ok: true, label: L("无用户启动项", "No user login items"), detail: L("~/Library/LaunchAgents 为空", "~/Library/LaunchAgents is empty"))
                } else {
                    VStack(spacing: 4.5) {
                        ForEach(store.startupItems) { item in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(item.running ? DS.Palette.success : (item.enabled ? DS.Palette.warning : Color.secondary.opacity(0.4)))
                                    .frame(width: 6.5, height: 6.5)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.program)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(item.enabled ? .primary : .secondary)
                                        .lineLimit(1)
                                    Text(item.label)
                                        .font(.system(size: 8.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 2)
                                Button {
                                    store.revealInFinder(path: item.plistPath)
                                } label: {
                                    Image(systemName: "doc.text.magnifyingglass")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(L("在 Finder 中定位 plist", "Reveal plist in Finder"))

                                Button {
                                    store.toggleStartupItem(item)
                                } label: {
                                    Text(item.enabled ? L("禁用", "Disable") : L("启用", "Enable"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background((item.enabled ? DS.Palette.warning : DS.Palette.success).opacity(0.14), in: Capsule())
                                        .foregroundStyle(item.enabled ? DS.Palette.warning : DS.Palette.success)
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isMaintaining || !item.editable)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. 项目构建产物清理（借鉴 mo purge）

    private var maintenancePurgeCard: some View {
        let items = store.purgeArtifacts
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }

        return LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Palette.indigo)
                    Text(L("构建产物清理", "Build Artifact Purge"))
                        .font(.system(size: 11, weight: .semibold))
                    if total > 0 {
                        Text(L("\(items.count) 项 · \(PulseBarHygiene.fmtBytes(total))", "\(items.count) items · \(PulseBarHygiene.fmtBytes(total))"))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(DS.Palette.indigo)
                    }
                    Spacer()
                    Text("node_modules / target / .build / dist")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                if store.isScanningPurge && items.isEmpty {
                    Text(L("正在极速扫描项目构建产物…", "Scanning project build artifacts…"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else if items.isEmpty {
                    maintenanceCheckRow(ok: true, label: L("代码目录很干净", "Projects are clean"), detail: L("未发现 ≥512KB 的可重建构建产物（可在 ~/.config/pulsebar/purge_paths 自定义扫描目录）", "No rebuildable artifacts ≥512 KB found (customize roots in ~/.config/pulsebar/purge_paths)"))
                } else {
                    VStack(spacing: 4.5) {
                        ForEach(items.prefix(8)) { art in
                            HStack(spacing: 7) {
                                Text(art.kind)
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.indigo.opacity(0.12), in: Capsule())
                                    .foregroundStyle(DS.Palette.indigo)
                                Text(art.projectName)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .lineLimit(1)
                                Text(art.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(PulseBarHygiene.fmtBytes(art.bytes) + (art.truncated ? "+" : ""))
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                Button {
                                    store.revealInFinder(path: art.path)
                                } label: {
                                    Image(systemName: "folder")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(L("在 Finder 中打开", "Reveal in Finder"))

                                Button {
                                    store.purgeArtifactsAction([art])
                                } label: {
                                    Text(L("清理", "Purge"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.red.opacity(0.16), in: Capsule())
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isMaintaining)
                                .help(L("移入废纸篓（可随时还原）", "Move to Trash (reversible)"))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - 4. 智能卸载应用（宽屏带占用条 + 展开残留明细）

    private var maintenanceUninstallCard: some View {
        let q = uninstallSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = q.isEmpty
            ? store.installedAppsForUninstall
            : store.installedAppsForUninstall.filter {
                $0.name.lowercased().contains(q)
                    || $0.bundleID.lowercased().contains(q)
                    || $0.appPath.lowercased().contains(q)
            }
        let visibleApps = (showAllApps || !q.isEmpty) ? filtered : Array(filtered.prefix(8))
        let maxAppBytes = max(store.installedAppsForUninstall.map(\.totalBytes).max() ?? 1, 1)
        let removableFiltered = filtered.filter(\.isRemovable)
        let selectedApps = store.installedAppsForUninstall.filter { selectedUninstallAppIDs.contains($0.id) && $0.isRemovable }
        let selectedBytes = selectedApps.reduce(Int64(0)) { $0 + $1.totalBytes }
        let selectedLeftovers = selectedApps.reduce(0) { $0 + $1.leftovers.count }
        let allRemovableSelected = !removableFiltered.isEmpty && removableFiltered.allSatisfy { selectedUninstallAppIDs.contains($0.id) }

        return LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "trash.square")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text(L("已装应用 · \(store.installedAppsForUninstall.count) 个", "Installed Apps · \(store.installedAppsForUninstall.count)"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if !removableFiltered.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.12)) {
                                if allRemovableSelected {
                                    for a in removableFiltered { selectedUninstallAppIDs.remove(a.id) }
                                } else {
                                    for a in removableFiltered { selectedUninstallAppIDs.insert(a.id) }
                                }
                            }
                        } label: {
                            Text(allRemovableSelected ? L("取消全选", "Deselect All") : L("全选", "Select All"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.blue.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Text(L("默认移入废纸篓", "Moves to Trash"))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    TextField(L("搜索应用名或 Bundle ID…", "Search app name or bundle ID…"), text: $uninstallSearch)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10.5))
                    if !uninstallSearch.isEmpty {
                        Button { uninstallSearch = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5.5)
                .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))

                if !selectedApps.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.square.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L("已选 \(selectedApps.count) 个应用 · 共 \(PulseBarHygiene.fmtBytes(selectedBytes))", "\(selectedApps.count) selected · \(PulseBarHygiene.fmtBytes(selectedBytes))"))
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(L("连同 \(selectedLeftovers) 项用户残留一并移入废纸篓，可随时还原", "Includes \(selectedLeftovers) leftover items — reversible in Trash"))
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button(L("清空", "Clear")) {
                            withAnimation(.easeOut(duration: 0.12)) {
                                selectedUninstallAppIDs.removeAll()
                            }
                        }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)

                        Button {
                            let batch = selectedApps
                            selectedUninstallAppIDs.removeAll()
                            expandedAppID = nil
                            store.uninstallApps(batch, includeLeftovers: true)
                        } label: {
                            Label(store.isMaintaining ? L("卸载中…", "Removing…") : L("一键卸载 (\(selectedApps.count))", "Uninstall (\(selectedApps.count))"), systemImage: "trash.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isMaintaining)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6.5)
                    .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.red.opacity(0.28), lineWidth: 0.8)
                    )
                }

                if store.isScanningApps && store.installedAppsForUninstall.isEmpty {
                    Text(L("正在扫描 /Applications 与 8 类用户残留目录…", "Scanning /Applications and leftover directories…"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else if visibleApps.isEmpty {
                    Text(L("未找到匹配应用", "No matching apps"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 4.5) {
                        ForEach(visibleApps) { app in
                            uninstallAppRow(app, maxBytes: maxAppBytes)
                        }
                    }
                    if q.isEmpty && filtered.count > 8 {
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) { showAllApps.toggle() }
                        } label: {
                            Text(showAllApps ? L("收起应用列表", "Show fewer") : L("展开全部 \(filtered.count) 个应用", "Show all \(filtered.count) apps"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.blue)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 3)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func uninstallAppRow(_ app: PulseBarUninstaller.InstalledApp, maxBytes: Int64) -> some View {
        let expanded = expandedAppID == app.id
        let isSelected = selectedUninstallAppIDs.contains(app.id)
        let sizeStr = PulseBarHygiene.fmtBytes(app.totalBytes) + (app.appTruncated ? "+" : "")
        let ratio = min(1.0, max(0.03, Double(app.totalBytes) / Double(maxBytes)))

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 9) {
                Button {
                    guard app.isRemovable else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        if isSelected {
                            selectedUninstallAppIDs.remove(app.id)
                        } else {
                            selectedUninstallAppIDs.insert(app.id)
                        }
                    }
                } label: {
                    Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(isSelected ? Color.red : (app.isRemovable ? Color.secondary.opacity(0.65) : Color.secondary.opacity(0.25)))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!app.isRemovable)
                .help(app.isRemovable ? (isSelected ? L("取消勾选", "Deselect") : L("勾选加入一键卸载", "Select to uninstall")) : L("系统保护或无删除权限", "System-protected or read-only"))

                Image(nsImage: AppIconCache.icon(forPath: app.appPath))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 5) {
                        Text(app.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        if !app.version.isEmpty {
                            Text("v\(app.version)")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if app.isRunning {
                            Text(L("运行中", "Running"))
                                .font(.system(size: 8.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(DS.Palette.success.opacity(0.12), in: Capsule())
                                .foregroundStyle(DS.Palette.success)
                        }
                    }
                    Text(
                        app.leftovers.isEmpty
                            ? L("无用户残留", "No leftovers")
                            : L("含 \(app.leftovers.count) 项残留 · \(PulseBarHygiene.fmtBytes(app.leftoverBytes))", "\(app.leftovers.count) leftovers · \(PulseBarHygiene.fmtBytes(app.leftoverBytes))")
                    )
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 6)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.09))
                        Capsule()
                            .fill(LinearGradient(colors: [DS.Palette.accentSoft, DS.Palette.accent], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(4, geo.size.width * CGFloat(ratio)))
                    }
                }
                .frame(width: 64, height: 4.5)

                Text(sizeStr)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .frame(width: 66, alignment: .trailing)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.14)) {
                    expandedAppID = expanded ? nil : app.id
                }
            }

            if expanded {
                Divider().opacity(0.18)
                VStack(alignment: .leading, spacing: 3.5) {
                    HStack {
                        Text("\(app.bundleID) · \(app.appPath) (\(PulseBarHygiene.fmtBytes(app.appBytes)))")
                            .font(.system(size: 9.2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button(L("在 Finder 定位", "Reveal in Finder")) { store.revealInFinder(path: app.appPath) }
                            .font(.system(size: 9.5))
                            .buttonStyle(.plain)
                            .foregroundStyle(.blue)
                    }
                    if app.leftovers.isEmpty {
                        Text(L("未发现用户目录残留文件", "No leftover user files found"))
                            .font(.system(size: 9.2))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(app.leftovers.prefix(8)) { lf in
                            HStack(spacing: 5) {
                                Text("[\(lf.kind)]")
                                    .font(.system(size: 8.8, weight: .medium))
                                    .foregroundStyle(.orange)
                                Text(lf.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(PulseBarHygiene.fmtBytes(lf.bytes))
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if app.leftovers.count > 8 {
                            Text(L("…以及另外 \(app.leftovers.count - 8) 项残留", "…and \(app.leftovers.count - 8) more leftovers"))
                                .font(.system(size: 8.8))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        store.uninstallApp(app, includeLeftovers: true)
                        expandedAppID = nil
                    } label: {
                        Label(store.isMaintaining ? L("卸载中…", "Removing…") : L("移入废纸篓（应用 + \(app.leftovers.count) 项残留）", "Move to Trash (app + \(app.leftovers.count) leftovers)"), systemImage: "trash")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .background(Color.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMaintaining || !app.isRemovable)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            (isSelected ? Color.red.opacity(0.08) : Color.white.opacity(expanded ? 0.10 : 0.06)),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? Color.red.opacity(0.32) : Color.clear, lineWidth: 0.8)
        )
    }

    // MARK: - 5. 系统自检（宽屏 2 列网格）

    private var maintenanceLargeFilesCard: some View {
        LiquidGlassCard(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "doc.badge.gearshape")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Palette.warning)
                    Text(L("大文件排行（≥50 MB）", "Top Large Files (≥50 MB)"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button {
                        store.refreshDuplicateFiles()
                    } label: {
                        Label(store.isScanningDuplicates ? L("查重中…", "Checking…") : L("查重复", "Duplicates"), systemImage: "square.on.square")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isScanningDuplicates)
                    Button {
                        store.refreshLargeFiles()
                    } label: {
                        Label(store.isScanningLargeFiles ? L("扫描中…", "Scanning…") : L("扫描大文件", "Scan"), systemImage: "magnifyingglass")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(DS.Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isScanningLargeFiles)
                }

                if !store.duplicateGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(store.duplicateGroups.prefix(5)) { g in
                            HStack(spacing: 5) {
                                Image(systemName: "doc.on.doc.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(DS.Palette.danger)
                                Text(L("重复 ×\(g.paths.count) · 可省 \(PulseBarHygiene.fmtBytes(g.reclaimableBytes))", "×\(g.paths.count) dup · reclaim \(PulseBarHygiene.fmtBytes(g.reclaimableBytes))"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(DS.Palette.danger)
                                Spacer()
                                Button(L("定位", "Reveal")) {
                                    if let first = g.paths.first { store.revealInFinder(path: first) }
                                }
                                .font(.system(size: 9))
                                .buttonStyle(.plain)
                                .foregroundStyle(DS.Palette.accent)
                            }
                            .help(g.paths.joined(separator: "\n"))
                        }
                    }
                    .padding(6)
                    .background(DS.Palette.danger.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                if store.largeFiles.isEmpty {
                    Text(L("点击「扫描大文件」按需查找当前目录下 ≥50 MB 的文件（零后台开销）", "Click Scan to find files ≥50 MB under the current folder (zero background cost)"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.largeFiles.prefix(12)) { f in
                        HStack(spacing: 6) {
                            Text(f.name)
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                            Spacer()
                            Text(PulseBarHygiene.fmtBytes(f.bytes))
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(DS.Palette.warning)
                            Button {
                                store.revealInFinder(path: f.path)
                            } label: {
                                Image(systemName: "arrow.up.forward.square")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            if f.canTrash {
                                Button {
                                    store.trashDiskEntry(f)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10))
                                        .foregroundStyle(DS.Palette.danger)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                        .help(f.path)
                    }
                }
            }
        }
    }

    private var maintenancePortsCard: some View {
        LiquidGlassCard(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "network")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                    Text(L("本地监听端口", "Listening TCP Ports"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button {
                        store.refreshListeningPorts()
                    } label: {
                        Label(store.isScanningPorts ? L("检测中…", "Checking…") : L("刷新端口", "Refresh"), systemImage: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(DS.Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isScanningPorts)
                }

                if store.listeningPorts.isEmpty {
                    Text(L("点击「刷新端口」按需查看本机 LISTEN 端口与进程（零后台轮询）", "Click Refresh to inspect local LISTEN ports on demand (zero polling)"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.listeningPorts.prefix(15)) { p in
                        HStack(spacing: 6) {
                            Text(":\(p.port)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(DS.Palette.accent)
                                .frame(width: 48, alignment: .leading)
                            Text(p.process)
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                            Text("PID \(p.pid)")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if p.pid > 1 && p.pid != getpid() {
                                Button(L("终止", "Stop")) {
                                    store.stopListeningPort(p)
                                }
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(DS.Palette.danger)
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 1.5)
                    }
                }
            }
        }
    }

    private var maintenanceDoctorCard: some View {
        let warns = store.doctorLines.filter { !$0.ok }.count
        let cols = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

        return LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: warns == 0 ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(warns == 0 ? DS.Palette.success : DS.Palette.warning)
                    Text(warns == 0 ? L("系统自检 · 全部通过 (\(store.doctorLines.count))", "System Doctor · All Passed (\(store.doctorLines.count))") : L("系统自检 · \(warns) 项告警", "System Doctor · \(warns) Warning(s)"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button {
                        let text = store.doctorLines.map { "[\($0.ok ? "PASS" : "WARN")] \($0.label): \($0.detail)" }.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        store.showToast(L("自检报告已复制", "Doctor report copied"))
                    } label: {
                        Label(L("复制报告", "Copy Report"), systemImage: "doc.on.doc")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                if store.doctorLines.isEmpty {
                    Text(L("正在执行自检…", "Running diagnostics…"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                } else {
                    let sorted = store.doctorLines.sorted { !$0.ok && $1.ok }
                    LazyVGrid(columns: cols, spacing: 5) {
                        ForEach(Array(sorted.enumerated()), id: \.offset) { _, item in
                            maintenanceCheckRow(ok: item.ok, label: item.label, detail: item.detail)
                        }
                    }
                }
            }
        }
    }

    private func maintenanceCheckRow(ok: Bool, label: String, detail: String) -> some View {
        let fg: Color = ok ? Color.primary : Color.orange
        let iconColor: Color = ok ? DS.Palette.success : DS.Palette.warning
        let bg: Color = ok ? Color.white.opacity(0.06) : Color.orange.opacity(0.14)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(iconColor)
                .font(.system(size: 10.5))
                .padding(.top, 1.5)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(fg)
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
