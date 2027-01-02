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

enum ProcSort {
    case cpu
    case mem
}

struct PopoverView: View {
    var store: MonitorStore
    var hw = HardwareController.shared
    var onClose: (() -> Void)? = nil
    @State var range: TokenRange = .today
    @State var aiBreakdownMode: AIBreakdownMode = .models
    @State var showMemDetail: Bool = false
    @State var showCPUDetail: Bool = false
    @State var confirmCleanCaches: Bool = false
    @State var pendingTrashLargeFile: PulseBarDiskAnalyzer.Entry? = nil
    @Namespace var tabNS

    var body: some View {
        let _ = MenuBarPreferences.shared.language
        ZStack(alignment: .bottom) {
            VisualEffectBackdrop(material: .hudWindow, blending: .behindWindow)
                .ignoresSafeArea()
            DS.Palette.windowScrim
                .ignoresSafeArea()

            HStack(spacing: 0) {
                SidebarRailView(store: store, tabNS: tabNS)
                Rectangle()
                    .fill(DS.Palette.hairline)
                    .frame(width: 1)
                    .ignoresSafeArea()
                VStack(spacing: 8) {
                    DashboardHeaderView(store: store, hw: hw, onClose: onClose)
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
                            .foregroundStyle(DS.Palette.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(DS.Palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.Palette.accent.opacity(0.32), lineWidth: 0.8))
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isUpdating)
                    }

                    if store.selectedTab == .ai {
                        aiRangeBar
                    }

                    ScrollView(.vertical) {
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
                    }
                    .scrollIndicators(.automatic)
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
                    .overlay(Capsule().strokeBorder(DS.Palette.cardBorder, lineWidth: 0.8))
                    .shadow(color: DS.Palette.cardShadow, radius: 6, x: 0, y: 2)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(
            minWidth: DS.Size.panelMinWidth,
            idealWidth: DS.Size.panelWidth,
            maxWidth: .infinity,
            minHeight: DS.Size.panelMinHeight,
            idealHeight: DS.Size.panelHeight,
            maxHeight: .infinity
        )
        // Perimeter edge drag handles (top/bottom/left/right margins only; zero hit-test overlap with main content)
        .overlay(alignment: .top) { WindowDragArea().frame(height: 10) }
        .overlay(alignment: .bottom) { WindowDragArea().frame(height: 10) }
        .overlay(alignment: .leading) { WindowDragArea().frame(width: 8) }
        .overlay(alignment: .trailing) { WindowDragArea().frame(width: 8) }
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous)
                .strokeBorder(DS.Palette.cardBorder, lineWidth: 1.0)
        )
        .background(keyboardShortcutsLayer)
        .onAppear {
            store.setPanelVisible(true)
            hw.refreshBluetoothBatteriesFast()
            if store.selectedTab.isMaintenance {
                store.refreshMaintenance(force: false)
            } else if store.selectedTab == .devices {
                hw.refreshOnOpen()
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
        .onDisappear {
            store.setPanelVisible(false)
            ProcessIconCache.clear()
        }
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
                    hw.refreshBluetoothBatteriesFast()
                    store.triggerRefresh()
                }
            }.keyboardShortcut("r", modifiers: .command)
            Button("") {
                AppDelegate.sharedDelegate?.toggleMenuBarFinder()
            }.keyboardShortcut("k", modifiers: .command)
            Button("") {
                onClose?()
            }.keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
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
            return RangeStats(
                total: tot, input: inp, output: out, cacheRead: cr, hitPct: hit,
                usd: days.reduce(0) { $0 + ($1.estimatedUSD ?? 0) },
                savedUSD: days.reduce(0) { $0 + ($1.savedUSD ?? 0) }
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
        if pct >= 88 { return [DS.Palette.quotaLow, DS.Palette.quotaCritical] }
        if pct >= 75 { return [DS.Palette.quotaLow.opacity(0.75), DS.Palette.quotaLow] }
        return defaultPair
    }

    func fmtSpeed(_ kbps: Double) -> String {
        if kbps >= 1024 { return String(format: "%.1f MB/s", kbps / 1024.0) }
        return String(format: "%.0f KB/s", kbps)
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

// Isolated Sidebar Rail: observes healthScore/doctorLines/hasUpdate independently so 3s ticks never re-render the ScrollView!
private struct SidebarRailView: View {
    let store: MonitorStore
    let tabNS: Namespace.ID

    var body: some View {
        let hs = store.healthScore
        let hCol: Color = hs.score >= 85 ? DS.Palette.success : (hs.score >= 65 ? DS.Palette.warning : DS.Palette.danger)
        let warns = store.doctorLines.filter { !$0.ok }.count

        VStack(alignment: .leading, spacing: 8) {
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
                    .monospacedDigit()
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
                    let badgeText: String? = (t == .startup && warns > 0) ? "\(warns)!" : nil
                    SidebarNavRow(tab: t, isSelected: isSelected, badgeText: badgeText, tabNS: tabNS) {
                        store.selectedTab = t
                    }
                }
            }

            Spacer(minLength: 0)
                .frame(maxWidth: .infinity)
                .background(WindowDragArea())

            Divider().opacity(0.18)

            VStack(spacing: 6) {
                Button(action: {
                    AppDelegate.sharedDelegate?.toggleQuickMenu()
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(L("快捷设置", "Settings"))
                            .font(.system(size: 10.5, weight: .medium))
                        Spacer(minLength: 0)
                        Text(L("外观 · 指标", "UI · Bar"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.primary.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.6))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("打开快捷设置", "Open quick settings"))
                .help(L("外观、语言、状态栏指标与告警设置", "Appearance, language, menu bar & alert settings"))

                HStack(spacing: 6) {
                    Button(action: { store.checkForUpdates(manual: true) }) {
                        HStack(spacing: 4) {
                            Label(store.hasUpdate ? L("更新 v\(store.latestVersion ?? "")", "v\(store.latestVersion ?? "")") : L("检查更新", "Updates"), systemImage: "arrow.down.circle")
                                .font(.system(size: 10.5, weight: store.hasUpdate ? .semibold : .medium))
                                .lineLimit(1)
                            if store.hasUpdate {
                                Circle().fill(DS.Palette.accent).frame(width: 5, height: 5)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(store.hasUpdate ? DS.Palette.accent : Color.secondary)

                    Spacer(minLength: 0)

                    Button(action: {
                        if let url = URL(string: "https://github.com/gaecoli/pulsebar") {
                            NSWorkspace.shared.open(url)
                        }
                    }) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("打开 GitHub 项目主页", "Open GitHub repository"))
                    .help(L("打开 GitHub 项目主页", "Open GitHub Repository"))

                    Button(L("退出", "Quit")) { AppDelegate.sharedDelegate?.quitEntireApp() }
                        .font(.system(size: 10.5))
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(10)
        .frame(width: DS.Size.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(DS.Palette.sidebarFill)
    }
}

// Isolated Sidebar tab row: local hover state with zero parent re-render.
private struct SidebarNavRow: View {
    let tab: MonitorTab
    let isSelected: Bool
    let badgeText: String?
    let tabNS: Namespace.ID
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: tab.icon)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .frame(width: 16)
                    .foregroundStyle(isSelected ? DS.Palette.accent : (isHovered ? .primary : .secondary))
                Text(tab.title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                Spacer(minLength: 2)
                if let b = badgeText {
                    Text(b)
                        .font(.system(size: 9.5, weight: .semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(DS.Palette.warning.opacity(0.16), in: Capsule())
                        .foregroundStyle(DS.Palette.warning)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(DS.Palette.accent.opacity(0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(DS.Palette.accent.opacity(0.24), lineWidth: 0.7)
                        )
                        .matchedGeometryEffect(id: "activeTab", in: tabNS)
                } else if isHovered {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(DS.Palette.surfaceSubtle)
                }
            }
            .foregroundStyle(isSelected ? DS.Palette.accent : (isHovered ? .primary : .secondary))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// Isolated Dashboard Header: observes uptime/presence/privacy/keepAwake independently so 3s ticks never re-render the ScrollView!
private struct DashboardHeaderView: View {
    let store: MonitorStore
    let hw: HardwareController
    let onClose: (() -> Void)?

    private var presenceColor: Color {
        switch store.hostPresence {
        case "active": return DS.Palette.success
        case "working": return DS.Palette.accent
        case "idle": return DS.Palette.warning
        default: return .secondary
        }
    }

    private var presenceText: String {
        switch store.hostPresence {
        case "active": return L("在线", "Active")
        case "working": return L("后台运行", "Background")
        case "idle": return L("闲置", "Idle")
        default: return L("离开", "Away")
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(presenceColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(store.hostDeviceLabel)
                    .font(.system(size: 13, weight: .semibold))
                let specPrefix = store.hostSpecText.isEmpty ? presenceText : store.hostSpecText
                Text(L("\(specPrefix) · 已运行 \(store.hostUptimeText)", "\(specPrefix) · Up \(store.hostUptimeText)"))
                    .font(.system(size: 10))
                    .monospacedDigit()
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
            HeaderControlButton(systemName: "menubar.rectangle", label: L("图标", "Icons")) {
                AppDelegate.sharedDelegate?.toggleMenuBarFinder()
            }
            .accessibilityLabel(L("查找和收纳菜单栏图标", "Find and organize menu bar icons"))
            .help(L("查找菜单栏图标 & 收纳 (⌘K)", "Menu Bar Icon Finder & Hidden Bar (⌘K)"))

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
                HStack(spacing: 4) {
                    Image(systemName: store.keepAwake ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 10.5, weight: .semibold))
                    let awakeText: String = {
                        if let badge = store.keepAwakeBadge {
                            return badge == "常亮" ? L("常亮", "ON") : badge
                        }
                        return L("常亮", "Awake")
                    }()
                    Text(awakeText)
                        .font(.system(size: 10.5, weight: store.keepAwake ? .semibold : .medium))
                        .monospacedDigit()
                }
                .foregroundStyle(store.keepAwake ? DS.Palette.warning : Color.secondary)
                .padding(.horizontal, 7.5)
                .frame(minHeight: 25)
                .background(store.keepAwake ? DS.Palette.warning.opacity(0.14) : DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(store.keepAwake ? DS.Palette.warning.opacity(0.32) : DS.Palette.hairline, lineWidth: 0.65))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(L("设置保持常亮时长", "Set keep-awake duration"))
            .help(store.keepAwake ? L("常亮中 (\(store.keepAwakeBadge ?? "持续"))", "Keeping awake (\(store.keepAwakeBadge ?? "on"))") : L("保持常亮", "Keep awake"))

            HeaderControlButton(
                systemName: store.pinWindow ? "pin.fill" : "pin",
                activeTint: store.pinWindow ? DS.Palette.warning : nil
            ) {
                store.pinWindow.toggle()
                store.showToast(store.pinWindow ? L("窗口已固定（点外部不关闭）", "Window pinned") : L("已取消固定", "Window unpinned"))
            }
            .accessibilityLabel(store.pinWindow ? L("取消固定窗口", "Unpin window") : L("固定窗口", "Pin window"))
            .help(store.pinWindow ? L("窗口已固定（点击取消）", "Unpin window") : L("固定窗口（点外部不关闭）", "Pin window"))

            HeaderControlButton(systemName: store.isRefreshing ? "hourglass" : "arrow.clockwise") {
                if store.selectedTab.isMaintenance {
                    store.refreshMaintenance(force: true)
                } else {
                    hw.refreshBluetoothBatteriesFast()
                    store.triggerRefresh()
                }
            }
            .accessibilityLabel(L("刷新监控数据", "Refresh metrics"))
            .help(L("刷新", "Refresh"))

            if let onClose {
                HeaderControlButton(systemName: "xmark", action: onClose)
                    .accessibilityLabel(L("收起面板", "Close panel"))
                    .help(L("收起", "Close"))
            }
        }
    }
}

