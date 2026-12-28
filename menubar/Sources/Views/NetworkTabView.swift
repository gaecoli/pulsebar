import SwiftUI

extension PopoverView {
    // MARK: - Tab 3: 网络 (一键切出口 + 清 DNS + 悬停 24h 热力条)

    var networkTab: some View {
        let net = store.summary?.network
        let nodes = net?.nodes ?? []
        let activeNames: Set<String> = {
            var s = Set<String>((net?.groups ?? [:]).values)
            if let aiNode = net?.aiExitTZ?.node, !aiNode.isEmpty { s.insert(aiNode) }
            return s
        }()
        let focusedNode: NodeLatency? = {
            if let sel = selectedNodeName, let found = nodes.first(where: { $0.name == sel }) {
                return found
            }
            if let aiNode = net?.aiExitTZ?.node, let found = nodes.first(where: { $0.name == aiNode }) {
                return found
            }
            if let firstActive = nodes.first(where: { activeNames.contains($0.name) }) {
                return firstActive
            }
            return nodes.first
        }()

        return VStack(spacing: DS.Spacing.lg) {
            if let focused = focusedNode {
                let isActive = activeNames.contains(focused.name)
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
}
