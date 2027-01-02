import SwiftUI
import AppKit

private func stripAppSuffix(_ name: String) -> String {
    if name.count > 4, name.lowercased().hasSuffix(".app") {
        return String(name.dropLast(4))
    }
    return name
}

extension PopoverView {
    // MARK: - 1B. 磁盘空间透视（面积图 + 柱状图 + 下钻明细）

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
                segs.append((stripAppSuffix(String(part)), acc))
            }
            return segs
        }
        var acc = ""
        for part in stdPath.split(separator: "/") {
            acc += "/\(part)"
            segs.append((stripAppSuffix(String(part)), acc))
        }
        return segs.isEmpty ? [("/", "/")] : segs
    }

    var maintenanceDiskAnalyzerCard: some View {
        DiskLensCard(store: store, breadcrumbSegments: breadcrumbSegments(for:home:))
    }

    // MARK: - 5. 大文件排行

    var maintenanceLargeFilesCard: some View {
        LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    CardIconBadge(systemName: "doc.badge.gearshape", tint: DS.Palette.warning)
                    Text(L("大文件排行（≥50 MB）", "Top Large Files (≥50 MB)"))
                        .font(DS.Typography.sectionTitle)
                    Spacer()
                    Button {
                        store.refreshDuplicateFiles()
                    } label: {
                        Label(store.isScanningDuplicates ? L("查重中…", "Checking…") : L("查重复", "Duplicates"), systemImage: "square.on.square")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isScanningDuplicates)
                    Button {
                        store.refreshLargeFiles()
                    } label: {
                        Label(store.isScanningLargeFiles ? L("扫描中…", "Scanning…") : L("扫描大文件", "Scan"), systemImage: "magnifyingglass")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(DS.Palette.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(DS.Palette.accent.opacity(0.11), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isScanningLargeFiles)
                }

                if !store.duplicateGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(store.duplicateGroups.prefix(5)) { g in
                            HStack(spacing: 6) {
                                Image(systemName: "doc.on.doc.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(DS.Palette.danger)
                                Text(L("重复 ×\(g.paths.count) · 可省 \(PulseBarHygiene.fmtBytes(g.reclaimableBytes))", "×\(g.paths.count) dup · reclaim \(PulseBarHygiene.fmtBytes(g.reclaimableBytes))"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(DS.Palette.danger)
                                Spacer()
                                Button(L("定位", "Reveal")) {
                                    if let first = g.paths.first { store.revealInFinder(path: first) }
                                }
                                .font(.system(size: 9.5, weight: .medium))
                                .buttonStyle(.plain)
                                .foregroundStyle(DS.Palette.accent)
                            }
                            .help(g.paths.joined(separator: "\n"))
                        }
                    }
                    .padding(8)
                    .background(DS.Palette.danger.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.danger.opacity(0.22), lineWidth: 0.5))
                }

                if store.largeFiles.isEmpty {
                    Text(L("点击「扫描大文件」按需查找当前目录下 ≥50 MB 的文件（零后台开销）", "Click Scan to find files ≥50 MB under the current folder (zero background cost)"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 2)
                } else {
                    VStack(spacing: 4.5) {
                        ForEach(store.largeFiles.prefix(12)) { f in
                            HStack(spacing: 7) {
                                Image(systemName: "doc.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(DS.Palette.warning)
                                Text(f.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                Text(PulseBarHygiene.fmtBytes(f.bytes))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(DS.Palette.warning)
                                Button {
                                    store.revealInFinder(path: f.path)
                                } label: {
                                    Image(systemName: "arrow.up.forward.square")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                if f.canTrash {
                                    Button {
                                        pendingTrashLargeFile = f
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(DS.Palette.danger)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(L("将 \(f.name) 移入废纸篓", "Move \(f.name) to Trash"))
                                    .help(L("移入废纸篓（可从废纸篓还原）", "Move to Trash (reversible)"))
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5.5)
                            .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                            .help(f.path)
                        }
                    }
                }
            }
        }
        .alert(
            L("确认移入废纸篓？", "Move to Trash?"),
            isPresented: Binding(
                get: { pendingTrashLargeFile != nil },
                set: { if !$0 { pendingTrashLargeFile = nil } }
            ),
            presenting: pendingTrashLargeFile
        ) { entry in
            Button(L("移入废纸篓", "Move to Trash"), role: .destructive) {
                store.trashDiskEntry(entry)
                pendingTrashLargeFile = nil
            }
            Button(L("取消", "Cancel"), role: .cancel) {
                pendingTrashLargeFile = nil
            }
        } message: { entry in
            Text(L("将「\(entry.name)」（\(PulseBarHygiene.fmtBytes(entry.bytes))）移入废纸篓，随时可从废纸篓还原。",
                   "Move \"\(entry.name)\" (\(PulseBarHygiene.fmtBytes(entry.bytes))) to Trash. You can restore it anytime from Trash."))
        }
    }
}

// MARK: - Chart Models & Squarified Treemap Engine (O(N), ~5µs for 11 tiles)

private struct DiskChartItem: Identifiable {
    let id: String
    let name: String
    let bytes: Int64
    let sharePct: Double
    let isDirectory: Bool
    let isOthers: Bool
    let path: String?
    let color: Color
    let entry: PulseBarDiskAnalyzer.Entry?
}

private struct TreemapTile: Identifiable {
    let item: DiskChartItem
    let rect: CGRect
    var id: String { item.id }
}

private func formatDiskPct(_ pct: Double) -> String {
    if pct >= 10 { return String(format: "%.0f%%", pct) }
    if pct >= 1 { return String(format: "%.1f%%", pct) }
    return pct > 0 ? "<1%" : "0%"
}

private enum SquarifiedTreemap {
    static func layout(items: [DiskChartItem], in bounds: CGRect, gap: CGFloat = 5) -> [TreemapTile] {
        let valid = items.filter { $0.bytes > 0 }
        guard !valid.isEmpty, bounds.width > 8, bounds.height > 8 else { return [] }
        let totalBytes = valid.reduce(0.0) { $0 + Double($1.bytes) }
        guard totalBytes > 0 else { return [] }

        let totalArea = Double(bounds.width * bounds.height)
        let areas = valid.map { (Double($0.bytes) / totalBytes) * totalArea }

        var tiles: [TreemapTile] = []
        tiles.reserveCapacity(valid.count)

        var rem = bounds
        var idx = 0

        func worstAspect(sum: Double, minA: Double, maxA: Double, side: Double) -> Double {
            guard sum > 0, minA > 0, side > 0 else { return .infinity }
            let s2 = side * side
            let sum2 = sum * sum
            return max((s2 * maxA) / sum2, sum2 / (s2 * minA))
        }

        while idx < valid.count {
            let shortSide = Double(min(rem.width, rem.height))
            if shortSide < 1 { break }

            var end = idx + 1
            var rowSum = areas[idx]
            var rowMin = areas[idx]
            var rowMax = areas[idx]

            while end < valid.count {
                let nextA = areas[end]
                let curWorst = worstAspect(sum: rowSum, minA: rowMin, maxA: rowMax, side: shortSide)
                let nextSum = rowSum + nextA
                let nextMin = min(rowMin, nextA)
                let nextMax = max(rowMax, nextA)
                let nextWorst = worstAspect(sum: nextSum, minA: nextMin, maxA: nextMax, side: shortSide)
                if nextWorst <= curWorst {
                    rowSum = nextSum
                    rowMin = nextMin
                    rowMax = nextMax
                    end += 1
                } else {
                    break
                }
            }

            let halfGap = gap / 2.0
            if rem.width >= rem.height {
                let colW = min(rem.width, CGFloat(rowSum / max(Double(rem.height), 0.001)))
                var cy = rem.minY
                for i in idx..<end {
                    let h = (i == end - 1)
                        ? max(0, rem.maxY - cy)
                        : min(max(0, rem.maxY - cy), CGFloat(areas[i] / max(Double(colW), 0.001)))
                    let rawRect = CGRect(x: rem.minX, y: cy, width: colW, height: h)
                    let inset = rawRect.insetBy(dx: min(halfGap, rawRect.width * 0.25), dy: min(halfGap, rawRect.height * 0.25))
                    if inset.width >= 2 && inset.height >= 2 {
                        tiles.append(TreemapTile(item: valid[i], rect: inset))
                    }
                    cy += h
                }
                rem = CGRect(x: rem.minX + colW, y: rem.minY, width: max(0, rem.width - colW), height: rem.height)
            } else {
                let rowH = min(rem.height, CGFloat(rowSum / max(Double(rem.width), 0.001)))
                var cx = rem.minX
                for i in idx..<end {
                    let w = (i == end - 1)
                        ? max(0, rem.maxX - cx)
                        : min(max(0, rem.maxX - cx), CGFloat(areas[i] / max(Double(rowH), 0.001)))
                    let rawRect = CGRect(x: cx, y: rem.minY, width: w, height: rowH)
                    let inset = rawRect.insetBy(dx: min(halfGap, rawRect.width * 0.25), dy: min(halfGap, rawRect.height * 0.25))
                    if inset.width >= 2 && inset.height >= 2 {
                        tiles.append(TreemapTile(item: valid[i], rect: inset))
                    }
                    cx += w
                }
                rem = CGRect(x: rem.minX, y: rem.minY + rowH, width: rem.width, height: max(0, rem.height - rowH))
            }

            idx = end
        }

        return tiles
    }
}

// MARK: - Isolated Disk Lens Card (Treemap + Frosted Bar Chart, Zero Parent Hover Churn)

private struct DiskLensCard: View {
    enum VizMode: String, CaseIterable, Identifiable {
        case treemap
        case bars

        var id: String { rawValue }
    }

    let store: MonitorStore
    let breadcrumbSegments: (String, String) -> [(label: String, path: String)]

    @State private var vizMode: VizMode = .treemap
    @State private var pendingTrash: PulseBarDiskAnalyzer.Entry?
    @State private var showAllEntries: Bool = false

    private static var palette: [Color] { DS.Palette.chartSeries }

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
        let curPath = store.lastDiskPath
        let crumbs = breadcrumbSegments(curPath, home)
        let canGoUp = curPath != "/" && curPath != home && curPath != "/Applications"
        let entries = rep?.entries ?? []
        let totalBytes = rep?.totalBytes ?? 0
        let denom = max(Double(totalBytes), 1.0)
        let maxBytes = max(entries.map(\.bytes).max() ?? 1, 1)

        let sizedEntries = entries.filter { $0.bytes > 0 }
        let topLimit = vizMode == .treemap ? 10 : 8
        let topEntries = Array(sizedEntries.prefix(topLimit))
        let topBytesSum = topEntries.reduce(Int64(0)) { $0 + $1.bytes }
        let totalEntryCount = max(rep?.totalEntryCount ?? entries.count, entries.count)
        let restCount = max(0, totalEntryCount - topEntries.count)
        // Close chart remainder directly against rep.totalBytes so shares always sum to 100%
        let restBytes = max(Int64(0), totalBytes - topBytesSum)

        var chartItems: [DiskChartItem] = topEntries.enumerated().map { idx, e in
            DiskChartItem(
                id: e.id,
                name: stripAppSuffix(e.name),
                bytes: e.bytes,
                sharePct: Double(e.bytes) * 100.0 / denom,
                isDirectory: e.isDirectory,
                isOthers: false,
                path: e.path,
                color: Self.palette[idx % Self.palette.count],
                entry: e
            )
        }
        if restBytes > 0 && restCount > 0 {
            chartItems.append(DiskChartItem(
                id: "__others__",
                name: L("其余 \(restCount) 项", "\(restCount) Others"),
                bytes: restBytes,
                sharePct: Double(restBytes) * 100.0 / denom,
                isDirectory: false,
                isOthers: true,
                path: nil,
                color: Color.secondary.opacity(0.45),
                entry: nil
            ))
        }

        let colorByID: [String: Color] = Dictionary(
            uniqueKeysWithValues: topEntries.enumerated().map { ($0.element.id, Self.palette[$0.offset % Self.palette.count]) }
        )

        return LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 11) {
                // 1. Hero Header
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(DS.Palette.accent.opacity(0.12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(DS.Palette.accent.opacity(0.24), lineWidth: 0.6)
                            )
                        Image(systemName: "internaldrive.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(DS.Palette.accent)
                    }
                    .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(L("磁盘空间透视", "Disk Lens"))
                                .font(.system(size: 13.5, weight: .semibold))
                            if totalBytes > 0 {
                                Text(PulseBarHygiene.fmtBytes(totalBytes))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(DS.Palette.accent)
                                    .padding(.horizontal, 7.5)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.accent.opacity(0.11), in: Capsule())
                            }
                            if store.isScanningDisk {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                        }
                        Text(curPath.replacingOccurrences(of: home, with: "~"))
                            .font(DS.Typography.code)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 6)

                    // Chart Mode Switcher (Treemap / Bar Chart)
                    HStack(spacing: 2) {
                        modeButton(.treemap, title: L("面积图", "Map"), icon: "square.grid.3x2.fill")
                        modeButton(.bars, title: L("柱状图", "Bars"), icon: "chart.bar.xaxis")
                    }
                    .padding(2.5)
                    .background(DS.Palette.surfaceSubtle, in: Capsule())
                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))

                    Button {
                        store.revealInFinder(path: curPath)
                    } label: {
                        Image(systemName: "folder")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                            .background(DS.Palette.surfaceSubtle, in: Circle())
                            .overlay(Circle().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L("在 Finder 中打开当前目录", "Open current folder in Finder"))
                }

                if !store.hasFullDiskAccess && !store.fdaBannerDismissed {
                    fdaBanner
                }

                // 2. Scope Capsules + Path Breadcrumb Row
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        if canGoUp {
                            Button {
                                navigate(to: (curPath as NSString).deletingLastPathComponent, fallback: home)
                            } label: {
                                Label(L("返回", "Back"), systemImage: "chevron.left")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(DS.Palette.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(DS.Palette.accent.opacity(0.12), in: Capsule())
                                    .overlay(Capsule().strokeBorder(DS.Palette.accent.opacity(0.28), lineWidth: 0.6))
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(quickScopes, id: \.path) { sc in
                            let active = curPath == (sc.path as NSString).standardizingPath
                            Button {
                                // Applications directory looks much cleaner in Bar Chart; other folders shine in Treemap
                                vizMode = (sc.path == "/Applications") ? .bars : .treemap
                                navigate(to: sc.path, fallback: home)
                            } label: {
                                Text(sc.label)
                                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                                    .padding(.horizontal, 10.5)
                                    .padding(.vertical, 5)
                                    .background(active ? DS.Palette.accent.opacity(0.13) : DS.Palette.surfaceSubtle, in: Capsule())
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
                                        .foregroundStyle(.secondary.opacity(0.55))
                                }
                                Button {
                                    if !isLast {
                                        navigate(to: crumb.path, fallback: home)
                                    }
                                } label: {
                                    Text(crumb.label)
                                        .font(.system(size: 10.5, weight: isLast ? .semibold : .regular))
                                        .foregroundStyle(isLast ? .primary : DS.Palette.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(isLast ? DS.Palette.surfaceSubtle : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(isLast)
                            }
                        }
                    }
                }

                // 3. Interactive Visual Chart (Treemap / Frosted Bar Chart, Isolated Hover)
                if vizMode == .treemap && rep?.isFinal != true {
                    CompactLoadingRow(message: L("正在扫描目录占用…", "Scanning directory sizes…"))
                        .frame(maxWidth: .infinity, minHeight: IsolatedTreemapView.height)
                } else if vizMode == .treemap && !chartItems.isEmpty {
                    IsolatedTreemapView(
                        items: chartItems,
                        onExpandOthers: { showAllEntries = true },
                        onNavigate: { p in navigate(to: p, fallback: home) },
                        onReveal: { p in store.revealInFinder(path: p) },
                        onOpenTerminal: { p in store.openInTerminal(path: p) },
                        onCopyPath: { p in copyPath(p) },
                        onRequestTrash: { e in pendingTrash = e }
                    )
                }

                if rep == nil && vizMode == .bars {
                    CompactLoadingRow(message: L("正在扫描目录占用…", "Scanning directory sizes…"))
                        .padding(.vertical, 12)
                } else if !entries.isEmpty {
                    if vizMode == .bars && !chartItems.isEmpty {
                        IsolatedFrostedBarChartView(
                            items: chartItems,
                            onExpandOthers: {
                                withAnimation(.easeOut(duration: 0.14)) { showAllEntries = true }
                            },
                            onNavigate: { p in navigate(to: p, fallback: home) },
                            onReveal: { p in store.revealInFinder(path: p) },
                            onOpenTerminal: { p in store.openInTerminal(path: p) },
                            onCopyPath: { p in copyPath(p) },
                            onRequestTrash: { e in pendingTrash = e }
                        )
                    }

                    // 4. Clean Ranked Directory Breakdown
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(totalEntryCount > entries.count
                                 ? L("目录与文件明细 · 显示前 \(entries.count) / 共 \(totalEntryCount) 项", "Contents · Top \(entries.count) of \(totalEntryCount)")
                                 : L("目录与文件明细 · \(entries.count) 项", "Contents · \(entries.count) items"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(L("按占用从大到小排序", "Sorted largest first"))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.top, 2)

                        let visibleEntries = showAllEntries ? entries : Array(entries.prefix(12))
                        LazyVStack(spacing: 5.5) {
                            ForEach(visibleEntries) { item in
                                let linkedColor = colorByID[item.id]
                                DiskEntryRow(
                                    item: item,
                                    maxBytes: maxBytes,
                                    totalBytes: denom,
                                    linkedColor: linkedColor,
                                    isMaintaining: store.isMaintaining,
                                    onDrillIn: {
                                        if item.isDirectory {
                                            navigate(to: item.path, fallback: home)
                                        }
                                    },
                                    onReveal: { store.revealInFinder(path: item.path) },
                                    onOpenTerminal: { store.openInTerminal(path: item.path) },
                                    onCopyPath: { copyPath(item.path) },
                                    onRequestTrash: { pendingTrash = item }
                                )
                            }
                        }

                        if entries.count > 12 {
                            let remainingCount = entries.count - 12
                            let remainingBytes = entries.dropFirst(12).reduce(Int64(0)) { $0 + $1.bytes }
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    showAllEntries.toggle()
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Text(showAllEntries
                                         ? L("收起其余 \(remainingCount) 项", "Show fewer")
                                         : L("展开其余 \(remainingCount) 项（共 \(PulseBarHygiene.fmtBytes(remainingBytes))）",
                                             "Show \(remainingCount) more (\(PulseBarHygiene.fmtBytes(remainingBytes)))"))
                                        .font(.system(size: 10.5, weight: .medium))
                                        .monospacedDigit()
                                    Image(systemName: showAllEntries ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .foregroundStyle(DS.Palette.accent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6.5)
                                .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                                .contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else if rep?.isFinal == true {
                    emptyFolderRow
                }
            }
        }
        .alert(L("确认移入废纸篓？", "Move to Trash?"), isPresented: Binding(
            get: { pendingTrash != nil },
            set: { if !$0 { pendingTrash = nil } }
        ), presenting: pendingTrash) { entry in
            Button(L("移入废纸篓", "Move to Trash"), role: .destructive) {
                store.trashDiskEntry(entry)
            }
            Button(L("取消", "Cancel"), role: .cancel) {}
        } message: { entry in
            Text("\(entry.path)\n\(L(entry.reasonZH, entry.reasonEN))")
        }
    }

    private func navigate(to path: String, fallback: String) {
        showAllEntries = false
        store.scanDiskSpace(path: path.isEmpty ? fallback : path)
    }

    private func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        store.showToast(L("已复制路径", "Path copied"))
    }

    private func modeButton(_ mode: VizMode, title: String, icon: String) -> some View {
        let active = vizMode == mode
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                vizMode = mode
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? DS.Palette.accent : .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(active ? DS.Palette.cardFill : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? DS.Palette.hairline : Color.clear, lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var emptyFolderRow: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(DS.Palette.success)
                .font(.system(size: 11))
                .padding(.top, 1.5)
            VStack(alignment: .leading, spacing: 2) {
                Text(L("当前目录为空", "Empty folder"))
                    .font(.system(size: 11, weight: .semibold))
                Text(L("无子目录或 ≥16 KB 的文件", "No subfolders or files ≥16 KB"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
    }

    private var fdaBanner: some View {
        HStack(spacing: 7) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 11.5))
                .foregroundStyle(DS.Palette.warning)
            Text(store.isAdHocSigned
                 ? L("完全磁盘访问未生效：若已开启，请先关再开 PulseBar 开关并点「重启生效」",
                     "FDA inactive: if already ON, toggle PulseBar OFF then ON and click Relaunch")
                 : L("开启「完全磁盘访问」可完整扫描桌面/下载/文稿，一次授权永久免弹窗",
                     "Grant Full Disk Access once to scan Desktop/Downloads/Documents without prompts"))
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
}

// MARK: - Mode 1: Interactive 2D Squarified Treemap (per-tile local hover -> ZERO layout recompute on mouse scrub!)

private struct IsolatedTreemapView: View {
    static let height: CGFloat = 214

    let items: [DiskChartItem]
    let onExpandOthers: () -> Void
    let onNavigate: (String) -> Void
    let onReveal: (String) -> Void
    let onOpenTerminal: (String) -> Void
    let onCopyPath: (String) -> Void
    let onRequestTrash: (PulseBarDiskAnalyzer.Entry) -> Void

    var body: some View {
        GeometryReader { geo in
            let tiles = SquarifiedTreemap.layout(
                items: items,
                in: CGRect(origin: .zero, size: geo.size),
                gap: 5
            )
            ZStack(alignment: .topLeading) {
                ForEach(tiles) { tile in
                    TreemapTileCell(
                        tile: tile,
                        onExpandOthers: onExpandOthers,
                        onNavigate: onNavigate,
                        onReveal: onReveal,
                        onOpenTerminal: onOpenTerminal,
                        onCopyPath: onCopyPath,
                        onRequestTrash: onRequestTrash
                    )
                    .position(x: tile.rect.midX, y: tile.rect.midY)
                }
            }
        }
        .padding(5)
        .frame(height: Self.height)
        .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DS.Palette.hairline, lineWidth: 0.6)
                .allowsHitTesting(false)
        )
    }
}

private struct TreemapTileCell: View {
    let tile: TreemapTile
    let onExpandOthers: () -> Void
    let onNavigate: (String) -> Void
    let onReveal: (String) -> Void
    let onOpenTerminal: (String) -> Void
    let onCopyPath: (String) -> Void
    let onRequestTrash: (PulseBarDiskAnalyzer.Entry) -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        let item = tile.item
        let pctStr = formatDiskPct(item.sharePct)
        let sizeStr = PulseBarHygiene.fmtBytes(item.bytes)

        return Button {
            if item.isOthers {
                onExpandOthers()
            } else if let path = item.path {
                if item.isDirectory {
                    onNavigate(path)
                } else {
                    onReveal(path)
                }
            }
        } label: {
            tileLabel(size: sizeStr, percent: pctStr)
                .frame(width: tile.rect.width, height: tile.rect.height)
                .clipped()
                .contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .transaction { $0.animation = nil }
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
        .accessibilityLabel(Text("\(item.name) · \(sizeStr) (\(pctStr))"))
        .accessibilityHint(Text(actionHint))
        .help("\(item.name) · \(sizeStr) (\(pctStr))\n\(actionHint)")
        .contextMenu {
            if let entry = item.entry {
                if entry.isDirectory {
                    Button(L("进入目录", "Open Folder")) { onNavigate(entry.path) }
                }
                Button(L("在 Finder 中定位", "Reveal in Finder")) { onReveal(entry.path) }
                Button(L("在终端中打开", "Open in Terminal")) { onOpenTerminal(entry.path) }
                Button(L("复制路径", "Copy Path")) { onCopyPath(entry.path) }
                if entry.canTrash {
                    Divider()
                    Button(L("移入废纸篓", "Move to Trash"), role: .destructive) { onRequestTrash(entry) }
                }
            }
        }
    }

    private var actionHint: String {
        if tile.item.isOthers { return L("展开目录与文件明细", "Expand contents list") }
        if tile.item.isDirectory { return L("进入目录", "Open Folder") }
        return L("在 Finder 中定位", "Reveal in Finder")
    }

    private func tileLabel(size sizeStr: String, percent pctStr: String) -> some View {
        let item = tile.item
        let w = tile.rect.width
        let h = tile.rect.height
        let isWideFull = w >= 152 && h >= 62
        let isTallCard = !isWideFull && w >= 72 && h >= 68
        let isMedium = !isWideFull && !isTallCard && w >= 62 && h >= 36
        let isCompact = !isWideFull && !isTallCard && !isMedium && w >= 42 && h >= 22

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .fill(DS.Palette.cardFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    item.color.opacity(isHovered ? 0.24 : (item.isOthers ? 0.08 : 0.16)),
                                    item.color.opacity(isHovered ? 0.14 : (item.isOthers ? 0.04 : 0.08))
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .strokeBorder(
                            item.color.opacity(isHovered ? 0.78 : (item.isOthers ? 0.25 : 0.36)),
                            lineWidth: isHovered ? 1.3 : 0.75
                        )
                )

            if isWideFull {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: item.isOthers ? "ellipsis.circle.fill" : (item.isDirectory ? "folder.fill" : "doc.fill"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(item.color)
                        Text(item.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(pctStr)
                            .font(.system(size: 9.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(item.isOthers ? .secondary : item.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(item.color.opacity(0.13), in: Capsule())
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                    HStack(alignment: .lastTextBaseline, spacing: 4) {
                        Text(sizeStr)
                            .font(.system(size: w >= 180 && h >= 88 ? 16 : 13, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if item.isDirectory && isHovered {
                            Image(systemName: "arrow.right.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(item.color)
                        }
                    }
                }
                .padding(9)
            } else if isTallCard {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(pctStr)
                        .font(.system(size: 9, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(item.isOthers ? .secondary : item.color)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(item.color.opacity(0.13), in: Capsule())
                        .fixedSize()
                    Spacer(minLength: 0)
                    Text(sizeStr)
                        .font(.system(size: 11, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(7.5)
            } else if isMedium {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(item.name)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(sizeStr)
                        .font(.system(size: 10, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(item.isOthers ? .secondary : item.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(6)
            } else if isCompact {
                VStack(spacing: 1) {
                    Text(item.name)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(1)
                    Text(pctStr)
                        .font(.system(size: 8.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(item.isOthers ? .secondary : item.color)
                        .fixedSize()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .padding(3)
            }
        }
    }
}

// MARK: - Mode 2: Full-Width Frosted-Glass Horizontal Bar Chart (per-row local hover -> ZERO sibling diffs!)

private struct IsolatedFrostedBarChartView: View {
    let items: [DiskChartItem]
    let onExpandOthers: () -> Void
    let onNavigate: (String) -> Void
    let onReveal: (String) -> Void
    let onOpenTerminal: (String) -> Void
    let onCopyPath: (String) -> Void
    let onRequestTrash: (PulseBarDiskAnalyzer.Entry) -> Void

    var body: some View {
        let maxItemBytes = max(items.map(\.bytes).max() ?? 1, 1)

        VStack(spacing: 6) {
            ForEach(items) { item in
                FrostedBarChartRow(
                    item: item,
                    maxItemBytes: maxItemBytes,
                    onExpandOthers: onExpandOthers,
                    onNavigate: onNavigate,
                    onReveal: onReveal,
                    onOpenTerminal: onOpenTerminal,
                    onCopyPath: onCopyPath,
                    onRequestTrash: onRequestTrash
                )
            }
        }
        .padding(11)
        .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DS.Palette.hairline, lineWidth: 0.6)
        )
    }
}

private struct FrostedBarChartRow: View {
    let item: DiskChartItem
    let maxItemBytes: Int64
    let onExpandOthers: () -> Void
    let onNavigate: (String) -> Void
    let onReveal: (String) -> Void
    let onOpenTerminal: (String) -> Void
    let onCopyPath: (String) -> Void
    let onRequestTrash: (PulseBarDiskAnalyzer.Entry) -> Void

    @State private var isHot: Bool = false

    var body: some View {
        let ratio = min(1.0, max(0.04, Double(item.bytes) / Double(maxItemBytes)))

        Button {
            if item.isOthers {
                onExpandOthers()
            } else if item.isDirectory, let p = item.path {
                onNavigate(p)
            } else if let p = item.path {
                onReveal(p)
            }
        } label: {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: item.isOthers ? "ellipsis.circle.fill" : (item.isDirectory ? "folder.fill" : "doc.fill"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(item.color)
                        .frame(width: 14)
                    Text(item.name)
                        .font(.system(size: 11.5, weight: isHot ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(width: 168, alignment: .leading)

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(DS.Palette.cardFill.opacity(0.65))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .strokeBorder(DS.Palette.hairline.opacity(0.6), lineWidth: 0.5)
                        )

                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    item.color.opacity(isHot ? 0.34 : (item.isOthers ? 0.14 : 0.24)),
                                    item.color.opacity(isHot ? 0.20 : (item.isOthers ? 0.08 : 0.13))
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                                .strokeBorder(item.color.opacity(isHot ? 0.72 : 0.40), lineWidth: isHot ? 1.0 : 0.65)
                        )
                        .scaleEffect(x: CGFloat(ratio), y: 1.0, anchor: .leading)
                }
                .frame(height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))

                Text(formatDiskPct(item.sharePct))
                    .font(.system(size: 10, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(item.isOthers ? .secondary : item.color)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(item.color.opacity(0.13), in: Capsule())
                    .fixedSize()
                    .frame(minWidth: 44, alignment: .center)

                Text(PulseBarHygiene.fmtBytes(item.bytes))
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .fixedSize()
                    .frame(width: 68, alignment: .trailing)

                if item.isDirectory {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isHot ? item.color : .secondary.opacity(0.45))
                        .frame(width: 10)
                } else {
                    Color.clear.frame(width: 10)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                isHot ? item.color.opacity(0.06) : Color.clear,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .transaction { $0.animation = nil }
        .onHover { hovering in
            if isHot != hovering { isHot = hovering }
        }
        .contextMenu {
            if let entry = item.entry {
                Button(L("在 Finder 中定位", "Reveal in Finder")) { onReveal(entry.path) }
                Button(L("在终端中打开", "Open in Terminal")) { onOpenTerminal(entry.path) }
                Button(L("复制路径", "Copy Path")) { onCopyPath(entry.path) }
                if entry.canTrash {
                    Divider()
                    Button(L("移入废纸篓", "Move to Trash"), role: .destructive) { onRequestTrash(entry) }
                }
            }
        }
    }
}

// MARK: - Clean, Restrained Directory Row (local hover state → zero parent re-evaluation)

private struct DiskEntryRow: View {
    let item: PulseBarDiskAnalyzer.Entry
    let maxBytes: Int64
    let totalBytes: Double
    let linkedColor: Color?
    let isMaintaining: Bool
    let onDrillIn: () -> Void
    let onReveal: () -> Void
    let onOpenTerminal: () -> Void
    let onCopyPath: () -> Void
    let onRequestTrash: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        let barColor = linkedColor ?? DS.Palette.accent
        let ratio = item.isSizing ? 0.08 : min(1.0, max(0.03, Double(item.bytes) / Double(max(maxBytes, 1))))
        let sharePct = totalBytes > 0 ? (Double(item.bytes) * 100.0 / totalBytes) : 0
        let pctLabel: String = {
            if item.isSizing { return "…" }
            return formatDiskPct(sharePct)
        }()
        let isTop = linkedColor != nil

        let isAppBundle = item.isDirectory && item.name.lowercased().hasSuffix(".app")

        HStack(spacing: 10) {
            if isAppBundle {
                Image(nsImage: AppIconCache.icon(forPath: item.path))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 30, height: 30)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isTop ? barColor.opacity(0.12) : DS.Palette.cardFill.opacity(0.8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isTop ? barColor.opacity(0.24) : DS.Palette.hairline, lineWidth: 0.5)
                        )
                    Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isTop ? barColor : .secondary)
                }
                .frame(width: 30, height: 30)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 5.5) {
                    Text(stripAppSuffix(item.name))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if item.safety == .protected {
                        HStack(spacing: 2.5) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 7.5, weight: .semibold))
                            Text(L("受保护", "Protected"))
                                .font(.system(size: 8.5, weight: .semibold))
                        }
                        .foregroundStyle(DS.Palette.warning)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(DS.Palette.warning.opacity(0.11), in: Capsule())
                        .fixedSize()
                    }
                }

                Text(item.isSizing
                     ? L("正在计算目录占用…", "Calculating size…")
                     : L(item.reasonZH, item.reasonEN))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(DS.Palette.trackBg)
                Capsule()
                    .fill(isTop ? barColor : Color.secondary.opacity(0.45))
                    .scaleEffect(x: CGFloat(ratio), y: 1.0, anchor: .leading)
            }
            .frame(width: 90, height: 5.5)
            .clipShape(Capsule())

            Text(pctLabel)
                .font(.system(size: 10.5, weight: isTop ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(isTop ? barColor : .secondary)
                .fixedSize()
                .frame(minWidth: 40, alignment: .trailing)

            Text(item.isSizing
                 ? L("计算中…", "Sizing…")
                 : (PulseBarHygiene.fmtBytes(item.bytes) + (item.truncated ? "+" : "")))
                .font(.system(size: 12, weight: item.isSizing ? .regular : .semibold))
                .foregroundStyle(item.isSizing ? .secondary : .primary)
                .monospacedDigit()
                .lineLimit(1)
                .frame(width: 72, alignment: .trailing)

            HStack(spacing: 4) {
                Button(action: onReveal) {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(DS.Palette.cardFill.opacity(0.85), in: Circle())
                        .overlay(Circle().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L("在 Finder 中定位", "Reveal in Finder"))

                if item.canTrash {
                    Button(action: onRequestTrash) {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(DS.Palette.danger)
                            .frame(width: 24, height: 24)
                            .background(DS.Palette.danger.opacity(0.09), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isMaintaining)
                    .help(L("移入废纸篓（可随时还原）", "Move to Trash (reversible)"))
                } else {
                    Color.clear.frame(width: 24, height: 24)
                }

                if item.isDirectory {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isHovered ? barColor : .secondary.opacity(0.55))
                        .frame(width: 12, height: 12)
                } else {
                    Color.clear.frame(width: 12, height: 12)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            isHovered ? barColor.opacity(0.075) : DS.Palette.surfaceSubtle,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isHovered ? barColor.opacity(0.36) : DS.Palette.hairline, lineWidth: isHovered ? 0.85 : 0.55)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .transaction { $0.animation = nil }
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
        .onTapGesture(perform: onDrillIn)
        .help(item.path)
        .contextMenu {
            Button(L("复制路径", "Copy Path"), action: onCopyPath)
            Button(L("在终端中打开", "Open in Terminal"), action: onOpenTerminal)
            Button(L("在 Finder 中定位", "Reveal in Finder"), action: onReveal)
            if item.canTrash {
                Divider()
                Button(L("移入废纸篓", "Move to Trash"), role: .destructive, action: onRequestTrash)
            }
        }
    }
}
