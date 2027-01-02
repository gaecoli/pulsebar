import SwiftUI
import AppKit

// Lightweight bounded icon cache (~20KB per 36pt @2x bitmap icon, cleared on panel hide for zero idle RSS).
enum AppIconCache {
    static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 96
        return c
    }()

    static func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        let raw = NSWorkspace.shared.icon(forFile: path)
        let ptSize: CGFloat = 36
        let pxSize = Int(ptSize * 2)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxSize,
            pixelsHigh: pxSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return raw
        }
        rep.size = NSSize(width: ptSize, height: ptSize)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            raw.draw(
                in: NSRect(x: 0, y: 0, width: ptSize, height: ptSize),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: NSSize(width: ptSize, height: ptSize))
        img.addRepresentation(rep)
        cache.setObject(img, forKey: key)
        return img
    }

    static func clear() {
        cache.removeAllObjects()
    }
}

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
        UninstallStageView(store: store)
    }

    var startupDoctorStage: some View {
        VStack(spacing: DS.Spacing.md) {
            maintenanceStartupCard
            maintenancePortsCard
            maintenanceChromeShieldCard
            maintenanceDoctorCard
        }
    }

    // MARK: - 1. 健康分 + 4 格一键操作栏

    var maintenanceHeroCard: some View {
        let hs = store.healthScore
        let scoreColor: Color = hs.score >= 85 ? DS.Palette.success : (hs.score >= 65 ? DS.Palette.warning : DS.Palette.danger)
        let warns = store.doctorLines.filter { !$0.ok }.count
        let safeBytes = store.analyzeReport?.safeCleanBytes ?? 0
        let instBytes = store.analyzeReport?.installerBytes ?? 0
        let purgeBytes = store.purgeArtifacts.reduce(Int64(0)) { $0 + $1.bytes }

        return LiquidGlassCard(padding: 12) {
            VStack(spacing: 10) {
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
                            .monospacedDigit()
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
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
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
                            .background(safeBytes > 0 ? DS.Palette.success.opacity(0.12) : DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(safeBytes > 0 ? DS.Palette.success.opacity(0.28) : DS.Palette.hairline, lineWidth: 0.6))
                            .foregroundStyle(safeBytes > 0 ? DS.Palette.success : .secondary)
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
                            .background(instBytes > 0 ? DS.Palette.warning.opacity(0.14) : DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(instBytes > 0 ? DS.Palette.warning.opacity(0.28) : DS.Palette.hairline, lineWidth: 0.6))
                            .foregroundStyle(instBytes > 0 ? DS.Palette.warning : .secondary)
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
                            .background(purgeBytes > 0 ? DS.Palette.indigo.opacity(0.12) : DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(purgeBytes > 0 ? DS.Palette.indigo.opacity(0.26) : DS.Palette.hairline, lineWidth: 0.6))
                            .foregroundStyle(purgeBytes > 0 ? DS.Palette.indigo : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMaintaining || purgeBytes == 0)
                    .help(L("将可重建的项目构建产物移入废纸篓（node_modules / target / .build / dist）", "Move rebuildable build artifacts to Trash (node_modules / target / .build / dist)"))
                }
            }
        }
    }


    // MARK: - 2A. 空间清理与分析（左栏）

    var maintenanceCleanCard: some View {
        LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    CardIconBadge(systemName: "sparkles", tint: DS.Palette.accent)
                    Text(L("空间清理与分析", "Storage Cleaner"))
                        .font(DS.Typography.sectionTitle)
                    Spacer()
                    if let rep = store.analyzeReport, rep.whitelistCount > 0 {
                        Text(L("白名单 \(rep.whitelistCount)", "Protected \(rep.whitelistCount)"))
                            .font(.system(size: 9.5))
                            .monospacedDigit()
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
                                .font(.system(size: 9.5, weight: .medium))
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
                    compactLoadingRow(L("正在分析缓存与安装包…", "Analyzing caches & installers…"))
                }
            }
        }
    }

    func cleanCategoryRow(_ cat: PulseBarHygiene.AnalyzeCategory) -> some View {
        let sizeStr = PulseBarHygiene.fmtBytes(cat.bytes) + (cat.truncated ? "+" : "")
        let badge = cat.cleanableByDefault ? L("可清", "Safe") : (cat.id == "installers" ? L("安装包", "Installer") : L("参考", "Info"))
        let tint: Color = cat.cleanableByDefault ? DS.Palette.accent : (cat.id == "installers" ? DS.Palette.warning : .secondary)
        return HStack(spacing: 5) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(cat.label)
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                    Text(badge)
                        .font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(tint.opacity(0.15), in: Capsule())
                        .foregroundStyle(tint)
                }
                Text(L("\(cat.itemCount) 项 · \(cat.detail)", "\(cat.itemCount) items · \(cat.detail)"))
                    .font(.system(size: 9.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            Text(sizeStr)
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
            if let openPath = cat.openPath {
                Button {
                    store.revealInFinder(path: openPath)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(DS.Palette.surfaceSubtle, in: Circle())
                        .overlay(Circle().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .help(L("在 Finder 中打开", "Reveal in Finder"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
    }


    // MARK: - 3. 项目构建产物清理（借鉴 mo purge）

    var maintenancePurgeCard: some View {
        let items = store.purgeArtifacts
        let total = items.reduce(Int64(0)) { $0 + $1.bytes }

        return LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    CardIconBadge(systemName: "shippingbox.fill", tint: DS.Palette.indigo)
                    Text(L("构建产物清理", "Build Artifact Purge"))
                        .font(DS.Typography.sectionTitle)
                    if total > 0 {
                        Text(L("\(items.count) 项 · \(PulseBarHygiene.fmtBytes(total))", "\(items.count) items · \(PulseBarHygiene.fmtBytes(total))"))
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(DS.Palette.indigo)
                    }
                    Spacer()
                    Text("node_modules / target / .build / dist")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                if (store.isScanningPurge || !store.hasCompletedInitialMaintenance) && items.isEmpty {
                    compactLoadingRow(L("正在极速扫描项目构建产物…", "Scanning project build artifacts…"))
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
                                        .background(DS.Palette.danger.opacity(0.14), in: Capsule())
                                        .foregroundStyle(DS.Palette.danger)
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isMaintaining)
                                .help(L("移入废纸篓（可随时还原）", "Move to Trash (reversible)"))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5.5)
                            .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                        }
                    }
                }
            }
        }
    }

}
