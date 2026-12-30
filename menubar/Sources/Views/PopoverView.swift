import SwiftUI
import AppKit

// MARK: - Main Liquid Glass Dashboard

enum MonitorTab: String, CaseIterable {
    case overview = "概览"
    case ai = "AI 用量"
    case clean = "空间清理"
    case uninstall = "应用卸载"
    case startup = "系统体检"
    case devices = "设备控制"

    var title: String {
        switch self {
        case .overview: return L("概览", "Overview")
        case .ai: return L("AI 用量", "AI Usage")
        case .clean: return L("空间清理", "Cleaner")
        case .uninstall: return L("应用卸载", "Uninstall")
        case .startup: return L("系统体检", "Health")
        case .devices: return L("设备控制", "Devices")
        }
    }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .ai: return "sparkles"
        case .clean: return "wand.and.stars"
        case .uninstall: return "trash.square"
        case .startup: return "power.circle"
        case .devices: return "display.2"
        }
    }

    var isMaintenance: Bool {
        self == .clean || self == .uninstall || self == .startup
    }
}

enum TokenRange: String, CaseIterable {
    case today = "今日"
    case d7 = "7天"
    case d30 = "30天"
    case all = "累计"

    var title: String {
        switch self {
        case .today: return L("今日", "Today")
        case .d7: return L("7天", "7d")
        case .d30: return L("30天", "30d")
        case .all: return L("累计", "All")
        }
    }
}

enum ProcSort {
    case cpu
    case mem
}

struct PopoverView: View {
    var store: MonitorStore
    var hw = HardwareController.shared
    var onClose: (() -> Void)? = nil
    @State var range: TokenRange = .today
    @State var aiChartUSD: Bool = false
    @State var procSort: ProcSort = .cpu
    @State var hoveredNetID: Int?
    @State var hoveredDayDate: String?
    @State var hoveredProcID: String?
    @State var hoveredDiskEntryID: String?
    @State var uninstallSearch: String = ""
    @State var expandedAppID: String?
    @State var showAllApps: Bool = false
    @State var selectedUninstallAppIDs: Set<String> = []
    @Namespace var tabNS

    var body: some View {
        let _ = MenuBarPreferences.shared.language
        ZStack(alignment: .bottom) {
            VisualEffectBackdrop(material: .hudWindow, blending: .behindWindow)
                .ignoresSafeArea()
            DS.Palette.windowScrim
                .ignoresSafeArea()

            HStack(spacing: 0) {
                sidebarRail
                Rectangle()
                    .fill(DS.Palette.hairline)
                    .frame(width: 1)
                    .ignoresSafeArea()
                VStack(spacing: 8) {
                    headerBar
                        .background(WindowDragArea())
                    if store.hasUpdate, let latest = store.latestVersion {
                        Button(action: { store.performSelfUpgrade() }) {
                            HStack(spacing: 6) {
                                Image(systemName: store.isUpdating ? "arrow.triangle.2.circlepath" : "arrow.down.circle.fill")
                                    .font(.system(size: 11, weight: .bold))
                                Text(store.isUpdating ? L("正在升级 v\(latest)…", "Upgrading to v\(latest)…") : L("新版本 v\(latest) · 一键升级", "Update v\(latest) · Upgrade"))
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

                    if store.selectedTab == .ai {
                        aiRangeBar
                    }

                    ScrollView(.vertical, showsIndicators: true) {
                        Group {
                            switch store.selectedTab {
                            case .overview: overviewTab
                            case .ai: aiTab
                            case .clean: cleanOptimizeStage
                            case .uninstall: uninstallStage
                            case .startup: startupDoctorStage
                            case .devices: devicesTab
                            }
                        }
                        .padding(.vertical, 2)
                        .padding(.trailing, 4)
                    }
                    .frame(maxHeight: .infinity)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let toast = store.toastText {
                Text(toast)
                    .font(.system(size: 11, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: DS.Size.panelWidth, height: DS.Size.panelHeight)
        // Perimeter edge drag handles (top/bottom/left/right margins only; zero hit-test overlap with main content)
        .overlay(alignment: .top) { WindowDragArea().frame(height: 10) }
        .overlay(alignment: .bottom) { WindowDragArea().frame(height: 10) }
        .overlay(alignment: .leading) { WindowDragArea().frame(width: 8) }
        .overlay(alignment: .trailing) { WindowDragArea().frame(width: 8) }
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.55), Color.white.opacity(0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        )
        .background(keyboardShortcutsLayer)
        .onAppear {
            store.setPanelVisible(true)
            hw.refreshBluetoothBatteriesFast()
            if store.selectedTab.isMaintenance {
                store.refreshMaintenance(force: false)
            }
        }
        .onChange(of: store.selectedTab) { _, newTab in
            if newTab.isMaintenance {
                store.refreshMaintenance(force: false)
            } else if newTab == .devices {
                hw.refreshOnOpen()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    for bt in hw.btBatteries {
                        if let p = bt.percent, p > 0 && p <= 15 {
                            store.postEdgeAlert(key: "bt_low_\(bt.id)", title: L("蓝牙配件低电量", "Low Bluetooth Battery"), body: L("\(bt.name) 电量仅剩 \(p)%", "\(bt.name) battery is at \(p)%"))
                        }
                    }
                }
            }
        }
        .onDisappear { store.setPanelVisible(false) }
    }

    private var keyboardShortcutsLayer: some View {
        Group {
            Button("") { store.selectedTab = .overview }.keyboardShortcut("1", modifiers: .command)
            Button("") { store.selectedTab = .ai }.keyboardShortcut("2", modifiers: .command)
            Button("") { store.openMaintenanceTab(.clean) }.keyboardShortcut("3", modifiers: .command)
            Button("") { store.openMaintenanceTab(.uninstall) }.keyboardShortcut("4", modifiers: .command)
            Button("") { store.openMaintenanceTab(.startup) }.keyboardShortcut("5", modifiers: .command)
            Button("") { store.selectedTab = .devices }.keyboardShortcut("6", modifiers: .command)
            Button("") {
                if store.selectedTab.isMaintenance {
                    store.refreshMaintenance(force: true)
                } else {
                    store.triggerRefresh()
                }
            }.keyboardShortcut("r", modifiers: .command)
            Button("") {
                onClose?()
            }.keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
    }

    private var sidebarRail: some View {
        let hs = store.healthScore
        let hCol: Color = hs.score >= 85 ? DS.Palette.success : (hs.score >= 65 ? DS.Palette.warning : DS.Palette.danger)
        let warns = store.doctorLines.filter { !$0.ok }.count

        return VStack(alignment: .leading, spacing: 8) {
            // Brand header (single compact row, drag handle area)
            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(DS.Palette.accent)
                Text("PulseBar")
                    .font(.system(size: 14, weight: .bold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                Text(L("\(hs.score)分", "\(hs.score)"))
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(hCol)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(hCol.opacity(0.16), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                    .help(L("系统健康分：\(hs.score)（\(hs.label)）", "Health score: \(hs.score) (\(hs.label))"))
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .background(WindowDragArea())

            Divider().opacity(0.18)

            VStack(spacing: 3) {
                ForEach(MonitorTab.allCases, id: \.self) { t in
                    let isSelected = store.selectedTab == t
                    let badgeText: String? = {
                        switch t {
                        case .startup:
                            return warns > 0 ? "\(warns)!" : nil
                        default:
                            return nil
                        }
                    }()
                    Button {
                        store.selectedTab = t
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: t.icon)
                                .font(.system(size: 11.5, weight: .medium))
                                .frame(width: 16)
                                .foregroundStyle(isSelected ? DS.Palette.accent : .secondary)
                            Text(t.title)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            Spacer(minLength: 2)
                            if let b = badgeText {
                                Text(b)
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background((b.hasSuffix("!") ? Color.orange : Color.white).opacity(0.16), in: Capsule())
                                    .foregroundStyle(b.hasSuffix("!") ? .orange : .secondary)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.82))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.6), lineWidth: 0.6))
                                    .shadow(color: Color.black.opacity(0.05), radius: 3, x: 0, y: 1)
                                    .matchedGeometryEffect(id: "activeTab", in: tabNS)
                            }
                        }
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer(minLength: 0)
                .frame(maxWidth: .infinity)
                .background(WindowDragArea())

            Divider().opacity(0.18)

            VStack(alignment: .leading, spacing: 6) {
                Button(action: { store.checkForUpdates(manual: true) }) {
                    HStack(spacing: 5) {
                        Label(store.hasUpdate ? L("有新版本 v\(store.latestVersion ?? "")", "Update v\(store.latestVersion ?? "")") : L("检查更新", "Check Updates"), systemImage: "arrow.down.circle")
                            .font(.system(size: 11, weight: store.hasUpdate ? .semibold : .medium))
                        if store.hasUpdate {
                            Circle().fill(DS.Palette.accent).frame(width: 6, height: 6)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(store.hasUpdate ? DS.Palette.accent : Color.secondary)

                HStack {
                    Text("v\(store.currentVersion) · ⌘⇧M")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.secondary.opacity(0.75))
                        .lineLimit(1)
                    Spacer()
                    Button(L("退出", "Quit")) { NSApplication.shared.terminate(nil) }
                        .font(.system(size: 10.5))
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)
        }
        .padding(10)
        .frame(width: DS.Size.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(DS.Palette.sidebarFill)
    }

    private var headerBar: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle().fill(presenceColor.opacity(0.28)).frame(width: 15, height: 15)
                Circle().fill(presenceColor).frame(width: 7.5, height: 7.5)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(store.hostDeviceLabel)
                    .font(.system(size: 13, weight: .semibold))
                Text(L("\(presenceText) · 已运行 \(store.hostUptimeText)", "\(presenceText) · Up \(store.hostUptimeText)"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if store.cameraInUse || store.micInUse {
                HStack(spacing: 3.5) {
                    if store.cameraInUse {
                        Image(systemName: "video.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(DS.Palette.success)
                    }
                    if store.micInUse {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(DS.Palette.warning)
                    }
                    Text(store.cameraInUse && store.micInUse ? L("音画中", "Cam+Mic") : (store.cameraInUse ? L("摄像头", "Camera") : L("麦克风", "Mic")))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(store.cameraInUse ? DS.Palette.success : DS.Palette.warning)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background((store.cameraInUse ? DS.Palette.success : DS.Palette.warning).opacity(0.12), in: Capsule())
                .help(store.cameraInUse && store.micInUse ? L("摄像头与麦克风使用中", "Camera and microphone in use") : (store.cameraInUse ? L("摄像头使用中", "Camera in use") : L("麦克风使用中", "Microphone in use")))
            }
            // Keep-awake coffee duration menu (single click picks duration or turns off)
            Menu {
                Button(L("常亮", "Indefinitely")) { store.startKeepAwake(seconds: nil, label: "常亮") }
                Divider()
                Button(L("30 分钟", "30 min")) { store.startKeepAwake(seconds: 1800, label: "30m") }
                Button(L("1 小时", "1 hour")) { store.startKeepAwake(seconds: 3600, label: "1h") }
                Button(L("2 小时", "2 hours")) { store.startKeepAwake(seconds: 7200, label: "2h") }
                Button(L("4 小时", "4 hours")) { store.startKeepAwake(seconds: 14400, label: "4h") }
                if store.keepAwake {
                    Divider()
                    Button(L("停止常亮", "Turn Off")) { store.stopKeepAwake() }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: store.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 11, weight: .semibold))
                    if let badge = store.keepAwakeBadge {
                        Text(badge == "常亮" ? L("常亮", "ON") : badge)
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
            .help(store.keepAwake ? L("常亮中 (\(store.keepAwakeBadge ?? "持续"))", "Keeping awake (\(store.keepAwakeBadge ?? "on"))") : L("保持常亮", "Keep awake"))

            // Pin window toggle (keep open on outside click)
            Button(action: {
                store.pinWindow.toggle()
                store.showToast(store.pinWindow ? L("窗口已固定（点外部不关闭）", "Window pinned") : L("已取消固定", "Window unpinned"))
            }) {
                Image(systemName: store.pinWindow ? "pin.fill" : "pin")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(store.pinWindow ? .orange : .secondary)
                    .frame(width: 24, height: 24)
                    .background(store.pinWindow ? Color.orange.opacity(0.20) : Color.white.opacity(0.12), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.6))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(store.pinWindow ? L("窗口已固定（点击取消）", "Unpin window") : L("固定窗口（点外部不关闭）", "Pin window"))

            // Manual refresh
            Button(action: {
                if store.selectedTab.isMaintenance {
                    store.refreshMaintenance(force: true)
                } else {
                    store.triggerRefresh()
                }
            }) {
                Image(systemName: store.isRefreshing ? "hourglass" : "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.12), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.6))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("刷新", "Refresh"))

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
                .help(L("收起 (⌘⇧M)", "Close (⌘⇧M)"))
            }
        }
    }

    private var glassTabBar: some View {
        HStack(spacing: 3) {
            ForEach(MonitorTab.allCases, id: \.self) { t in
                let isSelected = store.selectedTab == t
                Button {
                    store.selectedTab = t
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: t.icon)
                            .font(.system(size: 10.5, weight: .medium))
                        Text(t.rawValue)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(Color.white.opacity(0.22))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 0.8))
                                .matchedGeometryEffect(id: "activeTab", in: tabNS)
                        }
                    }
                    .foregroundStyle(isSelected ? .primary : .secondary)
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
                Label(store.hasUpdate ? "立即升级" : "检查更新", systemImage: "arrow.down.circle")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(store.hasUpdate ? DS.Palette.accent : Color.secondary)
            .help("当前版本 v\(store.currentVersion)")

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
            Text(label).font(.system(size: 9.5, weight: .regular)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 11.5, weight: .semibold)).monospacedDigit().foregroundStyle(color).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    func gaugeColors(_ pct: Double, defaultPair: [Color]) -> [Color] {
        if pct >= 88 { return [DS.Palette.warning, DS.Palette.danger] }
        if pct >= 72 { return [DS.Palette.warning.opacity(0.75), DS.Palette.warning] }
        return defaultPair
    }

    var presenceColor: Color {
        switch store.hostPresence {
        case "active": return DS.Palette.success
        case "working": return DS.Palette.accent
        case "idle": return DS.Palette.warning
        default: return .secondary
        }
    }

    var presenceText: String {
        switch store.hostPresence {
        case "active": return L("在线", "Active")
        case "working": return L("后台运行", "Background")
        case "idle": return L("闲置", "Idle")
        default: return L("离开", "Away")
        }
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

