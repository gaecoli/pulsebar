import SwiftUI

extension PopoverView {
    // MARK: - Tab 1: 概览

    var overviewTab: some View {
        VStack(spacing: DS.Spacing.md) {
            let hostAlerts = (store.live?.alerts ?? []).filter { $0.category != "network" }
            if !hostAlerts.isEmpty {
                LiquidGlassCard(padding: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(hostAlerts) { a in
                            HStack(spacing: 6) {
                                Image(systemName: a.level == "error" ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(a.level == "error" ? .red : .orange)
                                    .font(.system(size: 10.5))
                                Text(a.message).font(.system(size: 10.5)).lineLimit(2)
                            }
                        }
                    }
                }
            }

            LiquidGlassCard(padding: 11) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text(L("系统资源", "System Resources"))
                            .font(DS.Typography.sectionTitle)
                        if let tempC = store.hostSoCTempC {
                            let tCol: Color = tempC >= 82 ? DS.Palette.danger : (tempC >= 62 ? DS.Palette.warning : DS.Palette.success)
                            HStack(spacing: 3) {
                                Circle().fill(tCol).frame(width: 5, height: 5)
                                Text(String(format: "%.0f°C", tempC))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                        }
                        let hs = store.healthScore
                        let hCol: Color = hs.score >= 85 ? DS.Palette.success : (hs.score >= 65 ? DS.Palette.warning : DS.Palette.danger)
                        Button {
                            store.openMaintenanceTab()
                        } label: {
                            Text(L("健康 \(hs.score)", "Health \(hs.score)"))
                                .font(.system(size: 9.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(hCol)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(hCol.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(L("系统健康分（点击进入「清理优化」）", "Health score (click to open Cleaner)"))
                        Spacer()
                        Text(String(format: L("%d核 · 负载 %.2f", "%d cores · load %.2f"), store.hostCPUCores, store.hostLoad1))
                            .font(DS.Typography.meta)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        var parts = [
                            String(format: "CPU %.1f%%", store.nativeCPUUsedPct ?? 0),
                            String(format: "Mem %.1f%% (%.1f/%.0fG)", store.nativeMemUsedPct ?? 0, store.nativeMemUsedGB ?? 0, store.hostMemTotalGB),
                            String(format: "Disk %.1f%% (%.1fG free)", store.finderDiskUsedPct ?? 0, store.finderDiskFreeGB ?? 0)
                        ]
                        if let t = store.hostSoCTempC { parts.append(String(format: "%.0f°C", t)) }
                        if let w = store.hostBatteryWatts, abs(w) >= 0.2 { parts.append(String(format: "%+.1fW", w)) }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(parts.joined(separator: " · "), forType: .string)
                        store.showToast(L("已复制系统摘要", "Copied system summary"))
                    }
                    .help(L("点击复制当前系统摘要", "Copy system summary"))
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
                        let diskFree = store.finderDiskFreeGB ?? 0
                        CompactRingGauge(
                            title: L("磁盘", "Disk"),
                            pct: diskPct,
                            sub: String(format: "%.2f GB", diskFree),
                            icon: nil,
                            colors: gaugeColors(diskPct, defaultPair: [DS.Palette.tealSoft, DS.Palette.teal])
                        )
                        if store.hostBatteryPct > 0 || store.hostBatteryHealthPct > 0 {
                            let batSub: String = {
                                if let w = store.hostBatteryWatts, abs(w) >= 0.2 {
                                    return w > 0 ? String(format: "+%.1fW", w) : String(format: "%.1fW", w)
                                }
                                if let aw = store.hostAdapterWatts, store.hostCharging {
                                    return L("\(aw)W 电源", "\(aw)W AC")
                                }
                                return store.hostBatteryHealthPct > 0 ? L("健康\(store.hostBatteryHealthPct)%", "Health \(store.hostBatteryHealthPct)%") : (store.hostCharging ? L("充电中", "Charging") : L("电池", "Battery"))
                            }()
                            CompactRingGauge(
                                title: L("电量", "Battery"),
                                pct: Double(store.hostBatteryPct),
                                sub: batSub,
                                icon: store.hostCharging ? "bolt.fill" : nil,
                                colors: store.hostBatteryPct <= 20 ? [DS.Palette.warning, DS.Palette.danger] : [DS.Palette.success.opacity(0.75), DS.Palette.success]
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
                            Image(systemName: store.hostCharging ? "battery.100percent.bolt" : "battery.100percent")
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
                            if let aw = store.hostAdapterWatts, store.hostCharging {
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
                LiquidGlassCard(padding: 9) {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "bolt.batteryblock.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(DS.Palette.success)
                            Text(L("蓝牙电量", "Bluetooth"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(hw.btBatteries) { bt in
                                    let iconName: String = {
                                        switch bt.kind {
                                        case "keyboard": return "keyboard.fill"
                                        case "mouse": return "computermouse.fill"
                                        case "trackpad": return "rectangle.and.hand.point.up.left.filled"
                                        case "headphones": return "airpodspro"
                                        case "gamepad": return "gamecontroller.fill"
                                        case "speaker": return "hifispeaker.fill"
                                        default: return "wave.3.right.circle.fill"
                                        }
                                    }()
                                    let pctCol: Color = {
                                        guard let p = bt.percent else { return DS.Palette.success }
                                        if p <= 10 { return DS.Palette.danger }
                                        if p <= 20 { return DS.Palette.warning }
                                        return DS.Palette.success
                                    }()
                                    HStack(spacing: 5) {
                                        Image(systemName: iconName)
                                            .font(.system(size: 10))
                                            .foregroundStyle(pctCol)
                                        Text(bt.name)
                                            .font(.system(size: 10, weight: .medium))
                                            .lineLimit(1)
                                        if bt.isCharging {
                                            Image(systemName: "bolt.fill")
                                                .font(.system(size: 8))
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
                                            Text(L("已连", "On"))
                                                .font(.system(size: 9))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(DS.Palette.surfaceSubtle, in: Capsule())
                                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.6))
                                }
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.selectedTab = .devices
                    }
                    .help(L("点击进入「设备控制」查看全部外设", "Open Devices to view all peripherals"))
                }
            }

            LiveNetworkCard(
                store: store,
                fmtSpeed: fmtSpeed,
                fmtSpeedShort: fmtSpeedShort,
                smoothCurvePath: smoothCurvePath
            )

            quickActionsCard

            LiquidGlassCard {
                VStack(alignment: .leading, spacing: 8) {
                    if !store.activeAgents.isEmpty {
                        HStack(spacing: 6) {
                            Text("Agent")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 5) {
                                    ForEach(store.activeAgents, id: \.self) { ag in
                                        HStack(spacing: 3.5) {
                                            Circle().fill(DS.Palette.success).frame(width: 5, height: 5)
                                            Text(ag)
                                                .font(.system(size: 10, weight: .medium))
                                                .lineLimit(1)
                                        }
                                        .fixedSize(horizontal: true, vertical: true)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(Color.white.opacity(0.1), in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                    let displayProcs: [ProcInfo] = procSort == .mem ? store.topMemProcs : store.topCPUProcs
                    if !store.activeAgents.isEmpty {
                        Divider().opacity(0.2)
                    }
                    HStack(spacing: 4) {
                        Text(L("高占用进程", "Top Processes"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            procSort = .cpu
                        } label: {
                            HStack(spacing: 2.5) {
                                Text("CPU")
                                if procSort == .cpu {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 7.5, weight: .bold))
                                }
                            }
                            .font(.system(size: 9.5, weight: procSort == .cpu ? .bold : .medium))
                            .foregroundStyle(procSort == .cpu ? DS.Palette.accent : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(procSort == .cpu ? DS.Palette.accent.opacity(0.16) : Color.clear, in: Capsule())
                            .frame(width: 52, alignment: .trailing)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            procSort = .mem
                        } label: {
                            HStack(spacing: 2.5) {
                                Text(L("内存", "MEM"))
                                if procSort == .mem {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 7.5, weight: .bold))
                                }
                            }
                            .font(.system(size: 9.5, weight: procSort == .mem ? .bold : .medium))
                            .foregroundStyle(procSort == .mem ? DS.Palette.accent : Color.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(procSort == .mem ? DS.Palette.accent.opacity(0.16) : Color.clear, in: Capsule())
                            .frame(width: 52, alignment: .trailing)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    if displayProcs.isEmpty {
                        Text(L("采集中…", "Sampling…"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 2)
                    } else {
                        LocalHoverHost { hoveredProcID, setHoveredProc in
                            ForEach(displayProcs) { p in
                                let isHov = hoveredProcID == p.id
                                let isProt = MachMetricsService.isProtectedProcess(pid: p.pid, name: p.name)
                                HStack(spacing: 4) {
                                    Text(p.name).font(.system(size: 11)).lineLimit(1)
                                    Spacer()
                                    Text(String(format: "%.1f%%", p.cpuPct))
                                        .font(.system(size: 11, weight: procSort == .cpu ? .semibold : .regular))
                                        .monospacedDigit()
                                        .foregroundStyle(procSort == .cpu ? Color.primary : Color.secondary)
                                        .frame(width: 52, alignment: .trailing)
                                    if isHov {
                                        if isProt {
                                            Label(L("保护", "Guard"), systemImage: "lock.fill")
                                                .font(.system(size: 9, weight: .medium))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 52, alignment: .trailing)
                                        } else if let pid = p.pid {
                                            Button {
                                                store.stopProcess(pid: pid, name: p.name)
                                            } label: {
                                                Text(L("停止", "Stop"))
                                                    .font(.system(size: 9.5, weight: .bold))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 1.5)
                                                    .background(Color.red.opacity(0.85), in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                            .frame(width: 52, alignment: .trailing)
                                        }
                                    } else {
                                        Text(p.memMB >= 1024 ? String(format: "%.1fG", p.memMB / 1024.0) : String(format: "%.0fM", p.memMB))
                                            .font(.system(size: 10.5, weight: procSort == .mem ? .semibold : .regular))
                                            .monospacedDigit()
                                            .foregroundStyle(procSort == .mem ? Color.primary : Color.secondary)
                                            .frame(width: 52, alignment: .trailing)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    let next: String? = inside ? p.id : (hoveredProcID == p.id ? nil : hoveredProcID)
                                    if hoveredProcID != next { setHoveredProc(next) }
                                }
                                .contextMenu {
                                    if let pid = p.pid {
                                        Button(L("复制 PID (\(pid))", "Copy PID (\(pid))")) {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString("\(pid)", forType: .string)
                                            store.showToast(L("已复制 PID \(pid)", "Copied PID \(pid)"))
                                        }
                                        if let path = MachMetricsService.processPath(pid: pid) {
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
                                                store.stopProcess(pid: pid, name: p.name)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }


    var quickActionsCard: some View {
        let info = store.currentAITZ
        let shortRegion = (info.label.components(separatedBy: " · ").first ?? info.tz)
            .replacingOccurrences(of: "·", with: " · ")
        return LiquidGlassCard(padding: 10) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 5) {
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                    Text(L("环境隔离", "Timezone Guard"))
                        .font(DS.Typography.sectionTitle)
                        .foregroundStyle(.primary)
                    Spacer()
                    HStack(spacing: 4) {
                        Image(systemName: "globe.americas.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(DS.Palette.accent)
                        Text(shortRegion)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(DS.Palette.accent.opacity(0.09), in: Capsule())
                    .overlay(Capsule().strokeBorder(DS.Palette.accent.opacity(0.20), lineWidth: 0.6))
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

    // Smooth monotone cubic Bezier spline (horizontal tangents = silky curves with zero below-zero overshoot).
    private func smoothCurvePath(points: [CGPoint], closedToBottom bottomY: CGFloat?) -> Path {
        Path { p in
            guard let first = points.first else { return }
            if let bottomY {
                p.move(to: CGPoint(x: first.x, y: bottomY))
                p.addLine(to: first)
            } else {
                p.move(to: first)
            }
            for i in 1..<points.count {
                let prev = points[i - 1]
                let cur = points[i]
                let midX = (prev.x + cur.x) * 0.5
                p.addCurve(
                    to: cur,
                    control1: CGPoint(x: midX, y: prev.y),
                    control2: CGPoint(x: midX, y: cur.y)
                )
            }
            if let bottomY, let last = points.last {
                p.addLine(to: CGPoint(x: last.x, y: bottomY))
                p.closeSubpath()
            }
        }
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

// Isolated Live Network card: hovering scrubs ONLY an O(1) index overlay (zero OverviewTabView or Bezier path recomputation!).
private struct LiveNetworkCard: View {
    let store: MonitorStore
    let fmtSpeed: (Double) -> String
    let fmtSpeedShort: (Double) -> String
    let smoothCurvePath: ([CGPoint], CGFloat?) -> Path

    @State private var hoveredIdx: Int? = nil

    var body: some View {
        let series = store.netSeries
        let safeIdx = hoveredIdx.flatMap { ($0 >= 0 && $0 < series.count) ? $0 : nil }
        let hoveredPt = safeIdx.map { series[$0] }
        let displayRx = hoveredPt?.rx ?? store.nativeNetRxKBps
        let displayTx = hoveredPt?.tx ?? store.nativeNetTxKBps
        let maxVal = max(10.0, series.reduce(0.0) { max($0, max($1.rx, $1.tx)) } * 1.15)

        LiquidGlassCard(padding: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(hoveredPt != nil ? L("网速 · \(hoveredPt!.timeLabel)", "Network · \(hoveredPt!.timeLabel)") : L("实时网速", "Live Network"))
                        .font(DS.Typography.sectionTitle)
                        .lineLimit(1)
                    if let netInfo = store.localNetInfo {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(netInfo.ipv4, forType: .string)
                            store.showToast(L("已复制局域网 IP \(netInfo.ipv4)", "Copied LAN IP \(netInfo.ipv4)"))
                        } label: {
                            Text("LAN \(netInfo.ipv4)")
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(DS.Palette.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(DS.Palette.accent.opacity(0.10), in: Capsule())
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help(L("点击复制局域网 IP (\(netInfo.interface))", "Click to copy LAN IP (\(netInfo.interface))"))
                    }
                    if let egress = store.summary?.network?.aiExitTZ {
                        let egressText = (egress.ip?.isEmpty == false)
                            ? "WAN \(egress.ip!)"
                            : [egress.country, egress.city].compactMap { $0 }.joined(separator: " ")
                        if !egressText.isEmpty {
                            Button {
                                let val = (egress.ip?.isEmpty == false) ? egress.ip! : egressText
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(val, forType: .string)
                                store.showToast(L("已复制出口信息 \(val)", "Copied egress \(val)"))
                            } label: {
                                Text(egressText)
                                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(DS.Palette.success)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.success.opacity(0.10), in: Capsule())
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .help(L("点击复制出口 IP / 节点", "Click to copy egress IP / region"))
                        }
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 10) {
                        Label(fmtSpeed(displayRx), systemImage: "arrow.down")
                            .foregroundStyle(DS.Palette.success)
                        Label(fmtSpeed(displayTx), systemImage: "arrow.up")
                            .foregroundStyle(DS.Palette.accent)
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                }

                GeometryReader { geo in
                    let w = max(geo.size.width, 1)
                    let hgt = max(geo.size.height, 1)
                    let count = max(series.count, 2)
                    let lastID = series.last?.id ?? -1

                    ZStack(alignment: .topLeading) {
                        NetCurvesLayer(
                            series: series,
                            lastID: lastID,
                            width: w,
                            height: hgt,
                            maxVal: maxVal,
                            smoothCurvePath: smoothCurvePath
                        )
                        .equatable()

                        if let hi = safeIdx, let hp = hoveredPt {
                            let hx = count > 1 ? CGFloat(hi) / CGFloat(count - 1) * w : w
                            let ry = hgt - CGFloat(min(max(hp.rx / maxVal, 0), 1)) * (hgt - 4) - 2
                            let ty = hgt - CGFloat(min(max(hp.tx / maxVal, 0), 1)) * (hgt - 4) - 2
                            Path { p in
                                p.move(to: CGPoint(x: hx, y: 0))
                                p.addLine(to: CGPoint(x: hx, y: hgt))
                            }
                            .stroke(Color.primary.opacity(0.28), style: StrokeStyle(lineWidth: 0.9, dash: [2, 2]))
                            Circle().fill(DS.Palette.success).frame(width: 5.5, height: 5.5).position(x: hx, y: ry)
                            Circle().fill(DS.Palette.accent).frame(width: 4.5, height: 4.5).position(x: hx, y: ty)
                        }

                        Text(fmtSpeedShort(maxVal))
                            .font(.system(size: 8, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 2)
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            guard !series.isEmpty else { return }
                            let relX = min(max(loc.x / w, 0), 1)
                            let idx = min(max(Int(round(relX * Double(series.count - 1))), 0), series.count - 1)
                            if hoveredIdx != idx { hoveredIdx = idx }
                        case .ended:
                            if hoveredIdx != nil { hoveredIdx = nil }
                        }
                    }
                }
                .frame(height: 42)
            }
            .transaction { $0.animation = nil }
        }
    }
}

private struct NetCurvesLayer: View, Equatable {
    let series: [NetPoint]
    let lastID: Int
    let width: CGFloat
    let height: CGFloat
    let maxVal: Double
    let smoothCurvePath: ([CGPoint], CGFloat?) -> Path

    static func == (lhs: NetCurvesLayer, rhs: NetCurvesLayer) -> Bool {
        lhs.series.count == rhs.series.count
            && lhs.lastID == rhs.lastID
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.maxVal == rhs.maxVal
    }

    var body: some View {
        let count = max(series.count, 2)
        let xAt: (Int) -> CGFloat = { i in
            count > 1 ? CGFloat(i) / CGFloat(count - 1) * width : width
        }
        let yAt: (Double) -> CGFloat = { v in
            height - CGFloat(min(max(v / maxVal, 0), 1)) * (height - 4) - 2
        }
        ZStack(alignment: .topLeading) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: height * 0.5))
                p.addLine(to: CGPoint(x: width, y: height * 0.5))
            }
            .stroke(Color.primary.opacity(0.07), lineWidth: 0.6)

            if series.count >= 2 {
                let rxPts = series.enumerated().map { CGPoint(x: xAt($0.offset), y: yAt($0.element.rx)) }
                let txPts = series.enumerated().map { CGPoint(x: xAt($0.offset), y: yAt($0.element.tx)) }

                smoothCurvePath(rxPts, height)
                    .fill(LinearGradient(colors: [DS.Palette.success.opacity(0.18), DS.Palette.success.opacity(0.0)], startPoint: .top, endPoint: .bottom))

                smoothCurvePath(txPts, height)
                    .fill(LinearGradient(colors: [DS.Palette.accent.opacity(0.10), DS.Palette.accent.opacity(0.0)], startPoint: .top, endPoint: .bottom))

                smoothCurvePath(rxPts, nil)
                    .stroke(DS.Palette.success, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))

                smoothCurvePath(txPts, nil)
                    .stroke(DS.Palette.accent.opacity(0.85), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
            }
        }
        .drawingGroup()
    }
}
