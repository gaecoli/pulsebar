import SwiftUI
import AppKit

// MARK: - Main Liquid Glass Dashboard

enum MonitorTab: String, CaseIterable {
    case overview = "概览"
    case ai = "AI"
    case devices = "设备"

    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .ai: return "sparkles"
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
    var store: MonitorStore
    var hw = HardwareController.shared
    @Bindable var fed = FederationService.shared
    var onClose: (() -> Void)? = nil
    @State var tab: MonitorTab = .overview
    @State var range: TokenRange = .today
    @State var procSort: ProcSort = .cpu
    @State var hoveredNetID: Int?
    @State var hoveredDayDate: String?
    @State var hoveredProcID: String?
    @State var pairCodeInput: String = ""
    @State var pairingTargetID: String?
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
                            Text(store.isUpdating ? "正在升级 v\(latest)…" : "新版本 v\(latest) · 一键升级")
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
                    .padding(.bottom, 42)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: DS.Size.panelWidth)
        .overlay(
            RoundedRectangle(cornerRadius: DS.Radius.panel, style: .continuous)
                .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9)
        )
        .background(keyboardShortcutsLayer)
        .onAppear {
            store.setPanelVisible(true)
        }
        .onChange(of: tab) { _, newTab in
            if newTab == .devices {
                hw.refreshOnOpen()
                fed.refreshPairedStatuses()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    for bt in hw.btBatteries {
                        if let p = bt.percent, p > 0 && p <= 15 {
                            store.postEdgeAlert(key: "bt_low_\(bt.id)", title: "蓝牙配件低电量", body: "\(bt.name) 电量仅剩 \(p)%")
                        }
                    }
                }
            }
        }
        .onDisappear { store.setPanelVisible(false) }
    }

    private var keyboardShortcutsLayer: some View {
        Group {
            Button("") { tab = .overview }.keyboardShortcut("1", modifiers: .command)
            Button("") { tab = .ai }.keyboardShortcut("2", modifiers: .command)
            Button("") { tab = .devices }.keyboardShortcut("3", modifiers: .command)
            Button("") { store.triggerRefresh() }.keyboardShortcut("r", modifiers: .command)
            Button("") {
                if store.showDoctorSheet {
                    withAnimation(.easeOut(duration: 0.14)) { store.showDoctorSheet = false }
                } else {
                    onClose?()
                }
            }.keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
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
                    Text(doctorSheetTitle(warns: warns))
                        .font(.system(size: 12.5, weight: .bold))
                    Spacer()
                    if store.doctorSheetTab == .check {
                        Button {
                            let text = store.doctorLines.map { "[\($0.ok ? "PASS" : "WARN")] \($0.label): \($0.detail)" }.joined(separator: "\n")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            store.showToast("自检报告已复制")
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10.5, weight: .semibold))
                                .frame(width: 22, height: 22)
                                .background(Color.white.opacity(0.12), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("复制自检报告")
                    }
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

                doctorTabPicker

                Divider().opacity(0.25)

                Group {
                    switch store.doctorSheetTab {
                    case .check:
                        doctorCheckContent
                    case .clean:
                        doctorCleanContent
                    case .startup:
                        doctorStartupContent
                    }
                }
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

    private func doctorSheetTitle(warns: Int) -> String {
        switch store.doctorSheetTab {
        case .check:
            return warns == 0 ? "系统诊断 · 全部通过 (\(store.doctorLines.count))" : "系统诊断 · \(warns) 项告警"
        case .clean:
            return "清理分析 · 预览与白名单"
        case .startup:
            return "开机启动项 · \(store.startupItems.count) 项"
        }
    }

    private var doctorTabPicker: some View {
        HStack(spacing: 4) {
            ForEach(MonitorStore.DoctorSheetTab.allCases, id: \.self) { t in
                Button {
                    store.doctorSheetTab = t
                    if t == .clean {
                        store.refreshAnalyze()
                    } else if t == .startup {
                        store.refreshStartupItems()
                    }
                } label: {
                    Text(t.rawValue)
                        .font(.system(size: 11, weight: store.doctorSheetTab == t ? .semibold : .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .background(
                            Capsule().fill(store.doctorSheetTab == t ? Color.white.opacity(0.22) : Color.clear)
                        )
                        .foregroundStyle(store.doctorSheetTab == t ? .primary : .secondary)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.black.opacity(0.14), in: Capsule())
    }

    private var doctorCheckContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(store.doctorLines.enumerated()), id: \.offset) { _, item in
                        doctorRow(ok: item.ok, label: item.label, detail: item.detail)
                    }
                }
            }
            .frame(maxHeight: 320)

            HStack(spacing: 6) {
                Button {
                    store.runOptimize()
                } label: {
                    Label(store.isMaintaining ? "优化中…" : "一键优化", systemImage: "wand.and.stars")
                        .font(.system(size: 10.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.cyan.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
                .disabled(store.isMaintaining)
                .help("安全清理残留 + 刷新 DNS + 重建 QuickLook 缩略图缓存 + 回收空闲内存页")

                Button {
                    store.doctorSheetTab = .clean
                    store.refreshAnalyze()
                } label: {
                    Label("扫描清理", systemImage: "sparkles")
                        .font(.system(size: 10.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var doctorCleanContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let rep = store.analyzeReport {
                if let err = rep.whitelistError {
                    doctorRow(ok: false, label: "白名单异常", detail: err)
                } else if rep.categories.isEmpty {
                    doctorRow(ok: true, label: "非常干净", detail: "未发现无用残留、超期缓存或下载目录安装包")
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(rep.categories, id: \.id) { cat in
                                let badge = cat.cleanableByDefault ? "可清理" : "仅供参考"
                                let detailText = "\(PulseBarHygiene.fmtBytes(cat.bytes)) · \(cat.itemCount) 项 · \(cat.detail)"
                                doctorRow(ok: !cat.cleanableByDefault, label: "\(cat.label) [\(badge)]", detail: detailText)
                            }
                        }
                    }
                    .frame(maxHeight: 285)
                }

                if rep.whitelistCount > 0 {
                    Text("已按 ~/.config/pulsebar/whitelist 保护 \(rep.whitelistCount) 项")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    Button {
                        store.runSafeClean(includeInstallers: false)
                    } label: {
                        let label = rep.safeCleanBytes > 0 ? "清理缓存 (\(PulseBarHygiene.fmtBytes(rep.safeCleanBytes)))" : "清理安全缓存"
                        Label(store.isMaintaining ? "清理中…" : label, systemImage: "trash")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color.cyan.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMaintaining || rep.safeCleanBytes == 0)

                    if rep.installerBytes > 0 {
                        Button {
                            store.runSafeClean(includeInstallers: true)
                        } label: {
                            Label("安装包进废纸篓", systemImage: "arrow.up.trash")
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .foregroundStyle(.orange)
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isMaintaining)
                        .help("仅将 ~/Downloads/*.{dmg,pkg,iso} 移入废纸篓，自动跳过挂载中镜像")
                    }
                }
            } else {
                Text("正在扫描分析…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            }
        }
    }

    private var doctorStartupContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.startupItems.isEmpty {
                doctorRow(ok: true, label: "无用户 LaunchAgents", detail: "~/Library/LaunchAgents 下暂无启动项")
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(store.startupItems) { item in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(item.running ? Color.green : (item.enabled ? Color.orange : Color.secondary.opacity(0.4)))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.program)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(item.enabled ? .primary : .secondary)
                                    Text(item.label)
                                        .font(.system(size: 9.2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    store.toggleStartupItem(item)
                                } label: {
                                    Text(item.enabled ? "禁用" : "启用")
                                        .font(.system(size: 10, weight: .semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3.5)
                                        .background((item.enabled ? Color.orange : Color.green).opacity(0.18), in: Capsule())
                                        .foregroundStyle(item.enabled ? .orange : .green)
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isMaintaining || !item.editable)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
                .frame(maxHeight: 315)
            }

            Text("使用原生 launchctl disable/enable，可随时恢复，不会删除 plist")
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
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
                Text(store.hostDeviceLabel)
                    .font(.system(size: 13, weight: .semibold))
                Text(presenceText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if store.cameraInUse || store.micInUse {
                HStack(spacing: 3.5) {
                    if store.cameraInUse {
                        Image(systemName: "video.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.green)
                    }
                    if store.micInUse {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.orange)
                    }
                    Text(store.cameraInUse && store.micInUse ? "音画中" : (store.cameraInUse ? "摄像头" : "麦克风"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(store.cameraInUse ? .green : .orange)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background((store.cameraInUse ? Color.green : Color.orange).opacity(0.16), in: Capsule())
                .help(store.cameraInUse && store.micInUse ? "摄像头与麦克风使用中" : (store.cameraInUse ? "摄像头使用中" : "麦克风使用中"))
            } else if !store.hostSampleTime.isEmpty {
                Text(store.hostSampleTime)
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
                    Button("停止常亮") { store.stopKeepAwake() }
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
            .help(store.keepAwake ? "常亮中 (\(store.keepAwakeBadge ?? "持续"))" : "保持常亮")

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
            .help("刷新")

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
                .help("收起 (⌘⇧M)")
            }
        }
    }

    private var glassTabBar: some View {
        HStack(spacing: 4) {
            ForEach(MonitorTab.allCases, id: \.self) { t in
                Button {
                    tab = t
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
                Label(store.hasUpdate ? "立即升级" : "检查更新", systemImage: "arrow.down.circle")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(store.hasUpdate ? Color.cyan : Color.secondary)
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
            Text(label).font(.system(size: 9.5)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(color).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    func gaugeColors(_ pct: Double, defaultPair: [Color]) -> [Color] {
        if pct >= 85 { return [.orange, .red] }
        if pct >= 70 { return [.yellow, .orange] }
        return defaultPair
    }

    var presenceColor: Color {
        switch store.hostPresence {
        case "active": return .green
        case "working": return .purple
        case "idle": return .orange
        default: return .gray
        }
    }

    var presenceText: String {
        switch store.hostPresence {
        case "active": return "在线"
        case "working": return "后台运行"
        case "idle": return "闲置"
        default: return "离开"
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

