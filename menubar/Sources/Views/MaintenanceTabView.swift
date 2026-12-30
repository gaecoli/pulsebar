import SwiftUI
import AppKit

extension PopoverView {
    // MARK: - Tab 3: 维护 (Flat Single-Scroll Mole Workbench — Zero Nested Sub-Tabs!)

    var maintenanceTab: some View {
        VStack(spacing: 7) {
            maintenanceHeroCard
            maintenanceCleanCard
            maintenanceUninstallCard
            maintenanceStartupCard
            maintenanceDoctorCard
        }
    }

    // MARK: - 1. 健康分 + 一键操作栏

    private var maintenanceHeroCard: some View {
        let hs = store.healthScore
        let scoreColor: Color = hs.score >= 85 ? .mint : (hs.score >= 65 ? .orange : .red)
        let warns = store.doctorLines.filter { !$0.ok }.count
        let safeBytes = store.analyzeReport?.safeCleanBytes ?? 0
        let instBytes = store.analyzeReport?.installerBytes ?? 0

        return LiquidGlassCard(padding: 10) {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .stroke(scoreColor.opacity(0.2), lineWidth: 4.5)
                            .frame(width: 46, height: 46)
                        Circle()
                            .trim(from: 0, to: CGFloat(hs.score) / 100.0)
                            .stroke(scoreColor, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 46, height: 46)
                        Text("\(hs.score)")
                            .font(.system(size: 14.5, weight: .bold, design: .rounded))
                            .foregroundStyle(scoreColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text("系统健康分")
                                .font(.system(size: 12, weight: .semibold))
                            Text(hs.label)
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(scoreColor.opacity(0.16), in: Capsule())
                                .foregroundStyle(scoreColor)
                        }
                        Text(warns == 0 ? "自检全绿 · 内存与存储状态良好" : "发现 \(warns) 项自检告警，建议处理")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Button {
                        store.refreshMaintenance(force: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.10), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("刷新全部维护数据 (⌘R)")
                }

                HStack(spacing: 6) {
                    Button {
                        store.runOptimize()
                    } label: {
                        Label(store.isMaintaining ? "优化中…" : "一键优化", systemImage: "wand.and.stars")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color.cyan.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.cyan.opacity(0.35), lineWidth: 0.6))
                            .foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMaintaining)
                    .help("免 sudo 安全优化：清理旧残留 + 刷新 DNS/Surge + QuickLook 缩略图 + 堆内存回收")

                    Button {
                        store.runSafeClean(includeInstallers: false)
                    } label: {
                        let txt = safeBytes > 0 ? "清理 \(PulseBarHygiene.fmtBytes(safeBytes))" : "清理缓存"
                        Label(txt, systemImage: "trash")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .foregroundStyle(safeBytes > 0 ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMaintaining || safeBytes == 0)

                    if instBytes > 0 {
                        Button {
                            store.runSafeClean(includeInstallers: true)
                        } label: {
                            Label("清安装包", systemImage: "arrow.up.trash")
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isMaintaining)
                        .help("将 ~/Downloads/*.{dmg,pkg,iso} 移入废纸篓（跳过挂载中 DMG）")
                    }
                }
            }
        }
    }

    // MARK: - 2. 空间清理与分析

    private var maintenanceCleanCard: some View {
        LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.cyan)
                    Text("空间清理与分析")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if let rep = store.analyzeReport, rep.whitelistCount > 0 {
                        Text("白名单保护 \(rep.whitelistCount) 项")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                if let rep = store.analyzeReport {
                    if let err = rep.whitelistError {
                        maintenanceCheckRow(ok: false, label: "白名单读取失败（已安全中止）", detail: err)
                    } else if rep.categories.isEmpty {
                        maintenanceCheckRow(ok: true, label: "磁盘非常干净", detail: "未发现无用残留、超期缓存、下载安装包或大开发缓存")
                    } else {
                        VStack(spacing: 4.5) {
                            ForEach(rep.categories, id: \.id) { cat in
                                cleanCategoryRow(cat)
                            }
                        }
                    }
                } else {
                    Text("正在扫描分析…")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                }
            }
        }
    }

    private func cleanCategoryRow(_ cat: PulseBarHygiene.AnalyzeCategory) -> some View {
        let sizeStr = PulseBarHygiene.fmtBytes(cat.bytes) + (cat.truncated ? "+" : "")
        let badge = cat.cleanableByDefault ? "可清理" : (cat.id == "installers" ? "安装包" : "仅评估")
        let tint: Color = cat.cleanableByDefault ? .blue : (cat.id == "installers" ? .orange : .secondary)
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(cat.label)
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(badge)
                        .font(.system(size: 8.8, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(tint.opacity(0.15), in: Capsule())
                        .foregroundStyle(tint)
                }
                Text("\(cat.itemCount) 项 · \(cat.detail)")
                    .font(.system(size: 9.2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(sizeStr)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(tint)
            if let openPath = cat.openPath {
                Button {
                    store.revealInFinder(path: openPath)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("在 Finder 中打开")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 3. 智能卸载应用

    private var maintenanceUninstallCard: some View {
        let q = uninstallSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = q.isEmpty
            ? store.installedAppsForUninstall
            : store.installedAppsForUninstall.filter {
                $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
            }
        let visibleApps = (showAllApps || !q.isEmpty) ? filtered : Array(filtered.prefix(6))

        return LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "trash.square")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text("智能卸载 · \(store.installedAppsForUninstall.count) 个应用")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text("默认移入废纸篓")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    TextField("搜索应用名或 Bundle ID…", text: $uninstallSearch)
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
                .padding(.vertical, 4.5)
                .background(Color.black.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                if store.isScanningApps && store.installedAppsForUninstall.isEmpty {
                    Text("正在扫描 /Applications 与残留目录…")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else if visibleApps.isEmpty {
                    Text("未找到匹配应用")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } else {
                    VStack(spacing: 4.5) {
                        ForEach(visibleApps) { app in
                            uninstallAppRow(app)
                        }
                    }
                    if q.isEmpty && filtered.count > 6 {
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) { showAllApps.toggle() }
                        } label: {
                            Text(showAllApps ? "收起应用列表" : "展开全部 \(filtered.count) 个应用")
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

    private func uninstallAppRow(_ app: PulseBarUninstaller.InstalledApp) -> some View {
        let expanded = expandedAppID == app.id
        let sizeStr = PulseBarHygiene.fmtBytes(app.totalBytes) + (app.appTruncated ? "+" : "")

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(app.name)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                        if app.isRunning {
                            Text("运行中")
                                .font(.system(size: 8.5, weight: .semibold))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.18), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                    Text("\(app.bundleID) · \(app.leftovers.count) 项残留")
                        .font(.system(size: 8.8, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(sizeStr)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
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
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("主程序 · \(PulseBarHygiene.fmtBytes(app.appBytes))")
                            .font(.system(size: 9.2, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("定位") { store.revealInFinder(path: app.appPath) }
                            .font(.system(size: 9.5))
                            .buttonStyle(.plain)
                            .foregroundStyle(.blue)
                    }
                    if app.leftovers.isEmpty {
                        Text("未发现用户目录残留文件")
                            .font(.system(size: 9.2))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(app.leftovers.prefix(6)) { lf in
                            HStack(spacing: 4) {
                                Text("[\(lf.kind)]")
                                    .font(.system(size: 8.8, weight: .medium))
                                    .foregroundStyle(.orange)
                                Text((lf.path as NSString).lastPathComponent)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(PulseBarHygiene.fmtBytes(lf.bytes))
                                    .font(.system(size: 8.8, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if app.leftovers.count > 6 {
                            Text("…以及另外 \(app.leftovers.count - 6) 项残留")
                                .font(.system(size: 8.8))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Button {
                        store.uninstallApp(app, includeLeftovers: true)
                        expandedAppID = nil
                    } label: {
                        Label(store.isMaintaining ? "卸载中…" : "移入废纸篓（含残留）", systemImage: "trash")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(Color.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMaintaining || !app.isRemovable)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5.5)
        .background(Color.white.opacity(expanded ? 0.10 : 0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // MARK: - 4. 开机启动项

    private var maintenanceStartupCard: some View {
        LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "power.circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.green)
                    Text("开机启动项 · \(store.startupItems.count) 项")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text("launchctl 可逆开关")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }

                if store.startupItems.isEmpty {
                    maintenanceCheckRow(ok: true, label: "无用户 LaunchAgents", detail: "~/Library/LaunchAgents 下暂无启动项")
                } else {
                    VStack(spacing: 4.5) {
                        ForEach(store.startupItems) { item in
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(item.running ? Color.green : (item.enabled ? Color.orange : Color.secondary.opacity(0.4)))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.program)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(item.enabled ? .primary : .secondary)
                                    Text(item.label)
                                        .font(.system(size: 8.8, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    store.revealInFinder(path: item.plistPath)
                                } label: {
                                    Image(systemName: "doc.text.magnifyingglass")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("在 Finder 中显示 plist")

                                Button {
                                    store.toggleStartupItem(item)
                                } label: {
                                    Text(item.enabled ? "禁用" : "启用")
                                        .font(.system(size: 10, weight: .semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background((item.enabled ? Color.orange : Color.green).opacity(0.18), in: Capsule())
                                        .foregroundStyle(item.enabled ? .orange : .green)
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isMaintaining || !item.editable)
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

    // MARK: - 5. 系统自检（9 项）

    private var maintenanceDoctorCard: some View {
        let warns = store.doctorLines.filter { !$0.ok }.count
        return LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: warns == 0 ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(warns == 0 ? .mint : .orange)
                    Text(warns == 0 ? "系统自检 · 全部通过 (\(store.doctorLines.count))" : "系统自检 · \(warns) 项告警")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button {
                        let text = store.doctorLines.map { "[\($0.ok ? "PASS" : "WARN")] \($0.label): \($0.detail)" }.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        store.showToast("自检报告已复制")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("复制自检报告")
                }

                if store.doctorLines.isEmpty {
                    Text("正在执行自检…")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                } else {
                    let sorted = store.doctorLines.sorted { !$0.ok && $1.ok }
                    VStack(spacing: 4) {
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
        let iconColor: Color = ok ? Color.mint : Color.orange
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
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 9.2))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
