import SwiftUI
import AppKit

// MARK: - Stay-Open Minimalist Right-Click Quick Settings Popover (Dismisses Only on Outside Click / ESC)

struct QuickMenuView: View {
    var store: MonitorStore
    @Bindable var prefs: MenuBarPreferences
    var onOpenMain: () -> Void
    var onOpenDoctor: () -> Void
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
            VisualEffectBackdrop(material: .hudWindow, blending: .behindWindow)
                .ignoresSafeArea()
            DS.Palette.windowScrim
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 10) {
                // 1. Menu Bar Live Metrics (multi-select chips stay open!)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("状态栏数据")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        HStack(spacing: 2) {
                            layoutChip("堆叠", active: prefs.barTwoLine) { prefs.barTwoLine = true }
                            layoutChip("分栏", active: !prefs.barTwoLine) { prefs.barTwoLine = false }
                        }
                        .padding(1.5)
                        .background(Color.black.opacity(0.12), in: Capsule())
                    }

                    HStack(spacing: 5) {
                        metricChip("CPU", isOn: prefs.showBarCPU) { prefs.showBarCPU.toggle() }
                        metricChip("内存", isOn: prefs.showBarMem) { prefs.showBarMem.toggle() }
                        metricChip("磁盘", isOn: prefs.showBarDisk) { prefs.showBarDisk.toggle() }
                        metricChip("网速", isOn: prefs.showBarNet) { prefs.showBarNet.toggle() }
                    }
                }

                Divider().opacity(0.2)

                // 2. Keep Awake Quick Selector (stays open!)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("保持常亮")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if store.keepAwake {
                            Text(store.keepAwakeBadge ?? "持续中")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.orange)
                        }
                    }

                    HStack(spacing: 4) {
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
                                    .font(.system(size: 10, weight: active ? .bold : .medium))
                                    .foregroundStyle(active ? (item.sec == -1 ? Color.primary : Color.orange) : Color.secondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(active ? (item.sec == -1 ? Color.white.opacity(0.18) : Color.orange.opacity(0.18)) : Color.white.opacity(0.06))
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Divider().opacity(0.2)

                // 3. Compact System Toggles
                VStack(spacing: 7) {
                    HStack {
                        Text("开机启动")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                        Toggle("", isOn: $prefs.launchAtLogin)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .labelsHidden()
                    }
                    HStack {
                        Text("时区自动对齐")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                        Toggle("", isOn: $prefs.autoGuardAITZ)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .labelsHidden()
                    }
                    HStack {
                        Text("程序坞图标")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { !prefs.hideDockIcon },
                            set: { prefs.hideDockIcon = !$0 }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                    }
                }

                if let ext = HardwareController.shared.displays.first(where: { !$0.isBuiltIn && !$0.inputSources.isEmpty }) {
                    Divider().opacity(0.2)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("外接信号源 · \(ext.name)")
                            .font(.system(size: 10.5, weight: .semibold))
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
                                        .font(.system(size: 9.5, weight: active ? .bold : .medium))
                                        .foregroundStyle(active ? Color.white : Color.primary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(active ? DS.Palette.accent : Color.white.opacity(0.08))
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if store.hasUpdate, let latest = store.latestVersion {
                    Button {
                        onClose()
                        store.performSelfUpgrade()
                    } label: {
                        HStack {
                            Label("升级 v\(latest)", systemImage: "arrow.down.circle.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            Spacer()
                            Text("一键更新")
                                .font(.system(size: 9.5))
                                .opacity(0.8)
                        }
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Divider().opacity(0.2)

                // 4. Bottom Action Strip
                HStack(spacing: 5) {
                    actionLink("面板", icon: "macwindow") {
                        onClose()
                        onOpenMain()
                    }
                    actionLink("清洁", icon: "sparkles") {
                        onClose()
                        store.startCleanScreen()
                    }
                    actionLink("清 DNS", icon: "arrow.triangle.2.circlepath") {
                        store.flushDNS()
                    }
                    actionLink("诊断", icon: "checkmark.shield") {
                        onClose()
                        onOpenDoctor()
                    }
                    Spacer(minLength: 2)
                    Button("退出") {
                        NSApplication.shared.terminate(nil)
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
        }
        .frame(width: 246)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.9)
        )
    }

    private func metricChip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: isOn ? .bold : .medium))
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isOn ? DS.Palette.accent : Color.white.opacity(0.08))
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                .background(active ? Color.white.opacity(0.22) : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func actionLink(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 9.5, weight: .semibold))
                Text(title).font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
