import SwiftUI
import AppKit

extension PopoverView {
    // MARK: - 2B. 开机启动项

    var maintenanceStartupCard: some View {
        LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    CardIconBadge(systemName: "power.circle.fill", tint: DS.Palette.success)
                    Text(L("开机启动项", "Login Items"))
                        .font(DS.Typography.sectionTitle)
                    Text("\(store.startupItems.count)")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(DS.Palette.success)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(DS.Palette.success.opacity(0.11), in: Capsule())
                    Spacer()
                    Text(L("可逆开关", "Reversible"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                if !store.hasCompletedInitialMaintenance && store.startupItems.isEmpty {
                    CompactLoadingRow(message: L("正在读取开机启动项…", "Loading login items…"))
                } else if store.startupItems.isEmpty {
                    maintenanceCheckRow(ok: true, label: L("无用户启动项", "No user login items"), detail: L("~/Library/LaunchAgents 为空", "~/Library/LaunchAgents is empty"))
                } else {
                    VStack(spacing: 5) {
                        ForEach(store.startupItems) { item in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(item.running ? DS.Palette.success : (item.enabled ? DS.Palette.warning : Color.secondary.opacity(0.4)))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.program)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(item.enabled ? .primary : .secondary)
                                        .lineLimit(1)
                                    Text(item.label)
                                        .font(DS.Typography.code)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 4)
                                Button {
                                    store.revealInFinder(path: item.plistPath)
                                } label: {
                                    Image(systemName: "doc.text.magnifyingglass")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 24, height: 24)
                                        .background(DS.Palette.cardFill.opacity(0.75), in: Circle())
                                        .overlay(Circle().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .help(L("在 Finder 中定位 plist", "Reveal plist in Finder"))

                                Button {
                                    store.toggleStartupItem(item)
                                } label: {
                                    Text(item.enabled ? L("禁用", "Disable") : L("启用", "Enable"))
                                        .font(.system(size: 10, weight: .semibold))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background((item.enabled ? DS.Palette.warning : DS.Palette.success).opacity(0.12), in: Capsule())
                                        .overlay(Capsule().strokeBorder((item.enabled ? DS.Palette.warning : DS.Palette.success).opacity(0.28), lineWidth: 0.5))
                                        .foregroundStyle(item.enabled ? DS.Palette.warning : DS.Palette.success)
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(store.isMaintaining || !item.editable)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                        }
                    }
                }
            }
        }
    }

    var maintenancePortsCard: some View {
        let exposedCount = store.listeningPorts.filter(\.isLANExposed).count
        let visiblePorts = store.showAllListeningPorts
            ? store.listeningPorts
            : Array(store.listeningPorts.prefix(12))

        return LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    CardIconBadge(
                        systemName: "network",
                        tint: exposedCount > 0 ? DS.Palette.warning : DS.Palette.accent
                    )
                    Text(L("本地监听端口 · 暴露面审计", "Listening Ports · Exposure Audit"))
                        .font(DS.Typography.sectionTitle)
                    if !store.listeningPorts.isEmpty {
                        Text("\(store.listeningPorts.count)")
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(DS.Palette.accent)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 1.5)
                            .background(DS.Palette.accent.opacity(0.11), in: Capsule())

                        if exposedCount > 0 {
                            Text(L("\(exposedCount) 个对外暴露", "\(exposedCount) LAN-exposed"))
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(DS.Palette.warning)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 1.5)
                                .background(DS.Palette.warning.opacity(0.12), in: Capsule())
                        } else {
                            Text(L("全部仅本机", "Loopback only"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(DS.Palette.success)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 1.5)
                                .background(DS.Palette.success.opacity(0.11), in: Capsule())
                        }
                    }
                    Spacer()
                    Button {
                        store.refreshListeningPorts()
                    } label: {
                        Label(store.isScanningPorts ? L("检测中…", "Checking…") : L("刷新端口", "Refresh"), systemImage: "arrow.clockwise")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(DS.Palette.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(DS.Palette.accent.opacity(0.10), in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isScanningPorts)
                }

                if store.listeningPorts.isEmpty {
                    Text(L("点击「刷新端口」按需审计本机 LISTEN 端口及局域网暴露面（零后台轮询）", "Click Refresh to audit local LISTEN ports and LAN exposure on demand (zero polling)"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                } else {
                    VStack(spacing: 4.5) {
                        ForEach(visiblePorts) { p in
                            let exposed = p.isLANExposed
                            let addrDisplay = p.address == "*" ? "0.0.0.0 / *" : p.address
                            HStack(spacing: 7) {
                                Text(":\(String(p.port))")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(exposed ? DS.Palette.warning : DS.Palette.accent)
                                    .frame(width: 54, alignment: .leading)
                                Text(p.process)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                Text(exposed ? L("局域网暴露", "LAN") : L("仅本机", "Local"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(exposed ? DS.Palette.warning : .secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        (exposed ? DS.Palette.warning.opacity(0.13) : DS.Palette.cardFill.opacity(0.85)),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            exposed ? DS.Palette.warning.opacity(0.26) : DS.Palette.hairline,
                                            lineWidth: 0.5
                                        )
                                    )
                                    .help(exposed
                                          ? L("监听在 \(addrDisplay)，同局域网设备或外部探测可能访问此端口", "Bound to \(addrDisplay) — reachable from LAN")
                                          : L("仅监听在 \(addrDisplay)，外部设备无法直接连入", "Bound to \(addrDisplay) — loopback only"))
                                Text(addrDisplay)
                                    .font(DS.Typography.code)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text("PID \(p.pid)")
                                    .font(DS.Typography.code)
                                    .foregroundStyle(.secondary.opacity(0.8))
                                Spacer()
                                if p.pid > 1 && p.pid != getpid() {
                                    Button {
                                        store.stopListeningPort(p)
                                    } label: {
                                        Text(L("终止", "Stop"))
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(DS.Palette.danger)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(DS.Palette.danger.opacity(0.10), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                    .strokeBorder(exposed ? DS.Palette.warning.opacity(0.25) : DS.Palette.hairline, lineWidth: 0.5)
                            )
                        }
                    }

                    if store.listeningPorts.count > 12 {
                        Button {
                            store.showAllListeningPorts.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Text(store.showAllListeningPorts
                                     ? L("收起列表", "Show less")
                                     : L("展开全部 \(store.listeningPorts.count) 个端口", "Show all \(store.listeningPorts.count) ports"))
                                    .font(.system(size: 10, weight: .medium))
                                Image(systemName: store.showAllListeningPorts ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(DS.Palette.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    var maintenanceChromeShieldCard: some View {
        let st = store.chromeShieldStatus
        return LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    CardIconBadge(
                        systemName: "shield.lefthalf.filled",
                        tint: st.nativeHostInstalled ? DS.Palette.success : DS.Palette.accent
                    )
                    Text(L("Chrome 隐私盾（MV3 扩展）", "Chrome Privacy Shield (MV3)"))
                        .font(DS.Typography.sectionTitle)
                    Text(st.nativeHostInstalled
                         ? L("0 端口联动就绪", "0-Port Sync Ready")
                         : L("未启用联动", "Sync Not Installed"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(st.nativeHostInstalled ? DS.Palette.success : DS.Palette.warning)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(
                            (st.nativeHostInstalled ? DS.Palette.success : DS.Palette.warning).opacity(0.11),
                            in: Capsule()
                        )
                    Spacer()
                }

                Text(L(
                    "拦截公网页面扫描本机 localhost / 127.0.0.1 / 局域网端口，启用 WebRTC 防内网 IP 泄漏，并通过 Native Messaging 与 PulseBar 零开放端口联动。",
                    "Blocks external sites from scanning localhost / 127.0.0.1 / LAN ports, prevents WebRTC local IP leaks, and syncs via zero-open-port Native Messaging."
                ))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 7) {
                    Button {
                        store.installChromeShieldSync()
                    } label: {
                        Label(
                            st.nativeHostInstalled ? L("刷新 0 端口联动", "Refresh Sync") : L("启用 0 端口联动", "Enable 0-Port Sync"),
                            systemImage: "link.badge.plus"
                        )
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(DS.Palette.accent.opacity(0.11), in: Capsule())
                        .overlay(Capsule().strokeBorder(DS.Palette.accent.opacity(0.24), lineWidth: 0.5))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        store.revealChromeExtensionFolder()
                    } label: {
                        Label(L("打开扩展目录", "Reveal Extension"), systemImage: "folder")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        store.launchIsolatedChrome()
                    } label: {
                        Label(L("隔离浏览器", "Isolated Chrome"), systemImage: "safari")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer()
                    if !st.installedBrowsers.isEmpty {
                        Text(st.installedBrowsers.joined(separator: " · "))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    var maintenanceDoctorCard: some View {
        let lines = store.doctorLines
        let warns = lines.filter { !$0.ok }.count
        let cols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
        let aiSourceItem = lines.first { $0.label == "AI 工具数据源" }
        let regularItems = lines
            .filter { $0.label != "AI 工具数据源" }
            .sorted { !$0.ok && $1.ok }

        return LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    CardIconBadge(
                        systemName: warns == 0 ? "checkmark.shield.fill" : "exclamationmark.triangle.fill",
                        tint: warns == 0 ? DS.Palette.success : DS.Palette.warning
                    )
                    Text(warns == 0
                         ? L("系统自检 · 全部通过", "System Doctor · All Passed")
                         : L("系统自检 · \(warns) 项告警", "System Doctor · \(warns) Warning(s)"))
                        .font(DS.Typography.sectionTitle)
                    if !lines.isEmpty {
                        Text("\(lines.count)")
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(warns == 0 ? DS.Palette.success : DS.Palette.warning)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 1.5)
                            .background((warns == 0 ? DS.Palette.success : DS.Palette.warning).opacity(0.11), in: Capsule())
                    }
                    Spacer()
                    Button {
                        let text = store.doctorLines.map { "[\($0.ok ? "PASS" : "WARN")] \($0.label): \($0.detail)" }.joined(separator: "\n")
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        store.showToast(L("自检报告已复制", "Doctor report copied"))
                    } label: {
                        Label(L("复制报告", "Copy Report"), systemImage: "doc.on.doc")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if lines.isEmpty {
                    CompactLoadingRow(message: L("正在执行系统自检…", "Running system diagnostics…"))
                } else {
                    // Symmetrical 2-column grid for standard checks (full text, zero truncation)
                    LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                        ForEach(Array(regularItems.enumerated()), id: \.offset) { _, item in
                            maintenanceCheckRow(
                                ok: item.ok,
                                label: item.label,
                                detail: formatDoctorDetail(label: item.label, raw: item.detail, ok: item.ok)
                            )
                            .help(item.detail)
                        }
                    }

                    // Full-width structured AI Data Sources section (shows every single provider cleanly with zero cutoff)
                    if let aiItem = aiSourceItem {
                        doctorAIDataSourcesCard(ok: aiItem.ok, rawDetail: aiItem.detail)
                    }
                }
            }
        }
    }

    private func formatDoctorDetail(label: String, raw: String, ok: Bool) -> String {
        guard ok else { return raw }
        if label == "账本完整性", raw.hasPrefix("PBL3 v3 · ") {
            return String(raw.dropFirst("PBL3 v3 · ".count))
        }
        if label == "本地账本存储", let range = raw.range(of: #"(\d+) B"#, options: .regularExpression) {
            let numStr = raw[range].replacingOccurrences(of: " B", with: "")
            if let bytes = Int64(numStr) {
                var cleaned = raw
                cleaned.replaceSubrange(range, with: PulseBarHygiene.fmtBytes(bytes))
                return cleaned.replacingOccurrences(of: " (LZ4)", with: "")
            }
        }
        return raw
    }

    private func doctorAIDataSourcesCard(ok: Bool, rawDetail: String) -> some View {
        let parsed = parseDoctorProviders(rawDetail)
        let activeProviders = parsed.filter { $0.events > 0 }
        let sorted = parsed.sorted { lhs, rhs in
            if (lhs.events > 0) != (rhs.events > 0) { return lhs.events > rhs.events }
            if lhs.events != rhs.events { return lhs.events > rhs.events }
            return lhs.name < rhs.name
        }
        let chipCols = [GridItem(.adaptive(minimum: 112, maximum: 180), spacing: 6)]

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(ok ? DS.Palette.success : DS.Palette.warning)
                Text(L("AI 工具数据源", "AI Data Sources"))
                    .font(.system(size: 11.5, weight: .semibold))
                Text(L("\(activeProviders.count) 个有记录 · 共 \(parsed.count) 个源", "\(activeProviders.count) active · \(parsed.count) total"))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
            }

            if parsed.isEmpty {
                Text(rawDetail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVGrid(columns: chipCols, alignment: .leading, spacing: 6) {
                    ForEach(sorted, id: \.raw) { p in
                        let isActive = p.events > 0
                        HStack(spacing: 5) {
                            Circle()
                                .fill(isActive ? DS.Palette.success : Color.secondary.opacity(0.32))
                                .frame(width: 5.5, height: 5.5)
                            Text(p.name)
                                .font(.system(size: 10.5, weight: isActive ? .semibold : .regular))
                                .foregroundStyle(isActive ? .primary : .secondary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(isActive ? AIViewHelpers.fmtTok(p.events) : L("空闲", "Idle"))
                                .font(.system(size: 9.5, weight: isActive ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundStyle(isActive ? DS.Palette.success : .secondary.opacity(0.75))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            isActive ? DS.Palette.success.opacity(0.08) : DS.Palette.cardFill.opacity(0.72),
                            in: RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                .strokeBorder(isActive ? DS.Palette.success.opacity(0.24) : DS.Palette.hairline, lineWidth: 0.5)
                        )
                        .help(isActive
                              ? L("\(p.name)：已采集 \(p.events) 条记录", "\(p.name): \(p.events) recorded events")
                              : L("\(p.name)：当前无本地记录", "\(p.name): no local events yet"))
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                .strokeBorder(DS.Palette.hairline, lineWidth: 0.55)
        )
    }

    private func parseDoctorProviders(_ raw: String) -> [(raw: String, name: String, events: Int64)] {
        // Parses tokens like "antigravity:ok(4673) claude:idle(0)"
        raw.split(separator: " ").compactMap { token in
            let s = String(token)
            guard let colonIdx = s.firstIndex(of: ":") else { return nil }
            let key = String(s[..<colonIdx])
            let rest = String(s[s.index(after: colonIdx)...])
            var count: Int64 = 0
            if let lParen = rest.firstIndex(of: "("), let rParen = rest.firstIndex(of: ")"), lParen < rParen {
                count = Int64(rest[rest.index(after: lParen)..<rParen]) ?? 0
            }
            return (raw: key, name: AIViewHelpers.prettyProviderName(key), events: count)
        }
    }

    func maintenanceCheckRow(ok: Bool, label: String, detail: String) -> some View {
        let fg: Color = ok ? Color.primary : DS.Palette.warning
        let iconColor: Color = ok ? DS.Palette.success : DS.Palette.warning
        let bg: Color = ok ? DS.Palette.surfaceSubtle : DS.Palette.warning.opacity(0.10)
        let border: Color = ok ? DS.Palette.hairline : DS.Palette.warning.opacity(0.28)
        return HStack(alignment: .top, spacing: 7.5) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(iconColor)
                .font(.system(size: 11.5))
                .padding(.top, 1.5)
            VStack(alignment: .leading, spacing: 2.5) {
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(fg)
                    .lineLimit(1)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(bg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(border, lineWidth: 0.55)
        )
    }
}
