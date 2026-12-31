import SwiftUI
import AppKit

extension PopoverView {
    // MARK: - 1B. 磁盘空间透视（类 Mole / DaisyDisk 交互式目录与大文件分析）

    func breadcrumbSegments(for path: String, home: String) -> [(label: String, path: String)] {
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

    var maintenanceDiskAnalyzerCard: some View {
        DiskLensCard(store: store, breadcrumbSegments: breadcrumbSegments(for:home:))
    }


    // MARK: - 5. 系统自检（宽屏 2 列网格）

    var maintenanceLargeFilesCard: some View {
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

}

// Isolated Disk Lens card: owns local hover @State so scrubbing the DaisyDisk bar or rows NEVER re-evaluates PopoverView!
private struct DiskLensCard: View {
    let store: MonitorStore
    let breadcrumbSegments: (String, String) -> [(label: String, path: String)]
    @State private var hoveredDiskEntryID: String?

    var body: some View {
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
        let crumbs = breadcrumbSegments(curPath, home)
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

                if !store.hasFullDiskAccess && !store.fdaBannerDismissed {
                    HStack(spacing: 7) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(DS.Palette.warning)
                        Text(store.isAdHocSigned
                             ? L("「完全磁盘访问」未生效（临时签名重装后会失效）：若设置已勾选，请先关闭再重开 PulseBar 开关并点「重启生效」",
                                 "Full Disk Access inactive (ad-hoc build): if already ON in Settings, toggle PulseBar OFF then ON and click Relaunch")
                             : L("开启「完全磁盘访问」可完整扫描桌面/下载/文稿，一次授权永久免弹窗",
                                 "Grant Full Disk Access once to scan Desktop/Downloads/Documents without repeated prompts"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button {
                            store.openFullDiskAccessSettings()
                        } label: {
                            Text(L("去设置", "Settings"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(DS.Palette.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Button {
                            store.relaunchForPermissions()
                        } label: {
                            Text(L("重启生效", "Relaunch"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 3.5)
                                .background(DS.Palette.surfaceSubtle, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(L("macOS 需重启应用以应用新的完全磁盘访问权限", "macOS requires relaunching the app for new Full Disk Access grants"))
                        Button {
                            store.fdaBannerDismissed = true
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .help(L("隐藏提示", "Dismiss"))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(DS.Palette.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.warning.opacity(0.24), lineWidth: 0.5))
                }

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

                if (store.isScanningDisk || rep == nil) && (rep?.entries.isEmpty ?? true) {
                    CompactLoadingRow(message: L("正在极速扫描目录占用…", "Scanning directory sizes…"))
                        .padding(.vertical, 4)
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
                        VStack(alignment: .leading, spacing: 6) {
                            GeometryReader { geo in
                                let totalW = max(1, geo.size.width)
                                let sumTop = sizedTop.reduce(0.0) { $0 + Double($1.bytes) }
                                let rem = max(0.0, denom - sumTop)
                                let hasRem = rem / denom > 0.005
                                let rawWeights: [Double] = sizedTop.map { Double($0.bytes) / denom } + (hasRem ? [rem / denom] : [])
                                let weightSum = max(rawWeights.reduce(0, +), 0.0001)
                                HStack(spacing: 0) {
                                    ForEach(Array(sizedTop.enumerated()), id: \.element.id) { idx, item in
                                        let normFrac = rawWeights[idx] / weightSum
                                        let col = segPalette[idx % segPalette.count]
                                        let isHov = hoveredDiskEntryID == item.id
                                        let showSep = idx < sizedTop.count - 1 || hasRem
                                        Rectangle()
                                            .fill(col.opacity(hoveredDiskEntryID == nil || isHov ? 1.0 : 0.35))
                                            .frame(width: max(2, totalW * CGFloat(normFrac)))
                                            .overlay(alignment: .trailing) {
                                                if showSep {
                                                    Rectangle()
                                                        .fill(Color.white.opacity(0.28))
                                                        .frame(width: 0.75)
                                                }
                                            }
                                            .onHover { inside in
                                                hoveredDiskEntryID = inside ? item.id : (hoveredDiskEntryID == item.id ? nil : hoveredDiskEntryID)
                                            }
                                            .onTapGesture {
                                                if item.isDirectory {
                                                    hoveredDiskEntryID = nil
                                                    store.scanDiskSpace(path: item.path)
                                                }
                                            }
                                            .help("\(item.name) · \(PulseBarHygiene.fmtBytes(item.bytes)) (\(Int(round((Double(item.bytes) / denom) * 100)))%)")
                                    }
                                    if hasRem {
                                        Rectangle()
                                            .fill(DS.Palette.trackBg)
                                            .frame(maxWidth: .infinity)
                                            .help(L("其余项目 · \(PulseBarHygiene.fmtBytes(Int64(rem)))", "Other · \(PulseBarHygiene.fmtBytes(Int64(rem)))"))
                                    }
                                }
                            }
                            .frame(height: 14)
                            .background(DS.Palette.trackBg)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(DS.Palette.hairline, lineWidth: 0.5)
                            )

                            HStack(spacing: 10) {
                                ForEach(Array(sizedTop.prefix(4).enumerated()), id: \.element.id) { idx, item in
                                    let col = segPalette[idx % segPalette.count]
                                    let isHov = hoveredDiskEntryID == item.id
                                    let pctInt = Int(round((Double(item.bytes) / denom) * 100))
                                    Button {
                                        if item.isDirectory {
                                            hoveredDiskEntryID = nil
                                            store.scanDiskSpace(path: item.path)
                                        }
                                    } label: {
                                        HStack(spacing: 4) {
                                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                                .fill(col)
                                                .frame(width: 7, height: 7)
                                            Text(item.name)
                                                .font(.system(size: 10, weight: isHov ? .semibold : .medium))
                                                .foregroundStyle(isHov ? .primary : .secondary)
                                                .lineLimit(1)
                                            Text("\(pctInt)%")
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundStyle(.secondary.opacity(0.75))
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

                                // Direct fixed-width progress bar (zero per-row GeometryReader!)
                                ZStack(alignment: .leading) {
                                    Capsule().fill(DS.Palette.trackBg)
                                    Capsule()
                                        .fill(LinearGradient(colors: [DS.Palette.accentSoft, DS.Palette.accent], startPoint: .leading, endPoint: .trailing))
                                        .frame(width: item.isSizing ? 12 : max(6, 84 * CGFloat(ratio)))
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
                } else {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(DS.Palette.success)
                            .font(.system(size: 10.5))
                            .padding(.top, 1.5)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L("当前目录为空", "Empty folder"))
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(L("无子目录或 ≥16 KB 的文件", "No subfolders or files ≥16 KB"))
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }
}
