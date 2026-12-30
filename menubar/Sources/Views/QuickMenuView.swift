import SwiftUI
import AppKit

// MARK: - Stay-Open Control-Center-Style Right-Click Quick Popover

struct QuickMenuView: View {
    var store: MonitorStore
    @Bindable var prefs: MenuBarPreferences
    var onOpenMain: () -> Void
    var onOpenMaintenance: () -> Void
    var onClose: () -> Void

    private let awakeChoices: [(label: String, sec: Int?, badge: String)] = [
        ("关", -1, ""),
        ("30m", 1800, "30m"),
        ("1h", 3600, "1h"),
        ("2h", 7200, "2h"),
        ("常亮", nil, "常亮")
    ]

    var body: some View {
        ZStack {
            VisualEffectBackdrop(material: .popover, blending: .behindWindow)
                .ignoresSafeArea()
            DS.Palette.windowScrim
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 10) {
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
                        onClose()
                        store.performSelfUpgrade()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text("新版本 v\(latest)")
                                .font(.system(size: 11, weight: .semibold))
                            Spacer()
                            Text("一键升级")
                                .font(.system(size: 9.5, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.18), in: Capsule())
                        }
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.blue.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                // 1. Menu Bar Metrics Card
                sectionCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("状态栏显示")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            HStack(spacing: 2) {
                                layoutChip("堆叠", active: prefs.barTwoLine) { prefs.barTwoLine = true }
                                layoutChip("分栏", active: !prefs.barTwoLine) { prefs.barTwoLine = false }
                            }
                            .padding(2)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }

                        HStack(spacing: 5) {
                            metricChip("CPU", isOn: prefs.showBarCPU) { prefs.showBarCPU.toggle() }
                            metricChip("内存", isOn: prefs.showBarMem) { prefs.showBarMem.toggle() }
                            metricChip("磁盘", isOn: prefs.showBarDisk) { prefs.showBarDisk.toggle() }
                            metricChip("网速", isOn: prefs.showBarNet) { prefs.showBarNet.toggle() }
                        }
                    }
                }

                // 2. Keep Awake Card (Recessed segmented track)
                sectionCard {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("保持常亮")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if store.keepAwake {
                                HStack(spacing: 4) {
                                    Circle().fill(Color.orange).frame(width: 5, height: 5)
                                    Text(store.keepAwakeBadge ?? "持续中")
                                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.orange)
                                }
                            } else {
                                Text("已关闭")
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
                                        .foregroundStyle(active ? (item.sec == -1 ? Color.primary : Color.orange) : Color.secondary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4.5)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(active ? (item.sec == -1 ? Color.primary.opacity(0.14) : Color.orange.opacity(0.20)) : Color.clear)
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

                // 3. System Preferences Card
                sectionCard {
                    VStack(spacing: 7) {
                        toggleRow(icon: "power.circle", tint: DS.Palette.success, title: "开机启动", isOn: $prefs.launchAtLogin)
                        Divider().opacity(0.14)
                        toggleRow(icon: "globe", tint: .blue, title: "时区自动对齐", isOn: $prefs.autoGuardAITZ)
                        Divider().opacity(0.14)
                        toggleRow(
                            icon: "dock.rectangle",
                            tint: DS.Palette.indigo,
                            title: "程序坞图标",
                            isOn: Binding(get: { !prefs.hideDockIcon }, set: { prefs.hideDockIcon = !$0 })
                        )
                    }
                }

                // Optional External Monitor Input Quick-Switch
                if let ext = HardwareController.shared.displays.first(where: { !$0.isBuiltIn && !$0.inputSources.isEmpty }) {
                    sectionCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("信号源 · \(ext.name)")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            HStack(spacing: 4) {
                                ForEach(ext.inputSources.prefix(4)) { src in
                                    let active = ext.currentInput == src.code
                                    Button {
                                        HardwareController.shared.setInputSource(displayID: ext.id, code: src.code)
                                        store.showToast("已切换 \(ext.name) 至 \(src.label)")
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

                // 4. Control-Center Style 4-Tile Action Grid (Symmetrical, Zero Wrapping!)
                HStack(spacing: 6) {
                    actionTile("面板", icon: "macwindow") {
                        onClose()
                        onOpenMain()
                    }
                    actionTile("维护", icon: "wrench.and.screwdriver") {
                        onClose()
                        onOpenMaintenance()
                    }
                    actionTile("优化", icon: "wand.and.stars") {
                        store.runOptimize()
                    }
                    actionTile("清洁", icon: "sparkles") {
                        onClose()
                        store.startCleanScreen()
                    }
                }

                // Clean Footer
                HStack {
                    Button {
                        onClose()
                        store.checkForUpdates(manual: true)
                    } label: {
                        Text("检查更新")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        NSApplication.shared.terminate(nil)
                    } label: {
                        Text("退出 PulseBar")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
                .padding(.top, 1)
            }
            .padding(12)
        }
        .frame(width: 276)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
        )
    }

    private func sectionCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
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
        }
    }

    private func metricChip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: isOn ? .semibold : .medium))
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
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(active ? Color.primary.opacity(0.14) : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func actionTile(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
