import SwiftUI

extension PopoverView {
    // MARK: - Tab 1: 概览

    var overviewTab: some View {
        VStack(spacing: DS.Spacing.md) {
            if !store.ledger.ledgerRecoveryBlocked,
               let ws = store.ledgerWriteStatus, ws.isBlocked {
                LiquidGlassCard(padding: 9) {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DS.Palette.warning)
                            .font(.system(size: 11))
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(ws.mainBlocked
                                 ? L("AI 账本写入受阻", "AI ledger write blocked")
                                 : L("AI 账本备份受阻", "AI ledger backup blocked"))
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(ws.detail)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            let hostAlerts = (store.live?.alerts ?? []).filter { $0.category != "network" }
            if !hostAlerts.isEmpty {
                LiquidGlassCard(padding: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(hostAlerts) { a in
                            HStack(spacing: 6) {
                                Image(systemName: a.level == "error" ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(a.level == "error" ? DS.Palette.danger : DS.Palette.warning)
                                    .font(.system(size: 10.5))
                                Text(a.message).font(.system(size: 10.5)).lineLimit(2)
                            }
                        }
                    }
                }
            }

            LiquidGlassCard(padding: 12) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 7) {
                        CardIconBadge(systemName: "bolt.fill", tint: DS.Palette.accent)
                        Text(L("系统资源", "System Resources"))
                            .font(DS.Typography.sectionTitle)
                        if let tempC = store.hostSoCTempC {
                            let tCol: Color = tempC >= 82 ? DS.Palette.quotaCritical : (tempC >= 65 ? DS.Palette.quotaLow : DS.Palette.accent)
                            HStack(spacing: 4) {
                                Circle().fill(tCol).frame(width: 5, height: 5)
                                Text(String(format: "%.0f°C", tempC))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                        }
                        let hs = store.healthScore
                        let hDot: Color = hs.score >= 85 ? DS.Palette.accent : (hs.score >= 65 ? DS.Palette.quotaLow : DS.Palette.quotaCritical)
                        let hText: Color = hs.score >= 85 ? .secondary : (hs.score >= 65 ? DS.Palette.quotaLowText : DS.Palette.quotaCriticalText)
                        Button {
                            store.openMaintenanceTab()
                        } label: {
                            HStack(spacing: 4) {
                                Circle().fill(hDot).frame(width: 5, height: 5)
                                Text(L("健康 \(hs.score)", "Health \(hs.score)"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(hText)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .help(L("系统健康分（点击进入「清理优化」）", "Health score (click to open Cleaner)"))
                        Spacer()
                        Text(String(format: L("%d核 · 负载 %.2f", "%d cores · load %.2f"), store.hostCPUCores, store.hostLoad1))
                            .font(DS.Typography.meta)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button {
                            var parts: [String] = [
                                String(format: "CPU %.1f%%", store.nativeCPUUsedPct ?? 0),
                                String(format: "Mem %.1f%% (%.1f/%.0fG)", store.nativeMemUsedPct ?? 0, store.nativeMemUsedGB ?? 0, store.hostMemTotalGB),
                                store.finderDiskUsedPct.map { String(format: "Disk %.1f%% (%.1fG free)", $0, store.finderDiskFreeGB ?? 0) } ?? "Disk —"
                            ]
                            if let t = store.hostSoCTempC { parts.append(String(format: "%.0f°C", t)) }
                            if let w = store.hostBatteryWatts, abs(w) >= 0.2 { parts.append(String(format: "%+.1fW", w)) }
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(parts.joined(separator: " · "), forType: .string)
                            store.showToast(L("已复制系统摘要", "Copied system summary"))
                        } label: {
                            HStack(spacing: 3.5) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 9.5, weight: .medium))
                                Text(L("复制摘要", "Copy"))
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.55))
                            .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("复制系统摘要", "Copy system summary"))
                        .help(L("复制当前系统摘要", "Copy system summary"))
                    }
                    HStack(spacing: 4) {
                        let cpuPct = store.nativeCPUUsedPct ?? 0
                        let memPct = store.nativeMemUsedPct ?? 0
                        let memSub = store.nativeMemUsedGB.map { String(format: "%.1f/%.0fG", $0, store.hostMemTotalGB) } ?? String(format: "%.0f GB", store.hostMemTotalGB)
                        CompactRingGauge(
                            title: "CPU",
                            pct: cpuPct,
                            sub: String(format: L("%d核·%.1f", "%dc·%.1f"), store.hostCPUCores, store.hostLoad1),
                            icon: nil,
                            colors: gaugeColors(cpuPct, defaultPair: [DS.Palette.accentSoft, DS.Palette.accent])
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.14)) {
                                showCPUDetail.toggle()
                                if showCPUDetail { store.refreshComputeBreakdown() }
                            }
                        }
                        .help(L("点击展开 P/E 核与 GPU 详情", "Click for P/E cores & GPU"))
                        CompactRingGauge(
                            title: L("内存", "Memory"),
                            pct: memPct,
                            sub: memSub,
                            icon: nil,
                            colors: gaugeColors(memPct, defaultPair: [DS.Palette.indigoSoft, DS.Palette.indigo])
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.14)) {
                                showMemDetail.toggle()
                                if showMemDetail { store.refreshMemoryBreakdown() }
                            }
                        }
                        .help(L("点击展开内存明细（Active / Wired / Compressed / Swap）", "Click to toggle memory breakdown"))
                        let diskPct = store.finderDiskUsedPct ?? 0
                        let diskFree = store.finderDiskFreeGB
                        CompactRingGauge(
                            title: L("磁盘", "Disk"),
                            pct: diskPct,
                            sub: diskFree.map { String(format: "%.2f GB", $0) } ?? "—",
                            icon: nil,
                            colors: gaugeColors(diskPct, defaultPair: [DS.Palette.sky.opacity(0.75), DS.Palette.sky]),
                            unavailable: diskFree == nil
                        )
                        if store.hostBatteryPct > 0 || store.hostBatteryHealthPct > 0 {
                            let batSub: String = {
                                if let w = store.hostBatteryWatts, abs(w) >= 0.2 {
                                    return w > 0 ? String(format: "+%.1fW", w) : String(format: "%.1fW", w)
                                }
                                if let aw = store.hostAdapterWatts, store.hostCharging || store.hostOnAC {
                                    return L("\(aw)W 电源", "\(aw)W AC")
                                }
                                if store.hostBatteryHealthPct > 0 {
                                    return L("健康\(store.hostBatteryHealthPct)%", "Health \(store.hostBatteryHealthPct)%")
                                }
                                if store.hostCharging { return L("充电中", "Charging") }
                                if store.hostOnAC { return L("已接电源", "On AC") }
                                return L("电池", "Battery")
                            }()
                            CompactRingGauge(
                                title: L("电量", "Battery"),
                                pct: Double(store.hostBatteryPct),
                                sub: batSub,
                                icon: store.hostCharging ? "bolt.fill" : (store.hostOnAC ? "powerplug.fill" : nil),
                                colors: store.hostBatteryPct <= 20
                                    ? [DS.Palette.quotaLow, DS.Palette.quotaCritical]
                                    : [DS.Palette.success.opacity(0.75), DS.Palette.success]
                            )
                        } else {
                            CompactRingGauge(
                                title: L("电源", "Power"),
                                pct: 100,
                                sub: L("已通电", "AC Power"),
                                icon: nil,
                                colors: [DS.Palette.success.opacity(0.65), DS.Palette.success],
                                isACPower: true
                            )
                        }
                    }

                    if showCPUDetail, let cb = store.computeBreakdown {
                        Divider().opacity(0.18)
                        HStack(spacing: 10) {
                            if cb.perfCores > 0 || cb.effCores > 0 {
                                HStack(spacing: 4) {
                                    Circle().fill(DS.Palette.accent).frame(width: 5.5, height: 5.5)
                                    Text(L("性能核 \(cb.perfCores)P", "\(cb.perfCores)P"))
                                        .font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                                    Text("·").foregroundStyle(.tertiary)
                                    Circle().fill(DS.Palette.teal).frame(width: 5.5, height: 5.5)
                                    Text(L("能效核 \(cb.effCores)E", "\(cb.effCores)E"))
                                        .font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                                }
                            }
                            Spacer()
                            if let gpu = cb.gpuUtilPct {
                                HStack(spacing: 4) {
                                    Circle().fill(DS.Palette.indigo).frame(width: 5.5, height: 5.5)
                                    Text("GPU \(gpu)%")
                                        .font(.system(size: 9.5, weight: .semibold)).monospacedDigit()
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    if showMemDetail, let mb = store.memBreakdown {
                        Divider().opacity(0.18)
                        HStack(spacing: 8) {
                            memDetailChip(L("活跃", "Active"), mb.activeGB, DS.Palette.indigo)
                            memDetailChip(L("联动", "Wired"), mb.wiredGB, DS.Palette.accent)
                            memDetailChip(L("压缩", "Comp"), mb.compressedGB, DS.Palette.warning)
                            memDetailChip("Swap", mb.swapUsedGB, mb.swapUsedGB >= 1 ? DS.Palette.danger : .secondary)
                        }
                        .padding(.vertical, 2)
                    }

                    if store.hostBatteryHealthPct > 0 || store.hostBatteryCycles > 0 {
                        Divider().opacity(0.18)
                        HStack(spacing: 8) {
                            Image(systemName: store.hostCharging ? "battery.100percent.bolt" : (store.hostOnAC ? "powerplug.fill" : "battery.100percent"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(store.hostBatteryHealthPct >= 80 ? DS.Palette.success : DS.Palette.warning)
                            if store.hostBatteryHealthPct > 0 {
                                Text(L("健康度 \(store.hostBatteryHealthPct)%", "Health \(store.hostBatteryHealthPct)%"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .monospacedDigit()
                            }
                            if store.hostBatteryCycles > 0 {
                                Text(L("· 循环 \(store.hostBatteryCycles) 次", "· \(store.hostBatteryCycles) cycles"))
                                    .font(.system(size: 10))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let aw = store.hostAdapterWatts, store.hostCharging || store.hostOnAC {
                                Text(L("\(aw)W 电源", "\(aw)W AC"))
                                    .font(.system(size: 9.5))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            if let w = store.hostBatteryWatts, abs(w) >= 0.2 {
                                Text(w > 0 ? String(format: "+%.1fW", w) : String(format: "%.1fW", w))
                                    .font(.system(size: 10, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(w > 0 ? DS.Palette.success : .secondary)
                            }
                        }
                    }
                }
            }

            if !hw.btBatteries.isEmpty {
                let prioritizedBT = hw.btBatteries.sorted { a, b in
                    let aLow = (a.percent ?? 101) <= 20
                    let bLow = (b.percent ?? 101) <= 20
                    if aLow != bLow { return aLow }
                    let aHas = (a.percent != nil || a.detail != nil)
                    let bHas = (b.percent != nil || b.detail != nil)
                    if aHas != bHas { return aHas }
                    return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                }
                let maxInlineBT = 3
                let visibleBT = Array(prioritizedBT.prefix(maxInlineBT))
                let overflowBT = Array(prioritizedBT.dropFirst(maxInlineBT))
                LiquidGlassCard(padding: 9) {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(DS.Palette.accent)
                            Text(L("蓝牙", "Bluetooth"))
                                .font(DS.Typography.sectionTitle)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(visibleBT) { bt in
                                    let iconName: String = {
                                        switch bt.kind {
                                        case "keyboard": return "keyboard"
                                        case "mouse": return "computermouse"
                                        case "trackpad": return "rectangle.and.hand.point.up.left"
                                        case "headphones": return "airpodspro"
                                        case "gamepad": return "gamecontroller"
                                        case "speaker": return "hifispeaker"
                                        default: return "dot.radiowaves.right"
                                        }
                                    }()
                                    let isLow = (bt.percent ?? 100) <= 20
                                    let pctCol: Color = {
                                        guard let p = bt.percent else { return .secondary }
                                        if p <= 10 { return DS.Palette.quotaCriticalText }
                                        if p <= 20 { return DS.Palette.quotaLowText }
                                        return .secondary
                                    }()
                                    HStack(spacing: 5) {
                                        Image(systemName: iconName)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(isLow ? pctCol : .secondary)
                                        Text(bt.name)
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if bt.isCharging {
                                            Image(systemName: "bolt.fill")
                                                .font(.system(size: 8.5))
                                                .foregroundStyle(DS.Palette.warning)
                                        }
                                        if let detail = bt.detail {
                                            Text(detail)
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(pctCol)
                                        } else if let pct = bt.percent {
                                            Text("\(pct)%")
                                                .font(.system(size: 10, weight: .semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(pctCol)
                                        } else {
                                            HStack(spacing: 3) {
                                                Circle()
                                                    .fill(DS.Palette.success)
                                                    .frame(width: 5, height: 5)
                                                Text(L("已连", "On"))
                                                    .font(.system(size: 9.5, weight: .medium))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 8.5)
                                    .padding(.vertical, 3.5)
                                    .background(DS.Palette.surfaceSubtle, in: Capsule())
                                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.6))
                                }
                            }
                        }
                        if !overflowBT.isEmpty {
                            let tip = overflowBT.map { b in
                                if let d = b.detail { return "\(b.name) \(d)" }
                                if let p = b.percent { return "\(b.name) \(p)%" }
                                return b.name
                            }.joined(separator: " · ")
                            HStack(spacing: 2) {
                                Text("+\(overflowBT.count)")
                                    .font(.system(size: 10, weight: .semibold))
                                    .monospacedDigit()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .bold))
                            }
                            .foregroundStyle(DS.Palette.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(DS.Palette.accent.opacity(0.11), in: Capsule())
                            .fixedSize()
                            .help(tip)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.selectedTab = .devices
                    }
                    .help(L("点击进入「设备控制」查看全部外设", "Open Devices to view all peripherals"))
                }
            }

            LiveNetworkCard(store: store, fmtSpeed: fmtSpeed)

            quickActionsCard

            TopProcessesCard(store: store)
        }
    }


    var quickActionsCard: some View {
        let info = store.currentAITZ
        let shortRegion = (info.label.components(separatedBy: " · ").first ?? info.tz)
            .replacingOccurrences(of: "·", with: " · ")
        return LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    CardIconBadge(systemName: "bolt.shield.fill", tint: DS.Palette.accent)
                    Text(L("环境隔离", "Timezone Guard"))
                        .font(DS.Typography.sectionTitle)
                        .foregroundStyle(.primary)
                    Spacer()
                    HStack(spacing: 4.5) {
                        Image(systemName: "globe.americas.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(DS.Palette.accent)
                        Text(shortRegion)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(DS.Palette.surfaceSubtle, in: Capsule())
                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.6))
                    .help(L("当前 AI 出口区域：\(info.tz)", "Current AI egress timezone: \(info.tz)"))
                }
                HStack(spacing: 8) {
                    isolatedTerminalMenu(label: L("隔离启动", "Launch Isolated"))
                        .frame(maxWidth: .infinity)

                    Button(action: { store.launchIsolatedChrome() }) {
                        HStack(spacing: 5) {
                            Image(systemName: "safari")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(L("隔离浏览器", "Isolated Browser"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(DS.Palette.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.accent.opacity(0.24), lineWidth: 0.6))
                        .foregroundStyle(DS.Palette.accent)
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                }
                HStack(spacing: 6) {
                    quickMiniBtn(L("清 DNS", "Flush DNS"), icon: "arrow.triangle.2.circlepath") { store.flushDNS() }
                    quickMiniBtn(L("清洁", "Wipe"), icon: "sparkles") { store.startCleanScreen() }
                    quickMiniBtn(L("维护", "Clean"), icon: "wrench.and.screwdriver") { store.openMaintenanceTab() }
                    quickMiniBtn(L("息屏", "Lock"), icon: "lock") { store.sleepDisplay() }
                }
            }
        }
    }

    func isolatedTerminalMenu(label: String) -> some View {
        let apps = store.availableAIApps
        let terms = store.availableTerminals
        return Menu {
            if !apps.isEmpty {
                Section(L("自动对齐应用", "Auto-Guard Apps")) {
                    ForEach(apps) { app in
                        let checked = store.isAppAutoGuarded(app.bundleID)
                        Button {
                            store.toggleAutoGuardApp(app)
                        } label: {
                            if checked {
                                Label(app.name, systemImage: "checkmark")
                            } else {
                                Text(app.name)
                            }
                        }
                    }
                }
            }
            if !terms.isEmpty {
                Section(L("打开隔离终端", "Isolated Terminals")) {
                    ForEach(terms) { t in
                        Button(t.name) {
                            store.launchIsolatedTerminal(appID: t.id)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "bolt.shield")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.6))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
    }

    private func memDetailChip(_ label: String, _ gb: Double, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text(String(format: "%.1fG", gb))
                .font(.system(size: 9.5, weight: .semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func compactLoadingRow(_ message: String) -> some View {
        CompactLoadingRow(message: message)
    }

    func quickMiniBtn(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: icon).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.secondary)
                Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

}

// Shared lightweight native loading row (zero custom animations / zero GPU cost)
struct CompactLoadingRow: View {
    let message: String
    var body: some View {
        HStack(spacing: 7) {
            ProgressView()
                .controlSize(.mini)
            Text(message)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }
}

// Lightweight bounded icon cache for Top Processes (resolves .app bundle icon ONCE per process name; 0 syscalls on subsequent ticks).
@MainActor
enum ProcessIconCache {
    private enum Entry {
        case image(NSImage)
        case symbol(String)
    }

    private static var cache: [String: Entry] = [:]

    static func clear() {
        cache.removeAll(keepingCapacity: false)
    }

    static func iconOrSymbol(pid: Int32?, name: String) -> (image: NSImage?, symbol: String) {
        if let hit = cache[name] {
            switch hit {
            case .image(let img): return (img, "app.dashed")
            case .symbol(let sym): return (nil, sym)
            }
        }
        if cache.count >= 48 {
            cache.removeAll(keepingCapacity: true)
        }
        if let pid {
            if let app = NSRunningApplication(processIdentifier: pid), let img = app.icon {
                cache[name] = .image(img)
                return (img, "app.dashed")
            }
            if let path = MachMetricsService.processPath(pid: pid),
               let appRange = path.range(of: ".app/") {
                let bundlePath = String(path[..<appRange.upperBound].dropLast())
                let img = NSWorkspace.shared.icon(forFile: bundlePath)
                cache[name] = .image(img)
                return (img, "app.dashed")
            }
        }
        let low = name.lowercased()
        let sym: String
        if low.contains("swift") || low.contains("clang") || low.contains("node") || low.contains("python") || low.contains("cargo") || low.contains("rustc") || low.contains("go") || low.contains("git") || low.contains("zsh") || low.contains("bash") || low.contains("bun") || low.contains("deno") || low.contains("java") || low.contains("claude") || low.contains("codex") || low.contains("opencode") {
            sym = "terminal.fill"
        } else if low.contains("window") || low.contains("finder") || low.contains("dock") || low.contains("mds") || low.contains("kernel") || low.contains("launchd") || low.contains("coreaudio") || low.contains("spotlight") {
            sym = "gearshape.fill"
        } else {
            sym = "cpu"
        }
        cache[name] = .symbol(sym)
        return (nil, sym)
    }
}

// Isolated Top Processes card: zero GeometryReader, zero per-row .onHover state churn (0% CPU on rapid mouse scrubbing!).
private struct TopProcessesCard: View {
    let store: MonitorStore
    @State private var procSort: ProcSort = .cpu
    @State private var expandedProcKey: String?

    private func fmtMem(_ mb: Double) -> String {
        mb >= 1024 ? String(format: "%.1fG", mb / 1024.0) : String(format: "%.0fM", mb)
    }

    var body: some View {
        let displayProcs: [ProcInfo] = procSort == .mem ? store.topMemProcs : store.topCPUProcs
        let maxCPU = max(25.0, displayProcs.map(\.cpuPct).max() ?? 25.0)
        let maxMem = max(512.0, displayProcs.map(\.memMB).max() ?? 512.0)

        LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                // Header row: Title + Active Agent chips + Segmented CPU/MEM toggle
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        CardIconBadge(systemName: "chart.bar.xaxis", tint: DS.Palette.indigo)
                        Text(L("高占用进程", "Top Processes"))
                            .font(DS.Typography.sectionTitle)
                            .lineLimit(1)
                            .fixedSize()
                        Text({
                            switch store.systemProcessStatus {
                            case .localOnly: return L("点击进程看说明", "Click row for info")
                            case .loading: return L("系统补采中", "Sampling system")
                            case .sampled: return L("点击进程看用途", "Click any row for info")
                            case .failed: return L("补采失败", "System sample failed")
                            case .identityUnavailable: return L("系统身份不可验证·列表可能不完整", "System identities unverifiable; list may be incomplete")
                            }
                        }())
                            .font(DS.Typography.meta)
                            .foregroundStyle(.secondary)
                            .help(L("点击任意进程可展开查看它是做什么的、为什么会出现以及处理建议。概览打开时约每 8–12 秒补采系统进程；系统快照进程采用加权 CPU 与驻留内存（RSS），排序仅供参考。", "Click any process row to see what it does, why it's active, and safety guidance. System processes are sampled every 8–12s while Overview is open; snapshot processes use weighted CPU and RSS."))
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 2) {
                        Button {
                            procSort = .cpu
                        } label: {
                            Text("CPU")
                                .font(.system(size: 9.5, weight: procSort == .cpu ? .semibold : .medium))
                                .foregroundStyle(procSort == .cpu ? DS.Palette.accent : Color.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(procSort == .cpu ? DS.Palette.accent.opacity(0.15) : Color.clear, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            procSort = .mem
                        } label: {
                            Text(L("内存", "Mem"))
                                .font(.system(size: 9.5, weight: procSort == .mem ? .semibold : .medium))
                                .foregroundStyle(procSort == .mem ? DS.Palette.indigo : Color.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(procSort == .mem ? DS.Palette.indigo.opacity(0.15) : Color.clear, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(2)
                    .background(DS.Palette.surfaceSubtle, in: Capsule())
                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                }

                if displayProcs.isEmpty {
                    CompactLoadingRow(message: L("正在采集进程占用…", "Sampling top processes…"))
                } else {
                    // Subtle aligned column headers
                    HStack(spacing: 8) {
                        Text(L("进程与用途", "Process & Role"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(procSort == .cpu ? L("CPU 占比", "CPU Load") : L("内存占比", "Mem Share"))
                            .frame(width: 112, alignment: .leading)
                        Text("CPU")
                            .frame(width: 52, alignment: .trailing)
                        Text(L("内存", "Mem"))
                            .frame(width: 48, alignment: .trailing)
                        Color.clear.frame(width: 20, height: 1)
                    }
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)

                    VStack(spacing: 4.5) {
                        ForEach(displayProcs) { p in
                            let rowKey = "\(p.pid ?? -1)|\(p.name)"
                            let isExpanded = expandedProcKey == rowKey
                            let isProt = p.systemSample == true || MachMetricsService.isProtectedProcess(pid: p.pid, name: p.name)
                            let resolvedIcon = ProcessIconCache.iconOrSymbol(pid: p.pid, name: p.name)
                            let hasAppIcon = resolvedIcon.image != nil
                            // Resolve executable path lazily ONLY when row is expanded (0 syscalls during ticks)
                            let expandedPath: String? = (isExpanded && p.systemSample != true && p.pid != nil)
                                ? MachMetricsService.processPath(pid: p.pid!)
                                : nil
                            let info = ProcessCatalog.describe(
                                name: p.name,
                                isSystemSample: p.systemSample == true,
                                isProtected: isProt,
                                hasAppIcon: hasAppIcon,
                                resolvedPath: expandedPath
                            )
                            let frac: Double = procSort == .cpu
                                ? min(max(p.cpuPct / maxCPU, 0), 1)
                                : min(max(p.memMB / maxMem, 0), 1)
                            let barColor: Color = {
                                if procSort == .cpu {
                                    if p.cpuPct >= 85 { return DS.Palette.quotaCritical }
                                    if p.cpuPct >= 45 { return DS.Palette.quotaLow }
                                    return DS.Palette.quotaNormal
                                } else {
                                    if p.memMB >= 4096 { return DS.Palette.quotaCritical }
                                    if p.memMB >= 2048 { return DS.Palette.quotaLow }
                                    return DS.Palette.indigo
                                }
                            }()
                            let cpuTextCol: Color = {
                                guard procSort == .cpu else { return .secondary }
                                if p.cpuPct >= 85 { return DS.Palette.quotaCriticalText }
                                if p.cpuPct >= 45 { return DS.Palette.quotaLowText }
                                return .primary
                            }()

                            VStack(alignment: .leading, spacing: 0) {
                                HStack(spacing: 8) {
                                    // 1. Real app icon OR semantic color-tinted glyph for system daemons
                                    if let nsImg = resolvedIcon.image {
                                        Image(nsImage: nsImg)
                                            .resizable()
                                            .interpolation(.high)
                                            .frame(width: 18, height: 18)
                                    } else {
                                        Image(systemName: info.symbol)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(info.tint)
                                            .frame(width: 18, height: 18)
                                            .background(info.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                                    }

                                    // 2. Process name + plain-language inline role tag + subtle lock
                                    HStack(spacing: 5) {
                                        Text(p.name)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .layoutPriority(1)
                                        if let role = info.shortRole {
                                            Text(role)
                                                .font(.system(size: 9.5, weight: .regular))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 5.5)
                                                .padding(.vertical, 1)
                                                .background(DS.Palette.cardFill.opacity(0.75), in: Capsule())
                                                .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))
                                                .lineLimit(1)
                                        }
                                        if isProt {
                                            Image(systemName: "lock.fill")
                                                .font(.system(size: 7.5))
                                                .foregroundStyle(.tertiary)
                                                .help(L("系统保护进程", "Protected system process"))
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    // 3. Zero-GeometryReader proportional bar
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(DS.Palette.trackBg)
                                        if frac > 0.005 {
                                            Capsule()
                                                .fill(barColor)
                                                .scaleEffect(x: max(0.03, CGFloat(frac)), y: 1.0, anchor: .leading)
                                        }
                                    }
                                    .frame(width: 112, height: 5.5)

                                    // 4. CPU metric
                                    Text(String(format: "%.1f%%", p.cpuPct))
                                        .font(.system(size: 10.5, weight: procSort == .cpu ? .semibold : .regular))
                                        .monospacedDigit()
                                        .foregroundStyle(cpuTextCol)
                                        .frame(width: 52, alignment: .trailing)

                                    // 5. Memory metric
                                    Text(fmtMem(p.memMB))
                                        .font(.system(size: 10.5, weight: procSort == .mem ? .semibold : .regular))
                                        .monospacedDigit()
                                        .foregroundStyle(procSort == .mem ? .primary : .secondary)
                                        .frame(width: 48, alignment: .trailing)

                                    // 6. Compact action menu
                                    Menu {
                                        Button(isExpanded ? L("收起进程说明", "Hide Process Info") : L("查看进程说明", "What Is This?")) {
                                            expandedProcKey = isExpanded ? nil : rowKey
                                        }
                                        if let pid = p.pid {
                                            Button(L("复制 PID (\(pid))", "Copy PID (\(pid))")) {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString("\(pid)", forType: .string)
                                                store.showToast(L("已复制 PID \(pid)", "Copied PID \(pid)"))
                                            }
                                            if p.systemSample != true, let path = MachMetricsService.processPath(pid: pid) {
                                                Button(L("显示在访达", "Reveal in Finder")) {
                                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                                }
                                                Button(L("复制路径", "Copy Path")) {
                                                    NSPasteboard.general.clearContents()
                                                    NSPasteboard.general.setString(path, forType: .string)
                                                    store.showToast(L("已复制进程路径", "Copied path"))
                                                }
                                            }
                                            Divider()
                                            if isProt {
                                                Text(p.systemSample == true
                                                     ? L("快照进程不可停止", "Snapshot process cannot be stopped")
                                                     : L("系统保护进程", "Protected system process"))
                                            } else if !p.hasCompleteStartIdentity {
                                                Text(L("无法验证进程身份，请刷新后再试", "Cannot verify process identity; refresh and retry"))
                                            } else {
                                                Button(L("停止 \(p.name)", "Stop \(p.name)"), role: .destructive) {
                                                    store.stopProcess(pid: pid, name: p.name,
                                                                      startTimeSec: p.startTimeSec,
                                                                      startTimeUsec: p.startTimeUsec)
                                                }
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 20, height: 18)
                                            .contentShape(Rectangle())
                                    }
                                    .menuStyle(.borderlessButton)
                                    .menuIndicator(.hidden)
                                    .frame(width: 20, height: 18)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    expandedProcKey = isExpanded ? nil : rowKey
                                }

                                // Expandable Plain-Language Process Explainer
                                if isExpanded {
                                    processExplanationPanel(
                                        p: p,
                                        info: info,
                                        resolvedPath: expandedPath
                                    )
                                }
                            }
                            .background(
                                (isExpanded ? DS.Palette.accent.opacity(0.045) : DS.Palette.surfaceSubtle.opacity(0.62)),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(isExpanded ? DS.Palette.accent.opacity(0.26) : DS.Palette.hairline.opacity(0.6), lineWidth: isExpanded ? 0.7 : 0.45)
                            )
                            .help("\(info.whatItDoes)\n\(L("点击展开详细说明", "Click to expand details"))")
                            .contextMenu {
                                Button(isExpanded ? L("收起进程说明", "Hide Process Info") : L("查看进程说明", "What Is This?")) {
                                    expandedProcKey = isExpanded ? nil : rowKey
                                }
                                if let pid = p.pid {
                                    Button(L("复制 PID (\(pid))", "Copy PID (\(pid))")) {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString("\(pid)", forType: .string)
                                        store.showToast(L("已复制 PID \(pid)", "Copied PID \(pid)"))
                                    }
                                    if p.systemSample != true, let path = MachMetricsService.processPath(pid: pid) {
                                        Button(L("显示在访达", "Reveal in Finder")) {
                                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                        }
                                        Button(L("复制路径", "Copy Path")) {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(path, forType: .string)
                                            store.showToast(L("已复制进程路径", "Copied path"))
                                        }
                                    }
                                    if !isProt {
                                        Divider()
                                        Button(L("停止 \(p.name)", "Stop \(p.name)"), role: .destructive) {
                                            store.stopProcess(pid: pid, name: p.name,
                                                              startTimeSec: p.startTimeSec,
                                                              startTimeUsec: p.startTimeUsec)
                                        }
                                        .disabled(!p.hasCompleteStartIdentity)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .transaction { $0.animation = nil }
        }
    }

    private func processExplanationPanel(
        p: ProcInfo,
        info: ProcessExplanation,
        resolvedPath: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6.5) {
            Rectangle()
                .fill(DS.Palette.hairline)
                .frame(height: 0.5)

            HStack(spacing: 6) {
                Text(info.advice)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(info.adviceColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(info.adviceColor.opacity(0.11), in: Capsule())

                Spacer(minLength: 4)

                if let pid = p.pid {
                    Text("PID \(pid)")
                        .font(DS.Typography.code)
                        .foregroundStyle(.secondary)
                }

                if p.systemSample == true {
                    Text(L("系统快照 · 驻留内存(RSS)", "System Snapshot · RSS"))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(DS.Palette.cardFill.opacity(0.8), in: Capsule())
                        .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))
                        .help(L("约每 8–12 秒通过系统快照采样一次；CPU 为加权值，内存为驻留集大小（RSS）。",
                                "Sampled every 8–12s via system snapshot; CPU is weighted and memory is Resident Set Size (RSS)."))
                } else if p.memoryIsRSS == true {
                    Text(L("驻留内存(RSS)", "Resident Memory (RSS)"))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(DS.Palette.cardFill.opacity(0.8), in: Capsule())
                        .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))
                        .help(L("本机原生进程采样：物理占用不可读时回退显示驻留集大小（RSS）。",
                                "Native process sample: fell back to Resident Set Size (RSS) when physical footprint was unavailable."))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                explainerLine(title: L("它是啥", "Role"), body: info.whatItDoes)
                explainerLine(title: L("为何出现", "Why now"), body: info.whyItAppears)
            }

            if let resolvedPath, !resolvedPath.isEmpty {
                HStack(spacing: 6) {
                    Text(resolvedPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(DS.Typography.code)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: resolvedPath)])
                    } label: {
                        Label(L("定位文件", "Reveal"), systemImage: "folder")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(DS.Palette.accent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    private func explainerLine(title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .leading)
            Text(body)
                .font(.system(size: 10))
                .foregroundStyle(.primary.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// Compact single-row Network bar: current Rx/Tx speed + clickable LAN & WAN IP chips (zero GeometryReader / Bezier / hover overhead!).
private struct LiveNetworkCard: View {
    let store: MonitorStore
    let fmtSpeed: (Double) -> String

    var body: some View {
        LiquidGlassCard(padding: 10) {
            HStack(spacing: 7) {
                HStack(spacing: 6) {
                    CardIconBadge(systemName: "network", tint: DS.Palette.accent)
                    Text(L("网络", "Network"))
                        .font(DS.Typography.sectionTitle)
                        .lineLimit(1)
                        .fixedSize()
                }
                if let netInfo = store.localNetInfo {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(netInfo.ipv4, forType: .string)
                        store.showToast(L("已复制局域网 IP \(netInfo.ipv4)", "Copied LAN IP \(netInfo.ipv4)"))
                    } label: {
                        HStack(spacing: 3.5) {
                            Text("LAN")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                            Text(netInfo.ipv4)
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(DS.Palette.surfaceSubtle, in: Capsule())
                        .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .help(L("点击复制局域网 IP (\(netInfo.interface))", "Click to copy LAN IP (\(netInfo.interface))"))
                }
                if let egress = store.summary?.network?.aiExitTZ {
                    let regionText = [egress.country, egress.city].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                    let egressText = (egress.ip?.isEmpty == false)
                        ? egress.ip!
                        : regionText
                    if !egressText.isEmpty {
                        Button {
                            let val = (egress.ip?.isEmpty == false) ? egress.ip! : egressText
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(val, forType: .string)
                            store.showToast(L("已复制公网出口 \(val)", "Copied public egress \(val)"))
                        } label: {
                            HStack(spacing: 3.5) {
                                Text("WAN")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                                Text(egressText)
                                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        }
                        .buttonStyle(.plain)
                        .help(regionText.isEmpty
                              ? L("点击复制公网出口 IP", "Click to copy public egress IP")
                              : L("公网出口 (\(regionText)) · 点击复制", "Public egress (\(regionText)) · Click to copy"))
                    }
                } else if store.summary == nil {
                    if store.ledger.ledgerRecoveryBlocked {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                            Text(L("出口数据不可用", "WAN data unavailable"))
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .foregroundStyle(DS.Palette.quotaLowText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(DS.Palette.quotaLow.opacity(0.10), in: Capsule())
                        .fixedSize()
                        .help(store.ledger.ledgerRecoveryDetail)
                    } else {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text(L("出口", "WAN"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(DS.Palette.surfaceSubtle, in: Capsule())
                        .fixedSize()
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 10) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(DS.Palette.quotaNormal)
                        Text(fmtSpeed(store.nativeNetRxKBps))
                            .foregroundStyle(.primary.opacity(0.86))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .frame(minWidth: 66, alignment: .trailing)

                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(DS.Palette.indigo)
                        Text(fmtSpeed(store.nativeNetTxKBps))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .frame(minWidth: 66, alignment: .trailing)
                }
                .font(.system(size: 10.5, weight: .semibold))
                .monospacedDigit()
                .fixedSize()
                .layoutPriority(1)
            }
            .transaction { $0.animation = nil }
        }
    }
}
