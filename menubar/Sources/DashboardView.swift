import SwiftUI
import AppKit
import Charts

// MARK: - Main Liquid Glass Dashboard

enum MonitorTab: String, CaseIterable {
    case overview = "概览"
    case ai = "AI 算力"
    case network = "网络"
    case devices = "设备"

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .ai: return "sparkles"
        case .network: return "dot.radiowaves.left.and.right"
        case .devices: return "display.2"
        }
    }
}

enum TokenRange: String, CaseIterable {
    case today = "今日"
    case d7 = "7天"
    case d30 = "30天"
    case all = "累计"
}

enum ProcSort {
    case cpu
    case mem
}

struct PopoverView: View {
    @ObservedObject var store: MonitorStore
    @ObservedObject private var hw = HardwareController.shared
    @ObservedObject private var speed = SpeedTestController.shared
    var onClose: (() -> Void)? = nil
    @State private var tab: MonitorTab = .overview
    @State private var range: TokenRange = .today
    @State private var procSort: ProcSort = .cpu
    @State private var selectedNodeName: String?
    @State private var hoveredNetID: Int?
    @State private var hoveredDayDate: String?
    @State private var hoveredHour: Int?
    @Namespace private var tabNS

    var body: some View {
        ZStack(alignment: .bottom) {
            VisualEffectBackdrop(material: .hudWindow, blending: .behindWindow)
                .ignoresSafeArea()
            Color(nsColor: .windowBackgroundColor)
                .opacity(0.50)
                .ignoresSafeArea()

            VStack(spacing: 8) {
                headerBar
                if store.hasUpdate, let latest = store.latestVersion {
                    Button(action: { store.performSelfUpgrade() }) {
                        HStack(spacing: 6) {
                            Image(systemName: store.isUpdating ? "arrow.triangle.2.circlepath" : "arrow.down.circle.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text(store.isUpdating ? "正在升级至 v\(latest)…" : "发现新版本 v\(latest) · 点击一键升级")
                                .font(.system(size: 11, weight: .semibold))
                            Spacer()
                            Text("v\(store.currentVersion) → v\(latest)")
                                .font(.system(size: 9.5, design: .monospaced))
                                .opacity(0.85)
                        }
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.blue.opacity(0.38), lineWidth: 0.8))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isUpdating)
                }
                glassTabBar

                if tab == .ai {
                    aiRangeBar
                }

                ScrollView(.vertical, showsIndicators: true) {
                    Group {
                        switch tab {
                        case .overview: overviewTab
                        case .ai: aiTab
                        case .network: networkTab
                        case .devices: devicesTab
                        }
                    }
                    .padding(.vertical, 2)
                    .padding(.trailing, 2)
                }
                .frame(height: tab == .ai ? 441 : 475)

                footerBar
            }
            .padding(12)

            if store.showDoctorSheet {
                doctorOverlayView
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            if let toast = store.toastText {
                Text(toast)
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
                    .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
                    .padding(.bottom, 42)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: 400)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.55), Color.white.opacity(0.12), Color.white.opacity(0.3)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        )
        .onAppear {
            store.setPanelVisible(true)
            hw.refreshOnOpen()
        }
        .onChange(of: tab) { newTab in
            if newTab == .devices {
                hw.refreshOnOpen()
            }
        }
        .onDisappear { store.setPanelVisible(false) }
    }

    private var doctorOverlayView: some View {
        let warns = store.doctorLines.filter { !$0.ok }.count
        return ZStack {
            Color.black.opacity(0.38)
                .ignoresSafeArea()
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.14)) { store.showDoctorSheet = false }
                }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: warns == 0 ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(warns == 0 ? .mint : .orange)
                        .font(.system(size: 14, weight: .bold))
                    Text(warns == 0 ? "系统自检 · 全部通过 (\(store.doctorLines.count)项)" : "系统自检 · \(warns) 项告警")
                        .font(.system(size: 12.5, weight: .bold))
                    Spacer()
                    Button {
                        let text = store.doctorLines.map { "[\($0.ok ? "PASS" : "WARN")] \($0.label): \($0.detail)" }.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        withAnimation(.easeOut(duration: 0.14)) { store.showDoctorSheet = false }
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.12), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("复制自检报告")

                    Button {
                        withAnimation(.easeOut(duration: 0.14)) { store.showDoctorSheet = false }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(Color.white.opacity(0.12), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                }

                Divider().opacity(0.25)

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(store.doctorLines.enumerated()), id: \.offset) { _, item in
                            doctorRow(ok: item.ok, label: item.label, detail: item.detail)
                        }
                    }
                }
                .frame(maxHeight: 370)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .windowBackgroundColor).opacity(0.92))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.9)
            )
            .shadow(color: Color.black.opacity(0.35), radius: 16, y: 6)
            .padding(14)
        }
    }

    private func doctorRow(ok: Bool, label: String, detail: String) -> some View {
        let fg: Color = ok ? Color.primary : Color.orange
        let iconColor: Color = ok ? Color.mint : Color.orange
        let bg: Color = ok ? Color.white.opacity(0.06) : Color.orange.opacity(0.14)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(iconColor)
                .font(.system(size: 11))
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(fg)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 9.5, design: .monospaced))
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

    private var headerBar: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle().fill(presenceColor.opacity(0.28)).frame(width: 15, height: 15)
                Circle().fill(presenceColor).frame(width: 7.5, height: 7.5)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(store.live?.host.deviceLabel ?? "PulseBar")
                    .font(.system(size: 13, weight: .semibold))
                Text(presenceText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let live = store.live {
                Text(shortTime(live.ts))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.1), in: Capsule())
            }
            // Keep-awake coffee duration menu (single click picks duration or turns off)
            Menu {
                Button("常亮") { store.startKeepAwake(seconds: nil, label: "常亮") }
                Divider()
                Button("30 分钟") { store.startKeepAwake(seconds: 1800, label: "30m") }
                Button("1 小时") { store.startKeepAwake(seconds: 3600, label: "1h") }
                Button("2 小时") { store.startKeepAwake(seconds: 7200, label: "2h") }
                Button("4 小时") { store.startKeepAwake(seconds: 14400, label: "4h") }
                if store.keepAwake {
                    Divider()
                    Button("关闭防休眠") { store.stopKeepAwake() }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: store.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 11, weight: .semibold))
                    if let badge = store.keepAwakeBadge {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    }
                }
                .foregroundStyle(store.keepAwake ? .orange : .primary)
                .padding(.horizontal, store.keepAwake ? 7 : 0)
                .frame(minWidth: 24, minHeight: 24)
                .background(store.keepAwake ? Color.orange.opacity(0.22) : Color.white.opacity(0.12), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.6))
                .contentShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(store.keepAwake ? "防休眠已开启 (\(store.keepAwakeBadge ?? "∞"))，点击切换时长或关闭" : "点击选择防休眠时长")

            // Manual refresh
            Button(action: { store.triggerRefresh() }) {
                Image(systemName: store.isRefreshing ? "hourglass" : "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.12), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.6))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("立即刷新 (15s节流)")

            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("收起浮窗 (⌘⇧M 随时呼出)")
            }
        }
    }

    private var glassTabBar: some View {
        HStack(spacing: 4) {
            ForEach(MonitorTab.allCases, id: \.self) { t in
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { tab = t }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: t.icon)
                            .font(.system(size: 11, weight: .medium))
                        Text(t.rawValue)
                            .font(.system(size: 12, weight: tab == t ? .semibold : .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6.5)
                    .background {
                        if tab == t {
                            Capsule()
                                .fill(Color.white.opacity(0.22))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 0.8))
                                .shadow(color: Color.black.opacity(0.08), radius: 4, y: 2)
                                .matchedGeometryEffect(id: "activeTab", in: tabNS)
                        }
                    }
                    .foregroundStyle(tab == t ? .primary : .secondary)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3.5)
        .background(Color.black.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6))
    }

    // MARK: - Tab 1: 概览

    private var overviewTab: some View {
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

                // Quick Surge active exit latency strip (clickable -> 网络 tab)
                if let net = store.summary?.network, let nodes = net.nodes, !nodes.isEmpty {
                    let activeNames = [net.groups?["TW自动"], net.groups?["US自动"]].compactMap { $0 }
                    let picked = activeNames.compactMap { name in nodes.first(where: { $0.name == name }) }
                    let shown = picked.isEmpty ? Array(nodes.prefix(2)) : picked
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
                        if !displayProcs.isEmpty {
                            Divider().opacity(0.2)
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
                                    .foregroundStyle(procSort == .cpu ? Color.cyan : Color.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(procSort == .cpu ? Color.cyan.opacity(0.16) : Color.clear, in: Capsule())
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
                                    .foregroundStyle(procSort == .mem ? Color.cyan : Color.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(procSort == .mem ? Color.cyan.opacity(0.16) : Color.clear, in: Capsule())
                                    .frame(width: 52, alignment: .trailing)
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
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

    // MARK: - Tab 2: AI 算力

    private var aiRangeBar: some View {
        HStack(spacing: 4) {
            ForEach(TokenRange.allCases, id: \.self) { r in
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { range = r }
                } label: {
                    Text(r.rawValue)
                        .font(.system(size: 11, weight: range == r ? .semibold : .regular))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .background(range == r ? Color.white.opacity(0.2) : Color.clear, in: Capsule())
                        .foregroundStyle(range == r ? .primary : .secondary)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.black.opacity(0.12), in: Capsule())
    }

    private var aiTab: some View {
        VStack(spacing: 10) {
            aiHeroCard
            isolatedLauncherCard

            if range == .d7 || range == .d30 {
                tokenTrendChartCard
            }

            modelBreakdownCard
            quotasCard
        }
    }

    // MARK: - Tab 4: 设备（显示器亮度 / 音频输出 / 蓝牙外设 / 热状态）

    private var devicesTab: some View {
        VStack(spacing: 10) {
            // 1. Displays & Brightness (External DDC/CI + Built-in DisplayServices + Software fallback)
            LiquidGlassCard {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        HStack(spacing: 5) {
                            Image(systemName: hw.hasExternalDisplay ? "display.2" : "sun.max.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.orange)
                            Text("显示器亮度")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        Button {
                            hw.refreshOnOpen(forceCapabilities: true)
                            store.showToast("已重新检测显示器与外设")
                        } label: {
                            Label("重检", systemImage: "arrow.clockwise")
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    if hw.displays.isEmpty {
                        Text("未检测到可控显示器")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(hw.displays) { disp in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Image(systemName: disp.isBuiltIn ? "laptopcomputer" : "display")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(disp.isBuiltIn ? Color.secondary : Color.blue)
                                    Text(disp.name)
                                        .font(.system(size: 11, weight: .semibold))
                                        .lineLimit(1)
                                    Text(disp.mode.rawValue)
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(disp.mode == .ddcHardware ? Color.green : Color.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                    Spacer()
                                    Button {
                                        onClose?()
                                        hw.startDeadPixelTest(displayID: disp.id)
                                    } label: {
                                        Label("测坏点", systemImage: "checkerboard.rectangle")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.primary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.primary.opacity(0.08), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .help("在「\(disp.name)」全屏启动坏点与均匀度检测（左键/空格切换，ESC/右键退出）")
                                    Text("\(Int(round(disp.brightness * 100)))%")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .frame(width: 34, alignment: .trailing)
                                }
                                Slider(
                                    value: Binding(
                                        get: { disp.brightness },
                                        set: { hw.setBrightness(displayID: disp.id, value: $0) }
                                    ),
                                    in: 0.05...1.0
                                )
                                .controlSize(.small)

                                // Dynamically discovered DDC/CI Input Sources (VCP 0x60) — never hardcoded!
                                if !disp.inputSources.isEmpty {
                                    HStack(spacing: 4) {
                                        Text("信号源")
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 34, alignment: .leading)
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 4) {
                                                ForEach(disp.inputSources) { src in
                                                    let active = disp.currentInput == src.code
                                                    Button {
                                                        hw.setInputSource(displayID: disp.id, code: src.code)
                                                        store.showToast("已切换 \(disp.name) 至 \(src.label)")
                                                    } label: {
                                                        Text(src.label)
                                                            .font(.system(size: 9.5, weight: active ? .bold : .medium))
                                                            .foregroundStyle(active ? Color.white : Color.primary)
                                                            .padding(.horizontal, 7)
                                                            .padding(.vertical, 2.5)
                                                            .background(active ? Color.blue : Color.primary.opacity(0.08), in: Capsule())
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                    }
                                    .padding(.top, 2)
                                }

                                // Dynamically discovered DDC/CI Display Modes (VCP 0xDC / 0x14) — never hardcoded!
                                if !disp.displayModes.isEmpty {
                                    HStack(spacing: 4) {
                                        Text("模式")
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 34, alignment: .leading)
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 4) {
                                                ForEach(disp.displayModes) { m in
                                                    let active = disp.currentDisplayMode == m.code
                                                    Button {
                                                        hw.setDisplayMode(displayID: disp.id, vcp: disp.displayModeVCP, code: m.code)
                                                        store.showToast("\(disp.name) 已切至 \(m.label)模式")
                                                    } label: {
                                                        Text(m.label)
                                                            .font(.system(size: 9.5, weight: active ? .bold : .medium))
                                                            .foregroundStyle(active ? Color.white : Color.primary)
                                                            .padding(.horizontal, 7)
                                                            .padding(.vertical, 2.5)
                                                            .background(active ? Color.purple : Color.primary.opacity(0.08), in: Capsule())
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                    }
                                    .padding(.top, 1)
                                }
                            }
                            .padding(.vertical, 2)
                        }

                        let curBri = hw.displays.first?.brightness ?? 0.5
                        VStack(alignment: .leading, spacing: 5) {
                            Text(hw.displays.count > 1 ? "全屏同步快设" : "亮度快设")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 5) {
                                ForEach([("深夜", 0.15), ("微光", 0.35), ("舒适", 0.55), ("办公", 0.75), ("全亮", 1.0)], id: \.0) { label, val in
                                    let isActive = abs(curBri - val) <= 0.06
                                    Button {
                                        hw.syncAllDisplays(to: val)
                                    } label: {
                                        VStack(spacing: 1) {
                                            Text("\(Int(round(val * 100)))%")
                                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            Text(label)
                                                .font(.system(size: 8.5, weight: .medium))
                                                .foregroundStyle(isActive ? Color.blue : Color.secondary)
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4.5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .fill(isActive ? Color.blue.opacity(0.16) : Color.primary.opacity(0.07))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(isActive ? Color.blue.opacity(0.45) : Color.clear, lineWidth: 0.8)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }
            }

            // 2. Audio Output Switcher (CoreAudio, one-click switch)
            LiquidGlassCard {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        HStack(spacing: 5) {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.blue)
                            Text("音频输出")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        Text("\(hw.audioOutputs.count) 台设备")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    if hw.audioOutputs.isEmpty {
                        Text("未检测到音频输出设备")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 4) {
                            ForEach(hw.audioOutputs) { dev in
                                Button {
                                    hw.setDefaultAudioOutput(dev.id)
                                    store.showToast("音频已切至 \(dev.name)")
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: dev.isDefault ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(dev.isDefault ? Color.blue : Color.secondary)
                                        Text(dev.name)
                                            .font(.system(size: 11, weight: dev.isDefault ? .semibold : .regular))
                                            .lineLimit(1)
                                        Spacer()
                                        if dev.isDefault {
                                            Text("当前输出")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(.blue)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(dev.isDefault ? Color.blue.opacity(0.14) : Color.primary.opacity(0.05))
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // 3. Bluetooth Connected Devices & Batteries
            LiquidGlassCard {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        HStack(spacing: 5) {
                            Image(systemName: "dot.radiowaves.right")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.green)
                            Text("蓝牙外设")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        let (tLbl, tCol): (String, Color) = {
                            switch hw.thermalState {
                            case .fair: return ("机身温热", .orange)
                            case .serious: return ("机身偏热", .orange)
                            case .critical: return ("过热降频", .red)
                            default: return ("机身凉爽", .green)
                            }
                        }()
                        Label(tLbl, systemImage: "thermometer.medium")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tCol)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(tCol.opacity(0.14), in: Capsule())
                    }

                    if hw.btBatteries.isEmpty {
                        Text("当前未连接蓝牙外设")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(hw.btBatteries) { bt in
                                let iconName: String = {
                                    switch bt.kind {
                                    case "keyboard": return "keyboard.fill"
                                    case "mouse": return "computermouse.fill"
                                    case "headphones": return "airpodspro"
                                    case "speaker": return "hifispeaker.fill"
                                    default: return "wave.3.right.circle.fill"
                                    }
                                }()
                                HStack(spacing: 8) {
                                    Image(systemName: iconName)
                                        .font(.system(size: 11))
                                        .foregroundStyle((bt.percent ?? 100) <= 20 ? Color.orange : Color.green)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(bt.name)
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(1)
                                        if let detail = bt.detail {
                                            Text(detail)
                                                .font(.system(size: 9, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if let pct = bt.percent {
                                        ProgressView(value: Double(pct), total: 100)
                                            .tint(pct <= 20 ? .orange : .green)
                                            .frame(width: 68)
                                        Text("\(pct)%")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .frame(width: 34, alignment: .trailing)
                                    } else {
                                        Text("已连接")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.14), in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 4. Real-Time Network Speed Test (Cloudflare Multi-Stream, Zero Disk Footprint)
            speedTestCard
        }
    }

    private var speedTestCard: some View {
        LiquidGlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    HStack(spacing: 5) {
                        Image(systemName: "speedometer")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.purple)
                        Text("网络测速")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    if speed.phase != .idle {
                        Text(speed.phase.rawValue)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(speed.phase == .failed ? Color.red : (speed.phase == .done ? Color.green : Color.blue))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background((speed.phase == .failed ? Color.red : (speed.phase == .done ? Color.green : Color.blue)).opacity(0.14), in: Capsule())
                    }
                    Spacer()
                    Button {
                        if speed.isRunning {
                            speed.stop()
                        } else {
                            speed.start()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: speed.isRunning ? "stop.fill" : (speed.phase == .done ? "arrow.clockwise" : "play.fill"))
                                .font(.system(size: 9, weight: .bold))
                            Text(speed.isRunning ? "停止" : (speed.phase == .done ? "重测" : "开始测速"))
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(speed.isRunning ? Color.red : Color.blue, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if speed.isRunning {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(String(format: "%.1f", speed.liveMbps))
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("Mbps")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "≈ %.1f MB/s", speed.liveMbps / 8.0))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    ProgressView(value: speed.progress, total: 1.0)
                        .tint(speed.phase == .upload ? .blue : .green)

                    if speed.samples.count >= 2 {
                        let lineColor: Color = speed.phase == .upload ? .blue : .green
                        Chart(speed.samples) { s in
                            AreaMark(x: .value("T", s.id), y: .value("Mbps", s.mbps))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(LinearGradient(colors: [lineColor.opacity(0.32), lineColor.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                            LineMark(x: .value("T", s.id), y: .value("Mbps", s.mbps))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(lineColor)
                                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        }
                        .chartXAxis(.hidden)
                        .chartYAxis(.hidden)
                        .frame(height: 36)
                    }
                } else if let err = speed.errorMessage, speed.phase == .failed {
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                }

                if speed.pingMs != nil || speed.downloadMbps != nil || speed.uploadMbps != nil {
                    HStack(spacing: 6) {
                        speedMetricBox(
                            title: "下载",
                            icon: "arrow.down.circle.fill",
                            color: .green,
                            value: speed.downloadMbps.map { String(format: "%.1f", $0) } ?? "--",
                            unit: "Mbps",
                            sub: speed.downloadMbps.map { String(format: "%.1f MB/s", $0 / 8.0) } ?? "测试中"
                        )
                        speedMetricBox(
                            title: "上传",
                            icon: "arrow.up.circle.fill",
                            color: .blue,
                            value: speed.uploadMbps.map { String(format: "%.1f", $0) } ?? "--",
                            unit: "Mbps",
                            sub: speed.uploadMbps.map { String(format: "%.1f MB/s", $0 / 8.0) } ?? "等待中"
                        )
                        speedMetricBox(
                            title: "延迟",
                            icon: "timer",
                            color: .orange,
                            value: speed.pingMs.map { String(format: "%.0f", $0) } ?? "--",
                            unit: "ms",
                            sub: speed.jitterMs.map { String(format: "抖动 %.1fms", $0) } ?? "--"
                        )
                    }
                } else if !speed.isRunning && speed.phase != .failed {
                    Text("通过当前活跃出口多线程实测下载 / 上传带宽与延迟抖动（零磁盘缓存）")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func speedMetricBox(title: String, icon: String, color: Color, value: String, unit: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(unit)
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(sub)
                .font(.system(size: 8.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var quickActionsCard: some View {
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

    private func isolatedTerminalMenu(label: String) -> some View {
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

    private func quickMiniBtn(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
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

    private var isolatedLauncherCard: some View {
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

    private var aiHeroCard: some View {
        let stats = currentRangeStats
        return LiquidGlassCard {
            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(range.rawValue)总 Token")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(fmtTok(stats.total))
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(String(format: "等效 $%.2f", stats.usd))
                            .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                        Text(String(format: "缓存省 $%.2f", stats.savedUSD))
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Color.green.opacity(0.22), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                HStack(spacing: 0) {
                    miniStat(label: "Input", value: fmtTok(stats.input), color: .cyan)
                    Divider().frame(height: 20).opacity(0.25)
                    miniStat(label: "Output", value: fmtTok(stats.output), color: .purple)
                    Divider().frame(height: 20).opacity(0.25)
                    miniStat(label: "Cache", value: fmtTok(stats.cacheRead), color: .mint)
                    Divider().frame(height: 20).opacity(0.25)
                    miniStat(label: "命中率", value: String(format: "%.1f%%", stats.hitPct), color: .green)
                }
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var tokenTrendChartCard: some View {
        let days = (range == .d7 ? store.summary?.last7Days : store.summary?.last30Days) ?? []
        let hoveredDay = hoveredDayDate.flatMap { dt in days.first(where: { $0.shortDate == dt }) }
        return LiquidGlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let hd = hoveredDay {
                        Text("\(hd.shortDate) · \(fmtTok(hd.total.total)) · 命中\(String(format: "%.0f%%", hd.cacheHitRatePct)) · \(hd.total.events)次")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.blue)
                    } else {
                        Text(range == .d7 ? "近 7 天消耗走势" : "近 30 天消耗走势")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        Text("\(days.filter { $0.total.total > 0 }.count) 活跃天")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                Chart(days) { d in
                    let isHov = hoveredDay?.shortDate == d.shortDate
                    BarMark(
                        x: .value("日期", d.shortDate),
                        y: .value("M", Double(d.total.total) / 1_000_000.0)
                    )
                    .foregroundStyle(
                        isHov
                        ? LinearGradient(colors: [.white, .cyan], startPoint: .bottom, endPoint: .top)
                        : LinearGradient(colors: [.mint.opacity(0.85), .cyan, .blue], startPoint: .bottom, endPoint: .top)
                    )
                    .opacity(hoveredDay == nil || isHov ? 1.0 : 0.45)
                    .cornerRadius(range == .d7 ? 6 : 3)
                }
                .chartXAxis {
                    if range == .d7 {
                        AxisMarks(values: .automatic) { _ in AxisValueLabel().font(.system(size: 9, design: .monospaced)) }
                    } else {
                        AxisMarks(values: .stride(by: 6)) { _ in AxisValueLabel().font(.system(size: 9, design: .monospaced)) }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                        AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                        AxisValueLabel {
                            if let v = val.as(Double.self) {
                                Text(String(format: "%.0fM", v)).font(.system(size: 9, design: .monospaced))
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
                                    let origin = geo[proxy.plotAreaFrame].origin
                                    if let dt: String = proxy.value(atX: loc.x - origin.x), hoveredDayDate != dt {
                                        withAnimation(.easeOut(duration: 0.1)) { hoveredDayDate = dt }
                                    }
                                case .ended:
                                    withAnimation(.easeOut(duration: 0.15)) { hoveredDayDate = nil }
                                }
                            }
                    }
                }
                .frame(height: 120)
            }
        }
    }

    private var modelBreakdownCard: some View {
        let items: [ModelUsageItem] = range == .today
            ? (store.live?.todayByModel ?? store.summary?.todayByModel ?? [])
            : (store.summary?.allByModel ?? [])
        let maxTok = max(items.map(\.totalTokens).max() ?? 1, 1)

        return LiquidGlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(range == .today ? "今日模型明细" : "历史模型排行")
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Text("\(items.count) 个模型")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                ForEach(items.prefix(5)) { m in
                    VStack(alignment: .leading, spacing: 3.5) {
                        HStack(spacing: 6) {
                            Text(m.model).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            Text(m.tool)
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.cyan.opacity(0.18), in: Capsule())
                                .foregroundStyle(.blue)
                            Spacer()
                            Text(fmtTok(m.totalTokens))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                            Text(String(format: "$%.2f", m.usd))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.1))
                                Capsule()
                                    .fill(LinearGradient(colors: [.mint, .cyan, .blue], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(6, geo.size.width * CGFloat(Double(m.totalTokens) / Double(maxTok))))
                            }
                        }
                        .frame(height: 4.5)
                        HStack {
                            Text("In \(fmtTok(m.input)) · Out \(fmtTok(m.output)) · Cache \(fmtTok(m.cacheRead))")
                            Spacer()
                            Text("\(m.events)次 · 省$\(String(format: "%.2f", m.cacheSavedUSD))")
                                .foregroundStyle(.green)
                        }
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var quotasCard: some View {
        let quotas = store.summary?.quotas ?? []
        return Group {
            if !quotas.isEmpty {
                LiquidGlassCard {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("配额与余额").font(.system(size: 11.5, weight: .semibold))
                        ForEach(quotas) { q in
                            if let bal = q.balanceCNY {
                                HStack {
                                    Text("DeepSeek 余额").font(.system(size: 11, weight: .medium))
                                    Spacer()
                                    if let st = q.spentTodayCNY {
                                        Text(String(format: "今日-¥%.2f", st))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(String(format: "¥%.2f", bal))
                                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(bal < 5 ? .red : .mint)
                                }
                            } else if q.provider == "antigravity" {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(q.account).font(.system(size: 11)).lineLimit(1)
                                        Spacer()
                                        Text(String(format: "5h %.0f%% · 7d %.0f%%", q.fiveHourUsed ?? 0, q.weeklyUsed ?? 0))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    ProgressView(value: min((q.fiveHourUsed ?? 0) / 100.0, 1.0))
                                        .tint((q.fiveHourUsed ?? 0) >= 80 ? .red : .cyan)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: 网络 (一键切出口 + 清 DNS + 悬停 24h 热力条)

    private var networkTab: some View {
        let net = store.summary?.network
        let nodes = net?.nodes ?? []
        let activeTW = net?.groups?["TW自动"]
        let activeUS = net?.groups?["US自动"]
        let focusedNode: NodeLatency? = {
            if let sel = selectedNodeName, let found = nodes.first(where: { $0.name == sel }) {
                return found
            }
            if let tw = activeTW, let found = nodes.first(where: { $0.name == tw }) {
                return found
            }
            return nodes.first
        }()

        return VStack(spacing: 10) {
            if let focused = focusedNode {
                let isActive = focused.name == activeTW || focused.name == activeUS
                LiquidGlassCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Circle().fill(levelColor(focused.level)).frame(width: 8, height: 8)
                            Text(focused.name)
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                            Text(focused.group)
                                .font(.system(size: 9.5, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.12), in: Capsule())
                            Spacer()
                            if isActive {
                                Text("当前出口")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Color.green.opacity(0.22), in: Capsule())
                                    .foregroundStyle(.green)
                            } else if focused.ok {
                                Button("设为出口") {
                                    store.switchSurgeNode(focused)
                                }
                                .font(.system(size: 10, weight: .semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.cyan.opacity(0.22), in: Capsule())
                                .foregroundStyle(.blue)
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 0) {
                            miniStat(
                                label: "代理延迟",
                                value: focused.ok ? "\(focused.rttMs ?? 0) ms" : (focused.error ?? "ERR"),
                                color: levelColor(focused.level)
                            )
                            Divider().frame(height: 22).opacity(0.25)
                            miniStat(
                                label: "入口 TCP",
                                value: (focused.tcpMs ?? 0) > 0 ? "\(focused.tcpMs ?? 0) ms" : "-",
                                color: .cyan
                            )
                            Divider().frame(height: 22).opacity(0.25)
                            miniStat(
                                label: "24h 可用率",
                                value: focused.uptime24hPct != nil ? String(format: "%.1f%%", focused.uptime24hPct!) : "-",
                                color: .mint
                            )
                        }
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        if let slots = focused.slots24h {
                            let chars = Array(slots)
                            VStack(spacing: 4) {
                                HStack(spacing: 2.5) {
                                    ForEach(Array(chars.enumerated()), id: \.offset) { idx, ch in
                                        RoundedRectangle(cornerRadius: 2.5)
                                            .fill(slotColor(ch))
                                            .frame(maxWidth: .infinity)
                                            .frame(height: hoveredHour == idx ? 15 : 12)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 2.5)
                                                    .strokeBorder(hoveredHour == idx ? Color.white.opacity(0.8) : .clear, lineWidth: 1)
                                            )
                                            .onHover { inside in
                                                withAnimation(.easeOut(duration: 0.1)) {
                                                    hoveredHour = inside ? idx : (hoveredHour == idx ? nil : hoveredHour)
                                                }
                                            }
                                    }
                                }
                                .frame(height: 16)
                                HStack {
                                    if let hh = hoveredHour, hh < chars.count {
                                        Text(String(format: "%02d:00 · %@", hh, slotLabel(chars[hh])))
                                            .foregroundStyle(slotColor(chars[hh]))
                                        Spacer()
                                    } else {
                                        Text("00"); Spacer(); Text("06"); Spacer(); Text("12"); Spacer(); Text("18"); Spacer(); Text("23")
                                    }
                                }
                                .font(.system(size: 8.5, weight: hoveredHour != nil ? .semibold : .regular, design: .monospaced))
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if nodes.isEmpty {
                LiquidGlassCard {
                    VStack(spacing: 8) {
                        Image(systemName: (net?.surgeRunning ?? false) ? "antenna.radiowaves.left.and.right" : "wifi.slash")
                            .font(.system(size: 20))
                            .foregroundStyle(.secondary)
                        Text((net?.surgeRunning ?? false) ? "Surge 已连接 · 正在探测节点延迟…" : "未检测到活跃的 Surge 节点")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("若刚启动 Surge 或切换了配置，点击下方按钮立即刷新")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Button("立即探测刷新") {
                            store.triggerRefresh()
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.cyan.opacity(0.2), in: Capsule())
                        .foregroundStyle(.blue)
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
            }

            if !nodes.isEmpty {
                LiquidGlassCard {
                    VStack(spacing: 5) {
                        HStack {
                            Text("点击线路查看 / 切换出口")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                store.flushDNS()
                            } label: {
                                Label("清DNS", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Color.white.opacity(0.1), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(nodes) { n in
                            let isSel = focusedNode?.name == n.name
                            Button {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { selectedNodeName = n.name }
                            } label: {
                                HStack(spacing: 6) {
                                    Circle().fill(levelColor(n.level)).frame(width: 7, height: 7)
                                    Text(n.name)
                                        .font(.system(size: 11, weight: isSel ? .bold : .medium, design: .monospaced))
                                        .frame(width: 82, alignment: .leading)
                                    if let slots = n.slots24h {
                                        miniHeatmap(slots: slots)
                                    }
                                    Spacer()
                                    if n.ok, let rtt = n.rttMs {
                                        Text("\(rtt)ms")
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(levelColor(n.level))
                                            .frame(width: 44, alignment: .trailing)
                                    } else {
                                        Text(n.error ?? "ERR")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.red)
                                            .lineLimit(1)
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(
                                    isSel ? Color.white.opacity(0.16) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            Button(action: { store.checkForUpdates(manual: true) }) {
                Label(store.hasUpdate ? "有新版可升" : "检查更新", systemImage: "arrow.down.circle")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(store.hasUpdate ? Color.cyan : Color.secondary)
            .help("检查 PulseBar 新版本 (当前 v\(store.currentVersion))")

            Spacer()

            Text("v\(store.currentVersion) · ⌘⇧M")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.secondary.opacity(0.75))

            Button("退出") { NSApplication.shared.terminate(nil) }
                .font(.system(size: 11))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Helpers

    private struct RangeStats {
        let total, input, output, cacheRead: Int64
        let hitPct, usd, savedUSD: Double
    }

    private var currentRangeStats: RangeStats {
        switch range {
        case .today:
            let t = store.live?.today.total ?? store.summary?.today.total
            return RangeStats(
                total: t?.total ?? 0, input: t?.input ?? 0, output: t?.output ?? 0, cacheRead: t?.cacheRead ?? 0,
                hitPct: store.live?.today.cacheHitRatePct ?? 0,
                usd: store.live?.costToday.todayUSD ?? 0,
                savedUSD: store.live?.costToday.todayCacheSavedUSD ?? 0
            )
        case .d7:
            let days = store.summary?.last7Days ?? []
            let inp = days.reduce(0) { $0 + $1.total.input }
            let out = days.reduce(0) { $0 + $1.total.output }
            let cr = days.reduce(0) { $0 + $1.total.cacheRead }
            let tot = days.reduce(0) { $0 + $1.total.total }
            let hit = (inp + cr) > 0 ? Double(cr) * 100.0 / Double(inp + cr) : 0
            let d30 = store.summary?.last30Days ?? []
            let tot30 = max(d30.reduce(0) { $0 + $1.total.total }, 1)
            let ratio = min(Double(tot) / Double(tot30), 1.0)
            return RangeStats(
                total: tot, input: inp, output: out, cacheRead: cr, hitPct: hit,
                usd: (store.summary?.cost?.last30dUSD ?? 0) * ratio,
                savedUSD: (store.summary?.cost?.last30dCacheSavedUSD ?? 0) * ratio
            )
        case .d30:
            let days = store.summary?.last30Days ?? []
            let inp = days.reduce(0) { $0 + $1.total.input }
            let out = days.reduce(0) { $0 + $1.total.output }
            let cr = days.reduce(0) { $0 + $1.total.cacheRead }
            let tot = days.reduce(0) { $0 + $1.total.total }
            let hit = (inp + cr) > 0 ? Double(cr) * 100.0 / Double(inp + cr) : 0
            return RangeStats(
                total: tot, input: inp, output: out, cacheRead: cr, hitPct: hit,
                usd: store.summary?.cost?.last30dUSD ?? 0,
                savedUSD: store.summary?.cost?.last30dCacheSavedUSD ?? 0
            )
        case .all:
            let g = store.summary?.grandTotal
            return RangeStats(
                total: g?.total ?? 0, input: g?.input ?? 0, output: g?.output ?? 0, cacheRead: g?.cacheRead ?? 0,
                hitPct: g?.cacheHitPct ?? 0,
                usd: store.summary?.cost?.grandUSD ?? 0,
                savedUSD: store.summary?.cost?.grandCacheSavedUSD ?? 0
            )
        }
    }

    private func miniStat(label: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.system(size: 9.5)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(color).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func miniHeatmap(slots: String) -> some View {
        HStack(spacing: 1.5) {
            ForEach(Array(slots.enumerated()), id: \.offset) { _, ch in
                RoundedRectangle(cornerRadius: 1)
                    .fill(slotColor(ch))
                    .frame(width: 3, height: 10)
            }
        }
    }

    private func slotLabel(_ ch: Character) -> String {
        switch ch {
        case "g": return "稳定"
        case "o": return "偏慢/抖动"
        case "r": return "异常/超时"
        default: return "未采集"
        }
    }

    private func slotColor(_ ch: Character) -> Color {
        switch ch {
        case "g": return .mint
        case "o": return .orange
        case "r": return .red
        default: return Color.white.opacity(0.14)
        }
    }

    private func gaugeColors(_ pct: Double, defaultPair: [Color]) -> [Color] {
        if pct >= 85 { return [.orange, .red] }
        if pct >= 70 { return [.yellow, .orange] }
        return defaultPair
    }

    private func levelColor(_ level: String) -> Color {
        level == "green" ? .green : (level == "orange" ? .orange : .red)
    }

    private var presenceColor: Color {
        switch store.live?.host.presence {
        case "active": return .green
        case "working": return .purple
        case "idle": return .orange
        default: return .gray
        }
    }

    private var presenceText: String {
        switch store.live?.host.presence {
        case "active": return "活跃在线"
        case "working": return "锁屏远程干活中"
        case "idle": return "短时闲置"
        default: return "已离开"
        }
    }

    private func shortTime(_ iso: String) -> String {
        if let idx = iso.firstIndex(of: "T") {
            return String(iso[iso.index(after: idx)...].prefix(8))
        }
        return iso
    }

    private func fmtSpeed(_ kbps: Double) -> String {
        if kbps >= 1024 { return String(format: "%.1f MB/s", kbps / 1024.0) }
        return String(format: "%.0f KB/s", kbps)
    }

    private func fmtSpeedShort(_ kbps: Double) -> String {
        if kbps >= 1024 { return String(format: "%.1fM", kbps / 1024.0) }
        return String(format: "%.0fK", kbps)
    }

    private func fmtTok(_ n: Int64) -> String {
        switch n {
        case 1_000_000_000...: return String(format: "%.2fB", Double(n) / 1e9)
        case 1_000_000...: return String(format: "%.2fM", Double(n) / 1e6)
        case 1_000...: return String(format: "%.1fK", Double(n) / 1e3)
        default: return "\(n)"
        }
    }
}

