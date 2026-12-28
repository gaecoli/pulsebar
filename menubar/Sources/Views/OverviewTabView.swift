import SwiftUI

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

                        // Pure SwiftUI Path sparkline (zero Charts.framework / MetalPerformanceShaders overhead)
                        GeometryReader { geo in
                            let series = store.netSeries
                            let w = max(geo.size.width, 1)
                            let hgt = max(geo.size.height, 1)
                            let maxVal = max(10.0, series.reduce(0.0) { max($0, max($1.rx, $1.tx)) } * 1.15)
                            let count = max(series.count, 2)
                            let xAt: (Int) -> CGFloat = { i in
                                count > 1 ? CGFloat(i) / CGFloat(count - 1) * w : w
                            }
                            let yAt: (Double) -> CGFloat = { v in
                                hgt - CGFloat(min(max(v / maxVal, 0), 1)) * (hgt - 4) - 2
                            }

                            ZStack(alignment: .topLeading) {
                                // Subtle horizontal guides
                                Path { p in
                                    p.move(to: CGPoint(x: 0, y: hgt * 0.5))
                                    p.addLine(to: CGPoint(x: w, y: hgt * 0.5))
                                }
                                .stroke(Color.primary.opacity(0.07), lineWidth: 0.6)

                                if series.count >= 2 {
                                    // Download area fill
                                    Path { p in
                                        p.move(to: CGPoint(x: xAt(0), y: hgt))
                                        for (i, pt) in series.enumerated() {
                                            p.addLine(to: CGPoint(x: xAt(i), y: yAt(pt.rx)))
                                        }
                                        p.addLine(to: CGPoint(x: xAt(series.count - 1), y: hgt))
                                        p.closeSubpath()
                                    }
                                    .fill(LinearGradient(colors: [Color.green.opacity(0.28), Color.green.opacity(0.0)], startPoint: .top, endPoint: .bottom))

                                    // Download stroke
                                    Path { p in
                                        for (i, pt) in series.enumerated() {
                                            let ptCG = CGPoint(x: xAt(i), y: yAt(pt.rx))
                                            if i == 0 { p.move(to: ptCG) } else { p.addLine(to: ptCG) }
                                        }
                                    }
                                    .stroke(Color.green, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))

                                    // Upload dashed stroke
                                    Path { p in
                                        for (i, pt) in series.enumerated() {
                                            let ptCG = CGPoint(x: xAt(i), y: yAt(pt.tx))
                                            if i == 0 { p.move(to: ptCG) } else { p.addLine(to: ptCG) }
                                        }
                                    }
                                    .stroke(Color.blue.opacity(0.85), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, dash: [3, 2]))

                                    if let hp = hoveredPt, let hi = series.firstIndex(where: { $0.id == hp.id }) {
                                        let hx = xAt(hi)
                                        Path { p in
                                            p.move(to: CGPoint(x: hx, y: 0))
                                            p.addLine(to: CGPoint(x: hx, y: hgt))
                                        }
                                        .stroke(Color.primary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                                        Circle().fill(Color.green).frame(width: 5.5, height: 5.5).position(x: hx, y: yAt(hp.rx))
                                        Circle().fill(Color.blue).frame(width: 4.5, height: 4.5).position(x: hx, y: yAt(hp.tx))
                                    }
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
                                    let targetID = series[idx].id
                                    if hoveredNetID != targetID { hoveredNetID = targetID }
                                case .ended:
                                    hoveredNetID = nil
                                }
                            }
                        }
                        .frame(height: 42)
                    }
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
                        let displayProcs: [(proc: ProcInfo, memMB: Double)] = {
                            if procSort == .mem {
                                let src = (h.topMemProcs?.isEmpty == false) ? h.topMemProcs! : (h.topProcs ?? [])
                                return Array(
                                    src.map { ($0, MachMetricsService.processFootprintMB(pid: $0.pid) ?? $0.memMB) }
                                        .sorted { $0.memMB > $1.memMB }
                                        .prefix(3)
                                )
                            }
                            return Array(
                                (h.topProcs ?? []).prefix(3).map {
                                    ($0, MachMetricsService.processFootprintMB(pid: $0.pid) ?? $0.memMB)
                                }
                            )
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
                            ForEach(displayProcs, id: \.proc.id) { item in
                                let p = item.proc
                                let realMemMB = item.memMB
                                HStack(spacing: 4) {
                                    Text(p.name).font(.system(size: 11)).lineLimit(1)
                                    Spacer()
                                    Text(String(format: "%.1f%%", p.cpuPct))
                                        .font(.system(size: 11, weight: procSort == .cpu ? .semibold : .regular, design: .monospaced))
                                        .foregroundStyle(procSort == .cpu ? Color.primary : Color.secondary)
                                        .frame(width: 52, alignment: .trailing)
                                    Text(realMemMB >= 1024 ? String(format: "%.1fG", realMemMB / 1024.0) : String(format: "%.0fM", realMemMB))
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
