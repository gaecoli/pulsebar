import SwiftUI
import AppKit

extension PopoverView {
    // MARK: - 4. 智能卸载应用（宽屏带占用条 + 展开残留明细）

    var maintenanceUninstallCard: some View {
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
                            Text(L("\(selectedLeftovers) 项可能的关联文件，可展开查看后自行选择", "\(selectedLeftovers) possible associated items; review before removing"))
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
                            pendingUninstallApps = selectedApps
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

                if (store.isScanningApps || !store.hasCompletedInitialMaintenance) && store.installedAppsForUninstall.isEmpty {
                    compactLoadingRow(L("正在扫描 /Applications 与 8 类用户残留目录…", "Scanning /Applications and leftover directories…"))
                        .padding(.vertical, 2)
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
        .alert(L("确认卸载应用？", "Uninstall apps?"), isPresented: Binding(
            get: { !pendingUninstallApps.isEmpty },
            set: { if !$0 { pendingUninstallApps = [] } }
        ), presenting: pendingUninstallApps.isEmpty ? nil : pendingUninstallApps) { apps in
            Button(L("仅移除应用", "Remove apps only"), role: .destructive) {
                selectedUninstallAppIDs.subtract(apps.map(\.id))
                expandedAppID = nil
                store.uninstallApps(apps, includeLeftovers: false)
            }
            if apps.contains(where: { !$0.leftovers.isEmpty }) {
                Button(L("应用和关联文件一起移除", "Remove apps and associated files"), role: .destructive) {
                    selectedUninstallAppIDs.subtract(apps.map(\.id))
                    expandedAppID = nil
                    store.uninstallApps(apps, includeLeftovers: true)
                }
            }
            Button(L("取消", "Cancel"), role: .cancel) {}
        } message: { apps in
            let names = apps.map { "\($0.name) (\($0.appPath))" }.joined(separator: "\n")
            let count = apps.reduce(0) { $0 + $1.leftovers.count }
            Text(L("将移除：\(names)\n发现 \(count) 项可能关联的文件；匹配不代表归属，其中可能包含设置或个人数据。请先展开查看。", "Remove: \(names)\nFound \(count) possibly associated items. A match does not prove ownership; these may contain settings or personal data. Review them first."))
        }
    }

    func uninstallAppRow(_ app: PulseBarUninstaller.InstalledApp, maxBytes: Int64) -> some View {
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
                            ? L("未发现匹配的关联文件", "No matching associated files found")
                            : L("\(app.leftovers.count) 项可能关联 · \(PulseBarHygiene.fmtBytes(app.leftoverBytes))", "\(app.leftovers.count) possible matches · \(PulseBarHygiene.fmtBytes(app.leftoverBytes))")
                    )
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 6)
                ZStack(alignment: .leading) {
                    Capsule().fill(DS.Palette.trackBg)
                    Capsule()
                        .fill(LinearGradient(colors: [DS.Palette.accentSoft, DS.Palette.accent], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, 64 * CGFloat(ratio)))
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
                        Text(L("未发现匹配的关联文件；其他位置可能仍有数据", "No matching files found; other locations may still contain data"))
                            .font(.system(size: 9.2))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(app.leftovers) { lf in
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
                    }

                    Button {
                        pendingUninstallApps = [app]
                    } label: {
                        Label(store.isMaintaining ? L("卸载中…", "Removing…") : L("卸载选项…", "Uninstall options…"), systemImage: "trash")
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

}
