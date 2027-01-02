import SwiftUI
import AppKit

// MARK: - Installed Apps & Smart Uninstaller (Nordic Alabaster & Sapphire Glass)
// Isolated view struct: search, filter, sort, hover, and row expansion stay local and never re-render PopoverView.

struct UninstallStageView: View {
    let store: MonitorStore

    enum AppFilter: String, CaseIterable, Identifiable {
        case all
        case withLeftovers
        case running
        case large

        var id: String { rawValue }
    }

    enum AppSort: String, CaseIterable, Identifiable {
        case totalSize
        case leftoverSize
        case name

        var id: String { rawValue }

        var title: String {
            switch self {
            case .totalSize: return L("按总占用", "Total Size")
            case .leftoverSize: return L("按关联数据", "Associated Data")
            case .name: return L("按名称", "Name")
            }
        }

        var icon: String {
            switch self {
            case .totalSize: return "internaldrive"
            case .leftoverSize: return "tray.full"
            case .name: return "textformat.abc"
            }
        }
    }

    @State private var searchText: String = ""
    @State private var filter: AppFilter = .all
    @State private var sortBy: AppSort = .totalSize
    @State private var expandedAppID: String?
    @State private var selectedAppIDs: Set<String> = []
    @State private var pendingUninstallApps: [PulseBarUninstaller.InstalledApp] = []

    private static let largeThresholdBytes: Int64 = 500 * 1024 * 1024 // 500 MB

    private static var segPalette: [Color] { DS.Palette.chartSeries }

    var body: some View {
        let allApps = store.installedAppsForUninstall
        let totalAllBytes = allApps.reduce(Int64(0)) { $0 + $1.totalBytes }
        let totalAppBodyBytes = allApps.reduce(Int64(0)) { $0 + $1.appBytes }
        let totalLeftoverBytes = allApps.reduce(Int64(0)) { $0 + $1.leftoverBytes }
        let totalLeftoverItems = allApps.reduce(0) { $0 + $1.leftovers.count }
        let runningCount = allApps.filter(\.isRunning).count
        let withLeftoversCount = allApps.filter { !$0.leftovers.isEmpty }.count
        let largeCount = allApps.filter { $0.totalBytes >= Self.largeThresholdBytes }.count

        let filteredApps = computeFilteredApps(from: allApps)
        let maxAppBytes = max(allApps.map(\.totalBytes).max() ?? 1, 1)
        let removableFiltered = filteredApps.filter(\.isRemovable)
        let selectedApps = allApps.filter { selectedAppIDs.contains($0.id) && $0.isRemovable }
        let allRemovableSelected = !removableFiltered.isEmpty
            && removableFiltered.allSatisfy { selectedAppIDs.contains($0.id) }

        VStack(spacing: DS.Spacing.md) {
            overviewHeroCard(
                allApps: allApps,
                totalAllBytes: totalAllBytes,
                totalAppBodyBytes: totalAppBodyBytes,
                totalLeftoverBytes: totalLeftoverBytes,
                totalLeftoverItems: totalLeftoverItems,
                runningCount: runningCount,
                withLeftoversCount: withLeftoversCount
            )

            appDirectoryCard(
                allApps: allApps,
                filteredApps: filteredApps,
                maxAppBytes: maxAppBytes,
                removableFiltered: removableFiltered,
                selectedApps: selectedApps,
                allRemovableSelected: allRemovableSelected,
                withLeftoversCount: withLeftoversCount,
                runningCount: runningCount,
                largeCount: largeCount
            )
        }
        .alert(L("确认卸载应用？", "Uninstall apps?"), isPresented: Binding(
            get: { !pendingUninstallApps.isEmpty },
            set: { if !$0 { pendingUninstallApps = [] } }
        ), presenting: pendingUninstallApps.isEmpty ? nil : pendingUninstallApps) { apps in
            Button(L("仅移除应用", "Remove apps only"), role: .destructive) {
                selectedAppIDs.subtract(apps.map(\.id))
                expandedAppID = nil
                store.uninstallApps(apps, includeLeftovers: false)
            }
            if apps.contains(where: { !$0.leftovers.isEmpty }) {
                Button(L("应用和关联文件一起移除", "Remove apps and associated files"), role: .destructive) {
                    selectedAppIDs.subtract(apps.map(\.id))
                    expandedAppID = nil
                    store.uninstallApps(apps, includeLeftovers: true)
                }
            }
            Button(L("取消", "Cancel"), role: .cancel) {}
        } message: { apps in
            let names = apps.map { "\($0.name) (\($0.appPath))" }.joined(separator: "\n")
            let count = apps.reduce(0) { $0 + $1.leftovers.count }
            Text(L("将移除：\(names)\n发现 \(count) 项可能关联的文件；匹配不代表归属，其中可能包含设置或个人数据。请先展开查看。",
                   "Remove: \(names)\nFound \(count) possibly associated items. A match does not prove ownership; these may contain settings or personal data. Review them first."))
        }
    }

    // MARK: - Filtering & Sorting

    private func computeFilteredApps(from allApps: [PulseBarUninstaller.InstalledApp]) -> [PulseBarUninstaller.InstalledApp] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = allApps.filter { app in
            switch filter {
            case .all: break
            case .withLeftovers: if app.leftovers.isEmpty { return false }
            case .running: if !app.isRunning { return false }
            case .large: if app.totalBytes < Self.largeThresholdBytes { return false }
            }
            if q.isEmpty { return true }
            return app.name.lowercased().contains(q)
                || app.bundleID.lowercased().contains(q)
                || app.appPath.lowercased().contains(q)
        }

        switch sortBy {
        case .totalSize:
            return base.sorted {
                if $0.totalBytes != $1.totalBytes { return $0.totalBytes > $1.totalBytes }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        case .leftoverSize:
            return base.sorted {
                if $0.leftoverBytes != $1.leftoverBytes { return $0.leftoverBytes > $1.leftoverBytes }
                if $0.totalBytes != $1.totalBytes { return $0.totalBytes > $1.totalBytes }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        case .name:
            return base.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
    }

    // MARK: - Card 1: Overview Hero + Segmented Storage Distribution

    private func overviewHeroCard(
        allApps: [PulseBarUninstaller.InstalledApp],
        totalAllBytes: Int64,
        totalAppBodyBytes: Int64,
        totalLeftoverBytes: Int64,
        totalLeftoverItems: Int,
        runningCount: Int,
        withLeftoversCount: Int
    ) -> some View {
        LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(DS.Palette.accent.opacity(0.12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(DS.Palette.accent.opacity(0.24), lineWidth: 0.6)
                            )
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DS.Palette.accent)
                    }
                    .frame(width: 34, height: 34)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(L("已装应用", "Installed Apps"))
                                .font(.system(size: 13.5, weight: .semibold))
                            if !allApps.isEmpty {
                                Text("\(allApps.count)")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(DS.Palette.accent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.accent.opacity(0.11), in: Capsule())
                            }
                            if store.isScanningApps {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                        }
                        Text(L("安全卸载 · 默认移入废纸篓，随时可还原", "Safe uninstall · Moves to Trash, always reversible"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 6)

                    Button {
                        store.refreshUninstallApps(force: true)
                    } label: {
                        Label(store.isScanningApps ? L("扫描中…", "Scanning…") : L("重新扫描", "Rescan"), systemImage: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isScanningApps)
                    .help(L("重新扫描 /Applications 与用户关联目录 (⌘R)", "Rescan /Applications and associated directories (⌘R)"))
                }

                // 3-Column KPI Strip
                HStack(spacing: 8) {
                    heroMetricTile(
                        title: L("应用总占用", "Total Footprint"),
                        value: allApps.isEmpty ? "—" : PulseBarHygiene.fmtBytes(totalAllBytes),
                        subtitle: allApps.isEmpty
                            ? L("等待扫描完成", "Waiting for scan")
                            : L("本体 \(PulseBarHygiene.fmtBytes(totalAppBodyBytes))", "Bundles \(PulseBarHygiene.fmtBytes(totalAppBodyBytes))"),
                        accent: .primary
                    )

                    heroMetricTile(
                        title: L("应用状态", "Active Apps"),
                        value: allApps.isEmpty ? "—" : L("\(runningCount) 个运行中", "\(runningCount) Running"),
                        subtitle: allApps.isEmpty
                            ? L("扫描本地应用目录", "Scanning local apps")
                            : L("共 \(allApps.count) 个第三方应用", "\(allApps.count) third-party apps"),
                        accent: runningCount > 0 ? DS.Palette.success : .primary
                    )

                    heroMetricTile(
                        title: L("关联数据", "Associated Data"),
                        value: allApps.isEmpty ? "—" : PulseBarHygiene.fmtBytes(totalLeftoverBytes),
                        subtitle: allApps.isEmpty
                            ? L("检查 8 类用户目录", "Checking 8 Library paths")
                            : L("\(withLeftoversCount) 个应用 · \(totalLeftoverItems) 项", "\(withLeftoversCount) apps · \(totalLeftoverItems) items"),
                        accent: totalLeftoverBytes > 0 ? DS.Palette.warning : DS.Palette.teal
                    )
                }

                // Segmented Top-Apps Storage Bar (harmonious with Disk Lens)
                if !allApps.isEmpty && totalAllBytes > 0 {
                    topAppsStorageBar(allApps: allApps, totalAllBytes: totalAllBytes)
                }
            }
        }
    }

    private func heroMetricTile(title: String, value: String, subtitle: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 14.5, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Text(subtitle)
                .font(.system(size: 9.5))
                .monospacedDigit()
                .foregroundStyle(.secondary.opacity(0.85))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(DS.Palette.hairline, lineWidth: 0.5)
        )
    }

    private func topAppsStorageBar(allApps: [PulseBarUninstaller.InstalledApp], totalAllBytes: Int64) -> some View {
        let denom = max(Double(totalAllBytes), 1.0)
        let sizedTop = Array(allApps.sorted { $0.totalBytes > $1.totalBytes }.filter { $0.totalBytes > 0 }.prefix(6))
        let sumTop = sizedTop.reduce(0.0) { $0 + Double($1.totalBytes) }
        let rem = max(0.0, denom - sumTop)
        let hasRem = rem / denom > 0.008
        let rawWeights: [Double] = sizedTop.map { Double($0.totalBytes) / denom } + (hasRem ? [rem / denom] : [])
        let weightSum = max(rawWeights.reduce(0, +), 0.0001)

        return VStack(alignment: .leading, spacing: 6) {
            Canvas { ctx, size in
                var x: CGFloat = 0
                for (idx, w) in rawWeights.enumerated() {
                    let segW = max(2, size.width * CGFloat(w / weightSum))
                    let col: Color = idx < sizedTop.count
                        ? Self.segPalette[idx % Self.segPalette.count]
                        : DS.Palette.trackBg
                    ctx.fill(Path(CGRect(x: x, y: 0, width: segW, height: size.height)), with: .color(col))
                    if idx < rawWeights.count - 1 {
                        ctx.fill(Path(CGRect(x: x + segW - 0.75, y: 0, width: 0.75, height: size.height)), with: .color(Color.white.opacity(0.28)))
                    }
                    x += segW
                }
            }
            .frame(height: 10)
            .background(DS.Palette.trackBg)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(DS.Palette.hairline, lineWidth: 0.5)
            )

            HStack(spacing: 12) {
                ForEach(Array(sizedTop.prefix(4).enumerated()), id: \.element.id) { idx, item in
                    let col = Self.segPalette[idx % Self.segPalette.count]
                    let pctInt = Int(round((Double(item.totalBytes) / denom) * 100))
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            filter = .all
                            sortBy = .totalSize
                            searchText = ""
                            expandedAppID = (expandedAppID == item.id) ? nil : item.id
                        }
                    } label: {
                        HStack(spacing: 4.5) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(col)
                                .frame(width: 7, height: 7)
                            Text(item.name)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text("\(pctInt)%")
                                .font(.system(size: 9.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary.opacity(0.75))
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L("点击展开 \(item.name)（\(PulseBarHygiene.fmtBytes(item.totalBytes))）",
                            "Click to inspect \(item.name) (\(PulseBarHygiene.fmtBytes(item.totalBytes)))"))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.top, 1)
    }

    // MARK: - Card 2: App Directory, Search, Filters & List

    private func appDirectoryCard(
        allApps: [PulseBarUninstaller.InstalledApp],
        filteredApps: [PulseBarUninstaller.InstalledApp],
        maxAppBytes: Int64,
        removableFiltered: [PulseBarUninstaller.InstalledApp],
        selectedApps: [PulseBarUninstaller.InstalledApp],
        allRemovableSelected: Bool,
        withLeftoversCount: Int,
        runningCount: Int,
        largeCount: Int
    ) -> some View {
        LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                // Search + Sort + Select All Toolbar
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                        TextField(L("搜索应用名称、Bundle ID 或路径…", "Search app name, bundle ID, or path…"), text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11.5))
                            .onKeyPress(.escape) {
                                guard !searchText.isEmpty else { return .ignored }
                                searchText = ""
                                return .handled
                            }
                        if !searchText.isEmpty {
                            Button { searchText = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary.opacity(0.8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6.5)
                    .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .strokeBorder(DS.Palette.hairline, lineWidth: 0.6)
                    )

                    Menu {
                        ForEach(AppSort.allCases) { option in
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    sortBy = option
                                }
                            } label: {
                                if sortBy == option {
                                    Label(option.title, systemImage: "checkmark")
                                } else {
                                    Label(option.title, systemImage: option.icon)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 10, weight: .semibold))
                            Text(sortBy.title)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.primary.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6.5)
                        .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .strokeBorder(DS.Palette.hairline, lineWidth: 0.6)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L("切换排序方式", "Change sort order"))

                    if !removableFiltered.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.12)) {
                                if allRemovableSelected {
                                    for a in removableFiltered { selectedAppIDs.remove(a.id) }
                                } else {
                                    for a in removableFiltered { selectedAppIDs.insert(a.id) }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: allRemovableSelected ? "checkmark.circle.fill" : "checklist")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(allRemovableSelected ? L("取消全选", "Deselect") : L("全选", "Select All"))
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(allRemovableSelected ? DS.Palette.accent : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .background(
                                allRemovableSelected ? DS.Palette.accent.opacity(0.12) : DS.Palette.surfaceSubtle,
                                in: RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                    .strokeBorder(allRemovableSelected ? DS.Palette.accent.opacity(0.28) : DS.Palette.hairline, lineWidth: 0.6)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Filter Capsules Row (matching Disk Lens scope bar)
                HStack(spacing: 6) {
                    filterPill(.all, title: L("全部", "All"), count: allApps.count)
                    filterPill(.withLeftovers, title: L("含关联文件", "With Data"), count: withLeftoversCount)
                    filterPill(.running, title: L("运行中", "Running"), count: runningCount)
                    if largeCount > 0 {
                        filterPill(.large, title: L("≥500 MB", "≥500 MB"), count: largeCount)
                    }
                    Spacer(minLength: 4)
                    if !allApps.isEmpty && filteredApps.count != allApps.count {
                        Text(L("显示 \(filteredApps.count) / \(allApps.count)", "\(filteredApps.count) of \(allApps.count)"))
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                // Contextual Batch Selection Bar
                if !selectedApps.isEmpty {
                    selectionBanner(selectedApps: selectedApps)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Main List / Loading / Empty
                if (store.isScanningApps || !store.hasCompletedInitialMaintenance) && allApps.isEmpty {
                    CompactLoadingRow(message: L("正在扫描 /Applications 与 8 类用户关联目录…", "Scanning /Applications and associated directories…"))
                        .padding(.vertical, 8)
                } else if filteredApps.isEmpty {
                    emptyStateView(hasSearchOrFilter: !searchText.isEmpty || filter != .all)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredApps) { app in
                            UninstallAppRow(
                                app: app,
                                maxBytes: maxAppBytes,
                                isExpanded: expandedAppID == app.id,
                                isSelected: selectedAppIDs.contains(app.id),
                                isMaintaining: store.isMaintaining,
                                onToggleExpand: {
                                    withAnimation(.easeOut(duration: 0.15)) {
                                        expandedAppID = (expandedAppID == app.id) ? nil : app.id
                                    }
                                },
                                onToggleSelect: {
                                    guard app.isRemovable else { return }
                                    withAnimation(.easeOut(duration: 0.12)) {
                                        if selectedAppIDs.contains(app.id) {
                                            selectedAppIDs.remove(app.id)
                                        } else {
                                            selectedAppIDs.insert(app.id)
                                        }
                                    }
                                },
                                onReveal: { path in
                                    store.revealInFinder(path: path)
                                },
                                onCopy: { text, toast in
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(text, forType: .string)
                                    store.showToast(toast)
                                },
                                onRequestUninstall: {
                                    pendingUninstallApps = [app]
                                }
                            )
                        }
                    }
                }
            }
        }
    }

    private func filterPill(_ target: AppFilter, title: String, count: Int) -> some View {
        let active = filter == target
        return Button {
            withAnimation(.easeOut(duration: 0.12)) {
                filter = target
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(active ? DS.Palette.accent : .secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 0.5)
                    .background(active ? DS.Palette.accent.opacity(0.14) : Color.primary.opacity(0.06), in: Capsule())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(active ? DS.Palette.accent.opacity(0.13) : DS.Palette.surfaceSubtle, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(active ? DS.Palette.accent.opacity(0.30) : DS.Palette.hairline, lineWidth: 0.6)
            )
            .foregroundStyle(active ? DS.Palette.accent : .primary.opacity(0.85))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func selectionBanner(selectedApps: [PulseBarUninstaller.InstalledApp]) -> some View {
        let selectedBytes = selectedApps.reduce(Int64(0)) { $0 + $1.totalBytes }
        let selectedLeftovers = selectedApps.reduce(0) { $0 + $1.leftovers.count }

        return HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DS.Palette.danger)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(L("已选 \(selectedApps.count) 个应用 · 共 \(PulseBarHygiene.fmtBytes(selectedBytes))",
                       "\(selectedApps.count) selected · \(PulseBarHygiene.fmtBytes(selectedBytes))"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                Text(selectedLeftovers > 0
                     ? L("含 \(selectedLeftovers) 项可能关联文件，卸载确认时可选择是否一并移除",
                         "Includes \(selectedLeftovers) possibly associated items — choose whether to remove on confirm")
                     : L("移入废纸篓后仍可随时还原", "Moves to Trash and can be restored anytime"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 6)

            Button {
                withAnimation(.easeOut(duration: 0.12)) {
                    selectedAppIDs.removeAll()
                }
            } label: {
                Text(L("取消选择", "Clear"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(DS.Palette.cardFill.opacity(0.75), in: Capsule())
                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
            }
            .buttonStyle(.plain)

            Button {
                pendingUninstallApps = selectedApps
            } label: {
                Label(store.isMaintaining
                      ? L("卸载中…", "Removing…")
                      : L("移入废纸篓 (\(selectedApps.count))", "Move to Trash (\(selectedApps.count))"),
                      systemImage: "trash")
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(DS.Palette.danger, in: Capsule())
                    .foregroundStyle(.white)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(store.isMaintaining)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
        .background(DS.Palette.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DS.Palette.danger.opacity(0.26), lineWidth: 0.7)
        )
    }

    private func emptyStateView(hasSearchOrFilter: Bool) -> some View {
        VStack(spacing: 6) {
            Image(systemName: hasSearchOrFilter ? "magnifyingglass" : "app.dashed")
                .font(.system(size: 20, weight: .light))
                .foregroundStyle(.secondary.opacity(0.6))
            Text(hasSearchOrFilter
                 ? L("没有符合当前筛选条件的应用", "No apps match your current filter")
                 : L("未发现第三方应用", "No third-party apps found"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
            if hasSearchOrFilter {
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        searchText = ""
                        filter = .all
                    }
                } label: {
                    Text(L("重置筛选条件", "Reset Filters"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(DS.Palette.accent.opacity(0.11), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
    }
}

// MARK: - Isolated App Row (local hover state, crisp Retina icon, dual-tone size bar, spacious drawer)

private struct UninstallAppRow: View {
    let app: PulseBarUninstaller.InstalledApp
    let maxBytes: Int64
    let isExpanded: Bool
    let isSelected: Bool
    let isMaintaining: Bool
    let onToggleExpand: () -> Void
    let onToggleSelect: () -> Void
    let onReveal: (String) -> Void
    let onCopy: (String, String) -> Void
    let onRequestUninstall: () -> Void

    @State private var isHovered: Bool = false

    private var rowBackground: Color {
        if isSelected {
            return DS.Palette.danger.opacity(0.075)
        }
        if isExpanded {
            return DS.Palette.accent.opacity(0.045)
        }
        if isHovered {
            return DS.Palette.accent.opacity(0.032)
        }
        return DS.Palette.surfaceSubtle
    }

    private var rowBorder: Color {
        if isSelected {
            return DS.Palette.danger.opacity(0.32)
        }
        if isExpanded {
            return DS.Palette.accent.opacity(0.28)
        }
        if isHovered {
            return DS.Palette.accent.opacity(0.18)
        }
        return DS.Palette.hairline
    }

    var body: some View {
        let sizeStr = PulseBarHygiene.fmtBytes(app.totalBytes) + (app.appTruncated ? "+" : "")
        let totalRatio = min(1.0, max(0.04, Double(app.totalBytes) / Double(max(maxBytes, 1))))
        let barTotalWidth: CGFloat = 82
        let filledWidth = max(6, barTotalWidth * CGFloat(totalRatio))
        let bodyFraction = app.totalBytes > 0
            ? min(1.0, max(0.0, Double(app.appBytes) / Double(app.totalBytes)))
            : 1.0
        let bodyWidth = filledWidth * CGFloat(bodyFraction)
        let leftoverWidth = max(0, filledWidth - bodyWidth)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                // Refined circular selector
                Button(action: onToggleSelect) {
                    Group {
                        if !app.isRemovable {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Color.secondary.opacity(0.35))
                        } else if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(DS.Palette.danger)
                        } else {
                            Image(systemName: "circle")
                                .font(.system(size: 15.5, weight: .regular))
                                .foregroundStyle(Color.secondary.opacity(isHovered ? 0.58 : 0.32))
                        }
                    }
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!app.isRemovable)
                .help(app.isRemovable
                      ? (isSelected ? L("取消勾选", "Deselect") : L("勾选加入批量卸载", "Select for batch uninstall"))
                      : L("系统保护或无删除权限", "System-protected or read-only"))

                // Crisp Retina 36x36 app icon (no offscreen CoreAnimation shadow pass during scroll!)
                Image(nsImage: AppIconCache.icon(forPath: app.appPath))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 36, height: 36)

                // Title & clean metadata
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if !app.version.isEmpty {
                            Text("v\(app.version)")
                                .font(.system(size: 10, weight: .regular))
                                .monospacedDigit()
                                .foregroundStyle(.secondary.opacity(0.85))
                                .lineLimit(1)
                        }

                        if app.isRunning {
                            HStack(spacing: 3.5) {
                                Circle()
                                    .fill(DS.Palette.success)
                                    .frame(width: 5, height: 5)
                                Text(L("运行中", "Running"))
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(DS.Palette.success)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(DS.Palette.success.opacity(0.11), in: Capsule())
                        }
                    }

                    HStack(spacing: 5) {
                        if app.leftovers.isEmpty {
                            Text(app.bundleID)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary.opacity(0.75))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text(L("本体 \(PulseBarHygiene.fmtBytes(app.appBytes))", "App \(PulseBarHygiene.fmtBytes(app.appBytes))"))
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            Text("·")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)

                            let highLeftover = app.leftoverBytes >= 50 * 1024 * 1024
                            Text(L("\(app.leftovers.count) 项关联 · \(PulseBarHygiene.fmtBytes(app.leftoverBytes))",
                                   "\(app.leftovers.count) associated · \(PulseBarHygiene.fmtBytes(app.leftoverBytes))"))
                                .font(.system(size: 9.5, weight: highLeftover ? .semibold : .medium))
                                .monospacedDigit()
                                .foregroundStyle(highLeftover ? DS.Palette.warning : .secondary)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1)
                                .background(
                                    (highLeftover ? DS.Palette.warning.opacity(0.11) : Color.primary.opacity(0.045)),
                                    in: Capsule()
                                )
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 8)

                // Dual-tone proportional bar (Sapphire = App bundle, Amber = Associated files)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(DS.Palette.trackBg)
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(LinearGradient(colors: [DS.Palette.accentSoft, DS.Palette.accent], startPoint: .leading, endPoint: .trailing))
                            .frame(width: bodyWidth)
                        if leftoverWidth >= 1.5 {
                            Rectangle()
                                .fill(DS.Palette.warning)
                                .frame(width: leftoverWidth)
                        }
                    }
                    .frame(width: filledWidth, alignment: .leading)
                    .clipShape(Capsule())
                }
                .frame(width: barTotalWidth, height: 5.5)
                .help(app.leftovers.isEmpty
                      ? L("应用本体 \(PulseBarHygiene.fmtBytes(app.appBytes))", "App bundle \(PulseBarHygiene.fmtBytes(app.appBytes))")
                      : L("蓝色：本体 \(PulseBarHygiene.fmtBytes(app.appBytes)) · 琥珀色：关联 \(PulseBarHygiene.fmtBytes(app.leftoverBytes))",
                          "Blue: App \(PulseBarHygiene.fmtBytes(app.appBytes)) · Amber: Associated \(PulseBarHygiene.fmtBytes(app.leftoverBytes))"))

                // Crisp aligned total size
                Text(sizeStr)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(width: 72, alignment: .trailing)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.65))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 14, height: 14)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
            .onTapGesture(perform: onToggleExpand)

            if isExpanded {
                expandedDrawer
            }
        }
        .background(rowBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(rowBorder, lineWidth: isSelected || isExpanded ? 0.8 : 0.6)
        )
        .transaction { $0.animation = nil }
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
        .contextMenu {
            Button(L("在 Finder 中定位", "Reveal in Finder")) {
                onReveal(app.appPath)
            }
            Button(L("复制 Bundle ID", "Copy Bundle ID")) {
                onCopy(app.bundleID, L("已复制 Bundle ID", "Bundle ID copied"))
            }
            Button(L("复制应用路径", "Copy App Path")) {
                onCopy(app.appPath, L("已复制应用路径", "App path copied"))
            }
            if app.isRemovable {
                Divider()
                Button(L("卸载应用…", "Uninstall App…"), role: .destructive) {
                    onRequestUninstall()
                }
            }
        }
    }

    // MARK: - Expanded Detail Drawer

    private var expandedDrawer: some View {
        let displayPath = app.appPath.replacingOccurrences(of: NSHomeDirectory(), with: "~")

        return VStack(alignment: .leading, spacing: 10) {
            Rectangle()
                .fill(DS.Palette.hairline)
                .frame(height: 0.6)

            // Metadata + Compact Action Pills
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.bundleID)
                            .font(DS.Typography.code)
                            .foregroundStyle(.primary.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("·")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                        Text(L("本体 \(PulseBarHygiene.fmtBytes(app.appBytes))", "App \(PulseBarHygiene.fmtBytes(app.appBytes))"))
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Text(displayPath)
                        .font(DS.Typography.code)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 6)

                Button {
                    onReveal(app.appPath)
                } label: {
                    Label(L("在 Finder 定位", "Reveal"), systemImage: "folder")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(DS.Palette.cardFill, in: Capsule())
                        .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.6))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                Button(action: onRequestUninstall) {
                    Label(isMaintaining ? L("卸载中…", "Removing…") : L("卸载…", "Uninstall…"), systemImage: "trash")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(app.isRemovable ? DS.Palette.danger : .secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            (app.isRemovable ? DS.Palette.danger.opacity(0.11) : DS.Palette.surfaceSubtle),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(app.isRemovable ? DS.Palette.danger.opacity(0.28) : DS.Palette.hairline, lineWidth: 0.6)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isMaintaining || !app.isRemovable)
            }

            // Associated Files Breakdown
            if app.leftovers.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary.opacity(0.75))
                    Text(L("未在常见用户目录中检测到同名 Bundle ID 的关联文件（其他自定义位置可能仍有数据）",
                           "No matching associated files found in standard Library folders (custom locations may still hold data)"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DS.Palette.cardFill.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(DS.Palette.hairline, lineWidth: 0.5)
                )
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L("可能关联的用户文件 · \(app.leftovers.count) 项（\(PulseBarHygiene.fmtBytes(app.leftoverBytes))）",
                               "Possibly Associated Files · \(app.leftovers.count) items (\(PulseBarHygiene.fmtBytes(app.leftoverBytes)))"))
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(L("点击右侧图标可在 Finder 核对", "Inspect in Finder before removing"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(app.leftovers.enumerated()), id: \.element.id) { idx, lf in
                            if idx > 0 {
                                Rectangle()
                                    .fill(DS.Palette.hairline.opacity(0.7))
                                    .frame(height: 0.5)
                                    .padding(.horizontal, 8)
                            }
                            leftoverRow(lf)
                        }
                    }
                    .background(DS.Palette.cardFill.opacity(0.75), in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                            .strokeBorder(DS.Palette.hairline, lineWidth: 0.5)
                    )
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 11)
    }

    private func leftoverRow(_ lf: PulseBarUninstaller.LeftoverItem) -> some View {
        let style = Self.kindStyle(lf.kind)
        let shortPath = lf.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")

        return HStack(spacing: 8) {
            Text(style.label)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(style.color)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(style.color.opacity(0.11), in: Capsule())
                .frame(minWidth: 54, alignment: .center)

            Text(shortPath)
                .font(DS.Typography.code)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(lf.path)

            Spacer(minLength: 6)

            Text(PulseBarHygiene.fmtBytes(lf.bytes))
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(1)

            Button {
                onReveal(lf.path)
            } label: {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(DS.Palette.surfaceSubtle, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("在 Finder 中定位此文件", "Reveal in Finder"))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
    }

    private static func kindStyle(_ raw: String) -> (label: String, color: Color) {
        switch raw {
        case "支持文件": return (L("支持文件", "Support"), DS.Palette.accent)
        case "缓存": return (L("缓存", "Cache"), DS.Palette.teal)
        case "网络缓存": return (L("网络缓存", "HTTP"), DS.Palette.teal)
        case "偏好设置": return (L("偏好设置", "Prefs"), DS.Palette.indigo)
        case "窗口状态": return (L("窗口状态", "State"), .secondary)
        case "沙盒容器": return (L("沙盒容器", "Container"), DS.Palette.warning)
        case "日志": return (L("日志", "Logs"), .secondary)
        case "启动项": return (L("启动项", "Launch"), DS.Palette.danger)
        default: return (raw, .secondary)
        }
    }
}
