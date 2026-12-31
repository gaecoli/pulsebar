import SwiftUI
import AppKit

extension PopoverView {
    // MARK: - 2B. 开机启动项（右栏）

    var maintenanceStartupCard: some View {
        LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "power.circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Palette.success)
                    Text(L("开机启动项 · \(store.startupItems.count)", "Login Items · \(store.startupItems.count)"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Text(L("可逆开关", "Reversible"))
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }

                if !store.hasCompletedInitialMaintenance && store.startupItems.isEmpty {
                    compactLoadingRow(L("正在读取开机启动项…", "Loading login items…"))
                } else if store.startupItems.isEmpty {
                    maintenanceCheckRow(ok: true, label: L("无用户启动项", "No user login items"), detail: L("~/Library/LaunchAgents 为空", "~/Library/LaunchAgents is empty"))
                } else {
                    VStack(spacing: 4.5) {
                        ForEach(store.startupItems) { item in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(item.running ? DS.Palette.success : (item.enabled ? DS.Palette.warning : Color.secondary.opacity(0.4)))
                                    .frame(width: 6.5, height: 6.5)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.program)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(item.enabled ? .primary : .secondary)
                                        .lineLimit(1)
                                    Text(item.label)
                                        .font(.system(size: 8.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 2)
                                Button {
                                    store.revealInFinder(path: item.plistPath)
                                } label: {
                                    Image(systemName: "doc.text.magnifyingglass")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(L("在 Finder 中定位 plist", "Reveal plist in Finder"))

                                Button {
                                    store.toggleStartupItem(item)
                                } label: {
                                    Text(item.enabled ? L("禁用", "Disable") : L("启用", "Enable"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background((item.enabled ? DS.Palette.warning : DS.Palette.success).opacity(0.14), in: Capsule())
                                        .foregroundStyle(item.enabled ? DS.Palette.warning : DS.Palette.success)
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isMaintaining || !item.editable)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
        }
    }


    var maintenancePortsCard: some View {
        LiquidGlassCard(padding: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "network")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                    Text(L("本地监听端口", "Listening TCP Ports"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button {
                        store.refreshListeningPorts()
                    } label: {
                        Label(store.isScanningPorts ? L("检测中…", "Checking…") : L("刷新端口", "Refresh"), systemImage: "arrow.clockwise")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(DS.Palette.accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isScanningPorts)
                }

                if store.listeningPorts.isEmpty {
                    Text(L("点击「刷新端口」按需查看本机 LISTEN 端口与进程（零后台轮询）", "Click Refresh to inspect local LISTEN ports on demand (zero polling)"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.listeningPorts.prefix(15)) { p in
                        HStack(spacing: 6) {
                            Text(":\(p.port)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(DS.Palette.accent)
                                .frame(width: 48, alignment: .leading)
                            Text(p.process)
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                            Text("PID \(p.pid)")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if p.pid > 1 && p.pid != getpid() {
                                Button(L("终止", "Stop")) {
                                    store.stopListeningPort(p)
                                }
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(DS.Palette.danger)
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 1.5)
                    }
                }
            }
        }
    }

    var maintenanceDoctorCard: some View {
        let warns = store.doctorLines.filter { !$0.ok }.count
        let cols = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

        return LiquidGlassCard(padding: 9) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: warns == 0 ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(warns == 0 ? DS.Palette.success : DS.Palette.warning)
                    Text(warns == 0 ? L("系统自检 · 全部通过 (\(store.doctorLines.count))", "System Doctor · All Passed (\(store.doctorLines.count))") : L("系统自检 · \(warns) 项告警", "System Doctor · \(warns) Warning(s)"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button {
                        let text = store.doctorLines.map { "[\($0.ok ? "PASS" : "WARN")] \($0.label): \($0.detail)" }.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        store.showToast(L("自检报告已复制", "Doctor report copied"))
                    } label: {
                        Label(L("复制报告", "Copy Report"), systemImage: "doc.on.doc")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                if store.doctorLines.isEmpty {
                    compactLoadingRow(L("正在执行 9 项系统自检…", "Running 9-point diagnostics…"))
                } else {
                    let sorted = store.doctorLines.sorted { !$0.ok && $1.ok }
                    LazyVGrid(columns: cols, spacing: 5) {
                        ForEach(Array(sorted.enumerated()), id: \.offset) { _, item in
                            maintenanceCheckRow(ok: item.ok, label: item.label, detail: item.detail)
                        }
                    }
                }
            }
        }
    }

    func maintenanceCheckRow(ok: Bool, label: String, detail: String) -> some View {
        let fg: Color = ok ? Color.primary : Color.orange
        let iconColor: Color = ok ? DS.Palette.success : DS.Palette.warning
        let bg: Color = ok ? Color.white.opacity(0.06) : Color.orange.opacity(0.14)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(iconColor)
                .font(.system(size: 10.5))
                .padding(.top, 1.5)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(fg)
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
