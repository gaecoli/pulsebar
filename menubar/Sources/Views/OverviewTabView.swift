import SwiftUI
import Charts

extension PopoverView {
    // MARK: - Tab 1: 概览

    var overviewTab: some View {
        VStack(spacing: 7) {
            if let live = store.live {
                let h = live.host

                // Overview only shows non-network alerts (host/quota/agent); Surge node errors stay in 网络 tab
                let hostAlerts = (live.alerts ?? []).filter { $0.category != "network" }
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

                LiquidGlassCard(padding: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text("系统资源")
                                .font(.system(size: 11, weight: .semibold))
                            if hw.thermalState != .nominal {
                                let (tLbl, tCol): (String, Color) = {
                                    switch hw.thermalState {
                                    case .fair: return ("温热", .yellow)
                                    case .serious: return ("偏热", .orange)
                                    case .critical: return ("过热降频", .red)
                                    default: return ("正常", .green)
                                    }
                                }()
                                Label(tLbl, systemImage: "thermometer.medium")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(tCol)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(tCol.opacity(0.14), in: Capsule())
                            }
                            Spacer()
                            Text(String(format: "%d核 · 负载 %.2f", h.cpuCores, h.load1))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            let cpuPct = store.nativeCPUUsedPct ?? h.cpuUsedPct
                            let memPct = store.nativeMemUsedPct ?? h.memUsedPct
                            let memSub = store.nativeMemUsedGB.map { String(format: "%.1f/%.0fG", $0, h.memTotalGB) } ?? String(format: "%.0f GB", h.memTotalGB)
                            CompactRingGauge(
                                title: "CPU",
                                pct: cpuPct,
                                sub: String(format: "%d核·%.1f", h.cpuCores, h.load1),
                                icon: nil,
                                colors: gaugeColors(cpuPct, defaultPair: [.cyan, .blue])
                            )
                            CompactRingGauge(
                                title: "内存",
                                pct: memPct,
                                sub: memSub,
                                icon: nil,
                                colors: gaugeColors(memPct, defaultPair: [.indigo, .purple])
                            )
                            let diskPct = store.finderDiskUsedPct ?? h.diskUsedPct
                            let diskFree = store.finderDiskFreeGB ?? h.diskFreeGB
                            CompactRingGauge(
                                title: "磁盘",
                                pct: diskPct,
                                sub: String(format: "%.2f GB", diskFree),
                                icon: nil,
                                colors: gaugeColors(diskPct, defaultPair: [.mint, .teal])
                            )
                            if h.batteryPct > 0 || h.batteryHealthPct > 0 {
                                CompactRingGauge(
                                    title: "电量",
                                    pct: Double(h.batteryPct),
                                    sub: h.batteryHealthPct > 0 ? "健康\(h.batteryHealthPct)%" : (h.charging ? "充电中" : "电池"),
                                    icon: h.charging ? "bolt.fill" : nil,
                                    colors: h.batteryPct <= 20 ? [.orange, .red] : [.green, .mint]
                                )
                            } else {
                                CompactRingGauge(
                                    title: "电源",
                                    pct: 100,
                                    sub: "已通电",
                                    icon: nil,
                                    colors: [.mint, .cyan],
                                    isACPower: true
                                )
                            }
                        }
                    }
                }

                LiquidGlassCard(padding: 8) {
                    let hoveredPt = hoveredNetID.flatMap { id in store.netSeries.first(where: { $0.id == id }) }
                    let displayRx = hoveredPt?.rx ?? h.netRxKBps
                    let displayTx = hoveredPt?.tx ?? h.netTxKBps
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(hoveredPt != nil ? "网速 · \(hoveredPt!.timeLabel)" : "实时网速")
                                .font(.system(size: 11, weight: .semibold))
                            Spacer()
                            HStack(spacing: 10) {
                                Label(fmtSpeed(displayRx), systemImage: "arrow.down")
                                    .foregroundStyle(.green)
                                Label(fmtSpeed(displayTx), systemImage: "arrow.up")
                                    .foregroundStyle(.blue)
                            }
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .contentTransition(.numericText())
                        }

                        Chart(store.netSeries) { pt in
                            AreaMark(x: .value("T", pt.id), y: .value("↓", pt.rx))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(
                                    LinearGradient(colors: [Color.green.opacity(0.32), Color.green.opacity(0.0)], startPoint: .top, endPoint: .bottom)
                                )
                            LineMark(x: .value("T", pt.id), y: .value("↓", pt.rx))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(.green)
                                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                            LineMark(x: .value("T", pt.id), y: .value("↑", pt.tx))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(.blue.opacity(0.85))
                                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 2]))

                            if let hp = hoveredPt, hp.id == pt.id {
                                RuleMark(x: .value("T", hp.id))
                                    .foregroundStyle(Color.primary.opacity(0.4))
                                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
                                PointMark(x: .value("T", hp.id), y: .value("↓", hp.rx))
                                    .foregroundStyle(.green)
                                    .symbolSize(42)
                                PointMark(x: .value("T", hp.id), y: .value("↑", hp.tx))
                                    .foregroundStyle(.blue)
                                    .symbolSize(30)
                            }
                        }
                        .chartXAxis(.hidden)
                        .chartYAxis {
                            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { val in
                                AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                                AxisValueLabel {
                                    if let v = val.as(Double.self) {
                                        Text(fmtSpeedShort(v)).font(.system(size: 8.5, design: .monospaced))
                                    }
                                }
                            }
                        }
                        .chartOverlay { proxy in
                            GeometryReader { geo in
                                Rectangle().fill(.clear).contentShape(Rectangle())
                                    .onContinuousHover { phase in
                                        switch phase {
                                        case .active(let loc):
                                            let series = store.netSeries
                                            guard !series.isEmpty else { return }
                                            let plotFrame = geo[proxy.plotAreaFrame]
                                            let width = max(plotFrame.width, 1)
                                            let relX = min(max((loc.x - plotFrame.origin.x) / width, 0), 1)
                                            let idx = min(max(Int(round(relX * Double(series.count - 1))), 0), series.count - 1)
                                            let targetID = series[idx].id
                                            if hoveredNetID != targetID {
                                                hoveredNetID = targetID
                                            }
                                        case .ended:
                                            hoveredNetID = nil
                                        }
                                    }
                            }
                        }
                        .frame(height: 42)
                    }
                }

                // Quick Surge active exit latency strip (100% dynamic: shows AI exit + top active auto-test winner, zero hardcoded group names)
                if let net = store.summary?.network, let nodes = net.nodes, !nodes.isEmpty {
                    let activeSet: [String] = {
                        var list: [String] = []
                        if let aiNode = net.aiExitTZ?.node, !aiNode.isEmpty { list.append(aiNode) }
                        for v in (net.groups ?? [:]).sorted(by: { $0.key < $1.key }).map(\.value) where !list.contains(v) {
                            list.append(v)
                        }
                        return list
                    }()
                    let picked = activeSet.compactMap { name in nodes.first(where: { $0.name == name }) }
                    let shown = picked.isEmpty ? Array(nodes.prefix(2)) : Array(picked.prefix(2))
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) { tab = .network }
                    } label: {
                        LiquidGlassCard(padding: 7) {
                            HStack(spacing: 7) {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.blue)
                                ForEach(shown) { n in
                                    HStack(spacing: 4) {
                                        Circle().fill(levelColor(n.level)).frame(width: 5.5, height: 5.5)
                                        Text(n.name)
                                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                            .lineLimit(1)
                                        Text(n.ok ? "\(n.rttMs ?? 0)ms" : "ERR")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(levelColor(n.level))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                // Front-and-center Quick Actions & Smart Egress-TZ Isolation (visible immediately, no scrolling!)
                quickActionsCard

                LiquidGlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        if let agents = h.activeAgents, !agents.isEmpty {
                            HStack(spacing: 6) {
                                Text("Agent")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 5) {
                                        ForEach(agents, id: \.self) { ag in
                                            HStack(spacing: 3.5) {
                                                Circle().fill(.green).frame(width: 5, height: 5)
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
                        let displayProcs: [ProcInfo] = {
                            if procSort == .mem {
                                if let mp = h.topMemProcs, !mp.isEmpty { return mp }
                                return (h.topProcs ?? []).sorted { $0.memMB > $1.memMB }
                            }
                            return h.topProcs ?? []
                        }()
                        if !(h.activeAgents ?? []).isEmpty {
                            Divider().opacity(0.2)
                        }
                        HStack(spacing: 4) {
                            Text("Top 进程")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                withAnimation(.easeOut(duration: 0.14)) { procSort = .cpu }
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
                                withAnimation(.easeOut(duration: 0.14)) { procSort = .mem }
                            } label: {
                                HStack(spacing: 2.5) {
                                    Text("内存")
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
                            Text("正在采集实时进程…")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 2)
                        } else {
                            ForEach(displayProcs) { p in
                                HStack(spacing: 4) {
                                    Text(p.name).font(.system(size: 11)).lineLimit(1)
                                    Spacer()
                                    Text(String(format: "%.1f%%", p.cpuPct))
                                        .font(.system(size: 11, weight: procSort == .cpu ? .semibold : .regular, design: .monospaced))
                                        .foregroundStyle(procSort == .cpu ? Color.primary : Color.secondary)
                                        .frame(width: 52, alignment: .trailing)
                                    Text(p.memMB >= 1024 ? String(format: "%.1fG", p.memMB / 1024.0) : String(format: "%.0fM", p.memMB))
                                        .font(.system(size: 10.5, weight: procSort == .mem ? .semibold : .regular, design: .monospaced))
                                        .foregroundStyle(procSort == .mem ? Color.primary : Color.secondary)
                                        .frame(width: 52, alignment: .trailing)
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
        return LiquidGlassCard(padding: 8) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.blue)
                    Text("时区隔离与快捷操作")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(info.label)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    isolatedTerminalMenu(label: "AI 隔离启动")

                    Button(action: { store.launchIsolatedChrome() }) {
                        Label("隔离 Chrome", systemImage: "safari")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .background(Color.cyan.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.cyan.opacity(0.35), lineWidth: 0.6))
                            .foregroundStyle(.blue)
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                HStack(spacing: 6) {
                    quickMiniBtn("清DNS", icon: "arrow.triangle.2.circlepath") { store.flushDNS() }
                    quickMiniBtn("自检", icon: "checkmark.shield") { store.runDoctorCheck() }
                    quickMiniBtn("周报", icon: "doc.on.doc") { store.copyWeeklyReport() }
                    quickMiniBtn("息屏", icon: "lock") { store.sleepDisplay() }
                }
            }
        }
    }

    func isolatedTerminalMenu(label: String) -> some View {
        let apps = store.availableAIApps
        let terms = store.availableTerminals
        return Menu {
            if !apps.isEmpty {
                Section("启动自动对齐出口时区 (勾选即生效)") {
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
                Section("隔离终端 (立即打开)") {
                    ForEach(terms) { t in
                        Button(t.id == "cmux" ? "\(t.name) (推荐)" : t.name) {
                            store.launchIsolatedTerminal(appID: t.id)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "bolt.shield")
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5.5)
            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
    }

    func quickMiniBtn(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
                Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4.5)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    var isolatedLauncherCard: some View {
        let info = store.currentAITZ
        return LiquidGlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("智能时区隔离启动", systemImage: "globe.americas.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.blue)
                    Spacer()
                    Text(info.label)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 8) {
                    isolatedTerminalMenu(label: "AI 隔离启动")

                    Button(action: { store.launchIsolatedChrome() }) {
                        Label("隔离 Chrome", systemImage: "safari")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color.cyan.opacity(0.18), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.cyan.opacity(0.35), lineWidth: 0.6))
                            .foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

}
