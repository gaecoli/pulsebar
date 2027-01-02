import SwiftUI
import AppKit

// MARK: - Stay-Open Control-Center-Style Right-Click Quick Popover

struct QuickMenuView: View {
    static let width: CGFloat = DS.Size.quickMenuWidth
    var onHeight: (CGFloat) -> Void
    var store: MonitorStore
    @Bindable var prefs: MenuBarPreferences
    var onOpenMain: () -> Void
    var onOpenMaintenance: () -> Void
    var onClose: () -> Void

    @State private var showThresholdSliders = false

    private var awakeChoices: [(label: String, sec: Int?, badge: String)] {
        [
            (L("关", "Off"), -1, ""),
            ("30m", 1800, "30m"),
            ("1h", 3600, "1h"),
            ("2h", 7200, "2h"),
            (L("常亮", "Always"), nil, "常亮")
        ]
    }

    var body: some View {
        // Read prefs.language so SwiftUI re-renders immediately when toggled
        let _ = prefs.language

        ZStack {
            VisualEffectBackdrop(material: .popover, blending: .behindWindow)
                .ignoresSafeArea()
            DS.Palette.windowScrim
                .ignoresSafeArea()

            ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 9) {
                // Header
                HStack(spacing: 6) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(DS.Palette.accent)
                    Text("PulseBar")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("v\(store.currentVersion)")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 2)

                // Update banner (only when new version exists)
                if store.hasUpdate, let latest = store.latestVersion {
                    Button {
                        store.performSelfUpgrade()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text(L("新版本 v\(latest)", "Update v\(latest)"))
                                .font(.system(size: 11, weight: .semibold))
                            Spacer()
                            Text(L("一键升级", "Upgrade"))
                                .font(.system(size: 9.5, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(DS.Palette.accent.opacity(0.18), in: Capsule())
                        }
                        .foregroundStyle(DS.Palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(DS.Palette.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                // 1. Menu Bar Metrics Card
                sectionCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L("状态栏显示", "Menu Bar Metrics"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            HStack(spacing: 2) {
                                layoutChip(L("堆叠", "Stack"), active: prefs.barTwoLine) { prefs.barTwoLine = true }
                                layoutChip(L("分栏", "Inline"), active: !prefs.barTwoLine) { prefs.barTwoLine = false }
                            }
                            .padding(2)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }

                        HStack(spacing: 4) {
                            metricChip("CPU", isOn: prefs.showBarCPU) { prefs.showBarCPU.toggle() }
                            metricChip(L("内存", "MEM"), isOn: prefs.showBarMem) { prefs.showBarMem.toggle() }
                            metricChip(L("磁盘", "SSD"), isOn: prefs.showBarDisk) { prefs.showBarDisk.toggle() }
                            metricChip(L("网速", "NET"), isOn: prefs.showBarNet) { prefs.showBarNet.toggle() }
                            if store.hostBatteryPct >= 0 {
                                metricChip(L("电池", "BAT"), isOn: prefs.showBarBattery) { prefs.showBarBattery.toggle() }
                            }
                            metricChip("AI$", isOn: prefs.showBarAIUSD) { prefs.showBarAIUSD.toggle() }
                        }

                        HStack(spacing: 4) {
                            Text(L("预设", "Preset"))
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                            Spacer()
                            layoutChip(L("极简", "Min"), active: !prefs.anyBarMetricEnabled) { prefs.applyPreset("minimal") }
                            layoutChip(L("开发", "Dev"), active: prefs.showBarCPU && prefs.showBarMem && prefs.showBarNet && !prefs.showBarDisk) { prefs.applyPreset("dev") }
                            if store.hostBatteryPct >= 0 {
                                layoutChip(L("续航", "Bat"), active: prefs.showBarCPU && prefs.showBarBattery && !prefs.showBarMem) { prefs.applyPreset("battery") }
                            }
                        }
                    }
                }

                // 2. Keep Awake Card (Recessed segmented track)
                sectionCard {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(L("保持常亮", "Keep Awake"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if store.keepAwake {
                                HStack(spacing: 4) {
                                    Circle().fill(DS.Palette.warning).frame(width: 5, height: 5)
                                    Text(store.keepAwakeBadge == "常亮" ? L("常亮", "Active") : (store.keepAwakeBadge ?? L("持续中", "Active")))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(DS.Palette.warning)
                                }
                            } else {
                                Text(L("已关闭", "Off"))
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        HStack(spacing: 2) {
                            ForEach(awakeChoices, id: \.label) { item in
                                let active: Bool = {
                                    if item.sec == -1 { return !store.keepAwake }
                                    return store.keepAwake && store.keepAwakeBadge == item.badge
                                }()
                                Button {
                                    if item.sec == -1 {
                                        store.stopKeepAwake()
                                    } else {
                                        store.startKeepAwake(seconds: item.sec, label: item.badge)
                                    }
                                } label: {
                                    Text(item.label)
                                        .font(.system(size: 10, weight: active ? .semibold : .regular))
                                        .foregroundStyle(active ? (item.sec == -1 ? Color.primary : DS.Palette.warning) : Color.secondary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4.5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(active ? (item.sec == -1 ? Color.primary.opacity(0.14) : DS.Palette.warning.opacity(0.20)) : Color.clear)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(2.5)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }

                // 3. System Preferences & Alerts Card
                sectionCard {
                    VStack(spacing: 7) {
                        toggleRow(icon: "power.circle", tint: DS.Palette.success, title: L("开机启动", "Launch at Login"), isOn: $prefs.launchAtLogin)
                        Divider().opacity(0.14)
                        toggleRow(icon: "bell.badge", tint: DS.Palette.warning, title: L("阈值告警提醒", "Threshold Alerts"), isOn: $prefs.thresholdAlertsEnabled)
                        if prefs.thresholdAlertsEnabled {
                            HStack(spacing: 6) {
                                Text(L("AI 日预算", "AI Daily Budget"))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    prefs.aiDailyBudgetUSD = max(0, prefs.aiDailyBudgetUSD - 5)
                                } label: {
                                    Image(systemName: "minus.circle")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("AI 日预算减少 5 美元", "Decrease daily AI budget by $5"))
                                .help(L("AI 日预算减少 5 美元", "Decrease daily AI budget by $5"))
                                Text(prefs.aiDailyBudgetUSD > 0 ? String(format: "$%.0f", prefs.aiDailyBudgetUSD) : L("关闭", "Off"))
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .frame(minWidth: 34)
                                    .foregroundStyle(prefs.aiDailyBudgetUSD > 0 ? DS.Palette.accent : .secondary)
                                Button {
                                    prefs.aiDailyBudgetUSD = min(200, prefs.aiDailyBudgetUSD + 5)
                                } label: {
                                    Image(systemName: "plus.circle")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("AI 日预算增加 5 美元", "Increase daily AI budget by $5"))
                                .help(L("AI 日预算增加 5 美元", "Increase daily AI budget by $5"))
                                Button {
                                    withAnimation(.easeOut(duration: 0.14)) { showThresholdSliders.toggle() }
                                } label: {
                                    Image(systemName: showThresholdSliders ? "chevron.up" : "slider.horizontal.3")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(showThresholdSliders ? L("收起告警阈值", "Collapse thresholds") : L("展开告警阈值", "Expand thresholds"))
                                .help(showThresholdSliders ? L("收起告警阈值", "Collapse thresholds") : L("展开告警阈值", "Expand thresholds"))
                            }
                            .padding(.leading, 23)

                            if showThresholdSliders {
                                VStack(spacing: 4) {
                                    thresholdSliderRow("CPU", value: $prefs.cpuAlertThreshold, range: 60...98, suffix: "%")
                                    thresholdSliderRow(L("内存", "MEM"), value: $prefs.memAlertThreshold, range: 65...98, suffix: "%")
                                    thresholdSliderRow(L("磁盘余", "Disk"), value: $prefs.diskFreeAlertGB, range: 5...60, suffix: "G")
                                }
                                .padding(.leading, 23)
                                .padding(.top, 2)
                            }
                        }
                        if !MenuBarFinderService.isTahoeOrLater {
                            Divider().opacity(0.14)
                            toggleRow(icon: "menubar.arrow.up.rectangle", tint: DS.Palette.accent, title: L("菜单栏收纳 (Hidden Bar)", "Hidden Bar Collapse"), isOn: $prefs.hiddenBarEnabled)
                            if prefs.hiddenBarEnabled {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Button {
                                            prefs.toggleHiddenBar()
                                        } label: {
                                            Text(prefs.hiddenBarCollapsed ? L("展开图标", "Expand") : L("立即收起", "Collapse"))
                                                .font(.system(size: 9.5, weight: .semibold))
                                                .foregroundStyle(DS.Palette.accent)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(DS.Palette.accent.opacity(0.14), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        Button {
                                            prefs.hiddenBarAutoHide.toggle()
                                        } label: {
                                            Text(L("12s 自动收起", "Auto-hide 12s"))
                                                .font(.system(size: 9.5, weight: prefs.hiddenBarAutoHide ? .semibold : .regular))
                                                .foregroundStyle(prefs.hiddenBarAutoHide ? .primary : .secondary)
                                                .padding(.horizontal, 6.5)
                                                .padding(.vertical, 2)
                                                .background(prefs.hiddenBarAutoHide ? Color.primary.opacity(0.12) : Color.primary.opacity(0.05), in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        Spacer()
                                    }
                                    Text(L("按住 ⌘ 将图标拖到 | 分隔线左侧即可隐藏", "⌘-drag icons left of | separator to hide"))
                                        .font(.system(size: 8.8))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.leading, 23)
                            }
                        }
                        Divider().opacity(0.14)
                        toggleRow(icon: "globe", tint: .blue, title: L("时区自动对齐", "Auto TZ Guard"), isOn: $prefs.autoGuardAITZ)
                        Divider().opacity(0.14)
                        toggleRow(
                            icon: "dock.rectangle",
                            tint: DS.Palette.indigo,
                            title: L("程序坞图标", "Show Dock Icon"),
                            isOn: Binding(get: { !prefs.hideDockIcon }, set: { prefs.hideDockIcon = !$0 })
                        )
                        Divider().opacity(0.14)
                        HStack(spacing: 7) {
                            Image(systemName: "circle.lefthalf.filled")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text(L("外观模式", "Appearance"))
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            HStack(spacing: 2) {
                                layoutChip(L("自动", "Auto"), active: prefs.appearance == .system) { prefs.appearance = .system }
                                layoutChip(L("浅", "Light"), active: prefs.appearance == .light) { prefs.appearance = .light }
                                layoutChip(L("深", "Dark"), active: prefs.appearance == .dark) { prefs.appearance = .dark }
                            }
                            .padding(2)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        Divider().opacity(0.14)
                        HStack(spacing: 7) {
                            Image(systemName: "keyboard")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text(L("快捷键", "Hotkey"))
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            HStack(spacing: 2) {
                                ForEach(HotKeyPreset.allCases) { p in
                                    layoutChip(p == .optSpace ? "⌥␣" : p.label, active: prefs.hotKeyPreset == p) {
                                        prefs.hotKeyPreset = p
                                    }
                                }
                            }
                            .padding(2)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        Divider().opacity(0.14)
                        HStack(spacing: 7) {
                            Image(systemName: "character.bubble")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(DS.Palette.teal)
                                .frame(width: 16)
                            Text(L("界面语言", "Language"))
                                .font(.system(size: 11, weight: .medium))
                            Spacer()
                            HStack(spacing: 2) {
                                layoutChip(L("自动", "Auto"), active: prefs.language == .system) { prefs.language = .system }
                                layoutChip("中", active: prefs.language == .zh) { prefs.language = .zh }
                                layoutChip("EN", active: prefs.language == .en) { prefs.language = .en }
                            }
                            .padding(2)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                }

                // Optional External Monitor Input Quick-Switch
                if let ext = HardwareController.shared.displays.first(where: { !$0.isBuiltIn && !$0.inputSources.isEmpty }) {
                    sectionCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("信号源 · \(ext.name)", "Input · \(ext.name)"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                ForEach(ext.inputSources.prefix(4)) { src in
                                    let active = ext.currentInput == src.code
                                    Button {
                                        HardwareController.shared.setInputSource(displayID: ext.id, code: src.code)
                                        store.showToast(L("已切换 \(ext.name) 至 \(src.label)", "Switched \(ext.name) to \(src.label)"))
                                    } label: {
                                        Text(src.label)
                                            .font(.system(size: 9.5, weight: active ? .semibold : .medium))
                                            .foregroundStyle(active ? Color.white : Color.primary)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 4)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(active ? DS.Palette.accent : Color.primary.opacity(0.08))
                                            )
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                // 4. Control-Center Style 5-Tile Action Grid (Symmetrical, Zero Wrapping!)
                HStack(spacing: 5) {
                    actionTile(L("面板", "Panel"), icon: "macwindow") {
                        onClose()
                        onOpenMain()
                    }
                    actionTile(L("图标", "Icons"), icon: "menubar.rectangle") {
                        onClose()
                        AppDelegate.sharedDelegate?.toggleMenuBarFinder()
                    }
                    actionTile(L("维护", "Clean"), icon: "wrench.and.screwdriver") {
                        onClose()
                        onOpenMaintenance()
                    }
                    actionTile(store.isMaintaining ? L("优化中", "Busy") : L("优化", "Optimize"),
                               icon: store.isMaintaining ? "hourglass" : "wand.and.stars",
                               disabled: store.isMaintaining) {
                        store.runOptimize()
                    }
                    actionTile(L("清洁", "Wipe"), icon: "sparkles") {
                        store.startCleanScreen()
                    }
                }

                // Inline feedback strip so QuickMenu actions stay visible even when main panel is closed
                if let toast = store.toastText, !toast.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(DS.Palette.success)
                        Text(toast)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(DS.Palette.success.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.success.opacity(0.24), lineWidth: 0.6))
                }

                // Clean Footer
                HStack {
                    Button {
                        onClose()
                        store.checkForUpdates(manual: true)
                    } label: {
                        Text(L("检查更新", "Check Updates"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        AppDelegate.sharedDelegate?.quitEntireApp()
                    } label: {
                        Text(L("退出", "Quit"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
                .padding(.top, 1)
            }
            .padding(12)
            .frame(width: Self.width)
            .background(GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size.height, initial: true) { _, h in
                    DispatchQueue.main.async { onHeight(h) }
                }
            })
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: Self.width)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(DS.Palette.cardBorder, lineWidth: 0.85)
        )
    }

    private func sectionCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
    }

    private func thresholdSliderRow(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, suffix: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
            Slider(value: value, in: range, step: 1)
                .controlSize(.mini)
                .accessibilityLabel(label)
                .accessibilityValue(String(format: "%.0f%@", value.wrappedValue, suffix))
            Text(String(format: "%.0f%@", value.wrappedValue, suffix))
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .trailing)
        }
    }

    private func toggleRow(icon: String, tint: Color, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 16)
            Text(title)
                .font(.system(size: 11, weight: .medium))
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel(title)
        }
    }

    private func metricChip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: isOn ? .semibold : .medium))
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isOn ? DS.Palette.accent : Color.primary.opacity(0.08))
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func layoutChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? .primary : .secondary)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(active ? Color.primary.opacity(0.14) : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func actionTile(_ title: String, icon: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(disabled ? Color.secondary : Color.primary)
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(DS.Palette.surfaceSubtle)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(DS.Palette.hairline.opacity(0.6), lineWidth: 0.5)
            )
            .opacity(disabled ? 0.6 : 1.0)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}
