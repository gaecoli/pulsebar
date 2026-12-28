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
    @ObservedObject var hw = HardwareController.shared
    @ObservedObject var speed = SpeedTestController.shared
    var onClose: (() -> Void)? = nil
    @State var tab: MonitorTab = .overview
    @State var range: TokenRange = .today
    @State var procSort: ProcSort = .cpu
    @State var selectedNodeName: String?
    @State var hoveredNetID: Int?
    @State var hoveredDayDate: String?
    @State var hoveredHour: Int?
    @Namespace var tabNS

    var body: some View {
        ZStack(alignment: .bottom) {
            VisualEffectBackdrop(material: .hudWindow, blending: .behindWindow)
                .ignoresSafeArea()
            DS.Palette.windowScrim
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

    struct RangeStats {
        let total, input, output, cacheRead: Int64
        let hitPct, usd, savedUSD: Double
    }

    var currentRangeStats: RangeStats {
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

    func miniStat(label: String, value: String, color: Color) -> some View {
        VStack(spacing: 2) {
            Text(label).font(.system(size: 9.5)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(color).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    func miniHeatmap(slots: String) -> some View {
        HStack(spacing: 1.5) {
            ForEach(Array(slots.enumerated()), id: \.offset) { _, ch in
                RoundedRectangle(cornerRadius: 1)
                    .fill(slotColor(ch))
                    .frame(width: 3, height: 10)
            }
        }
    }

    func slotLabel(_ ch: Character) -> String {
        switch ch {
        case "g": return "稳定"
        case "o": return "偏慢/抖动"
        case "r": return "异常/超时"
        default: return "未采集"
        }
    }

    func slotColor(_ ch: Character) -> Color {
        switch ch {
        case "g": return .mint
        case "o": return .orange
        case "r": return .red
        default: return Color.white.opacity(0.14)
        }
    }

    func gaugeColors(_ pct: Double, defaultPair: [Color]) -> [Color] {
        if pct >= 85 { return [.orange, .red] }
        if pct >= 70 { return [.yellow, .orange] }
        return defaultPair
    }

    func levelColor(_ level: String) -> Color {
        level == "green" ? .green : (level == "orange" ? .orange : .red)
    }

    var presenceColor: Color {
        switch store.live?.host.presence {
        case "active": return .green
        case "working": return .purple
        case "idle": return .orange
        default: return .gray
        }
    }

    var presenceText: String {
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

    func fmtSpeed(_ kbps: Double) -> String {
        if kbps >= 1024 { return String(format: "%.1f MB/s", kbps / 1024.0) }
        return String(format: "%.0f KB/s", kbps)
    }

    func fmtSpeedShort(_ kbps: Double) -> String {
        if kbps >= 1024 { return String(format: "%.1fM", kbps / 1024.0) }
        return String(format: "%.0fK", kbps)
    }

    func fmtTok(_ n: Int64) -> String {
        switch n {
        case 1_000_000_000...: return String(format: "%.2fB", Double(n) / 1e9)
        case 1_000_000...: return String(format: "%.2fM", Double(n) / 1e6)
        case 1_000...: return String(format: "%.1fK", Double(n) / 1e3)
        default: return "\(n)"
        }
    }
}

