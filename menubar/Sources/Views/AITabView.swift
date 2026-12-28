import SwiftUI
import Charts

extension PopoverView {
    // MARK: - Tab 2: AI 算力

    var aiRangeBar: some View {
        HStack(spacing: 4) {
            ForEach(TokenRange.allCases, id: \.self) { r in
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { range = r }
                } label: {
                    Text(r.rawValue)
                        .font(.system(size: 11, weight: range == r ? .semibold : .regular))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .background(range == r ? Color.white.opacity(0.2) : Color.clear, in: Capsule())
                        .foregroundStyle(range == r ? .primary : .secondary)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.black.opacity(0.12), in: Capsule())
    }

    var aiTab: some View {
        VStack(spacing: 10) {
            aiHeroCard
            isolatedLauncherCard

            if range == .d7 || range == .d30 {
                tokenTrendChartCard
            }

            modelBreakdownCard
            quotasCard
        }
    }


    private var aiHeroCard: some View {
        let stats = currentRangeStats
        return LiquidGlassCard {
            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(range.rawValue)总 Token")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(fmtTok(stats.total))
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(String(format: "等效 $%.2f", stats.usd))
                            .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                        Text(String(format: "缓存省 $%.2f", stats.savedUSD))
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Color.green.opacity(0.22), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                HStack(spacing: 0) {
                    miniStat(label: "Input", value: fmtTok(stats.input), color: .cyan)
                    Divider().frame(height: 20).opacity(0.25)
                    miniStat(label: "Output", value: fmtTok(stats.output), color: .purple)
                    Divider().frame(height: 20).opacity(0.25)
                    miniStat(label: "Cache", value: fmtTok(stats.cacheRead), color: .mint)
                    Divider().frame(height: 20).opacity(0.25)
                    miniStat(label: "命中率", value: String(format: "%.1f%%", stats.hitPct), color: .green)
                }
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var tokenTrendChartCard: some View {
        let days = (range == .d7 ? store.summary?.last7Days : store.summary?.last30Days) ?? []
        let hoveredDay = hoveredDayDate.flatMap { dt in days.first(where: { $0.shortDate == dt }) }
        return LiquidGlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if let hd = hoveredDay {
                        Text("\(hd.shortDate) · \(fmtTok(hd.total.total)) · 命中\(String(format: "%.0f%%", hd.cacheHitRatePct)) · \(hd.total.events)次")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.blue)
                    } else {
                        Text(range == .d7 ? "近 7 天消耗走势" : "近 30 天消耗走势")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        Text("\(days.filter { $0.total.total > 0 }.count) 活跃天")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                Chart(days) { d in
                    let isHov = hoveredDay?.shortDate == d.shortDate
                    BarMark(
                        x: .value("日期", d.shortDate),
                        y: .value("M", Double(d.total.total) / 1_000_000.0)
                    )
                    .foregroundStyle(
                        isHov
                        ? LinearGradient(colors: [.white, .cyan], startPoint: .bottom, endPoint: .top)
                        : LinearGradient(colors: [.mint.opacity(0.85), .cyan, .blue], startPoint: .bottom, endPoint: .top)
                    )
                    .opacity(hoveredDay == nil || isHov ? 1.0 : 0.45)
                    .cornerRadius(range == .d7 ? 6 : 3)
                }
                .chartXAxis {
                    if range == .d7 {
                        AxisMarks(values: .automatic) { _ in AxisValueLabel().font(.system(size: 9, design: .monospaced)) }
                    } else {
                        AxisMarks(values: .stride(by: 6)) { _ in AxisValueLabel().font(.system(size: 9, design: .monospaced)) }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                        AxisGridLine().foregroundStyle(Color.white.opacity(0.08))
                        AxisValueLabel {
                            if let v = val.as(Double.self) {
                                Text(String(format: "%.0fM", v)).font(.system(size: 9, design: .monospaced))
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let loc):
                                    let origin = geo[proxy.plotAreaFrame].origin
                                    if let dt: String = proxy.value(atX: loc.x - origin.x), hoveredDayDate != dt {
                                        withAnimation(.easeOut(duration: 0.1)) { hoveredDayDate = dt }
                                    }
                                case .ended:
                                    withAnimation(.easeOut(duration: 0.15)) { hoveredDayDate = nil }
                                }
                            }
                    }
                }
                .frame(height: 120)
            }
        }
    }

    private var modelBreakdownCard: some View {
        let items: [ModelUsageItem] = range == .today
            ? (store.live?.todayByModel ?? store.summary?.todayByModel ?? [])
            : (store.summary?.allByModel ?? [])
        let maxTok = max(items.map(\.totalTokens).max() ?? 1, 1)

        return LiquidGlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(range == .today ? "今日模型明细" : "历史模型排行")
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Text("\(items.count) 个模型")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                ForEach(items.prefix(5)) { m in
                    VStack(alignment: .leading, spacing: 3.5) {
                        HStack(spacing: 6) {
                            Text(m.model).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            Text(m.tool)
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.cyan.opacity(0.18), in: Capsule())
                                .foregroundStyle(.blue)
                            Spacer()
                            Text(fmtTok(m.totalTokens))
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                            Text(String(format: "$%.2f", m.usd))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.1))
                                Capsule()
                                    .fill(LinearGradient(colors: [.mint, .cyan, .blue], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(6, geo.size.width * CGFloat(Double(m.totalTokens) / Double(maxTok))))
                            }
                        }
                        .frame(height: 4.5)
                        HStack {
                            Text("In \(fmtTok(m.input)) · Out \(fmtTok(m.output)) · Cache \(fmtTok(m.cacheRead))")
                            Spacer()
                            Text("\(m.events)次 · 省$\(String(format: "%.2f", m.cacheSavedUSD))")
                                .foregroundStyle(.green)
                        }
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var quotasCard: some View {
        let quotas = store.summary?.quotas ?? []
        return Group {
            if !quotas.isEmpty {
                LiquidGlassCard {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("配额与余额").font(.system(size: 11.5, weight: .semibold))
                        ForEach(quotas) { q in
                            if let bal = q.balanceCNY {
                                HStack {
                                    Text("\(q.provider.capitalized) 余额").font(.system(size: 11, weight: .medium))
                                    Spacer()
                                    if let st = q.spentTodayCNY {
                                        Text(String(format: "今日-¥%.2f", st))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(String(format: "¥%.2f", bal))
                                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                        .foregroundStyle(bal < 5 ? DS.Palette.danger : DS.Palette.success)
                                }
                            } else if q.fiveHourUsed != nil || q.weeklyUsed != nil {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(q.account.isEmpty ? q.provider.capitalized : q.account)
                                            .font(.system(size: 11))
                                            .lineLimit(1)
                                        Spacer()
                                        Text(String(format: "5h %.0f%% · 7d %.0f%%", q.fiveHourUsed ?? 0, q.weeklyUsed ?? 0))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                    ProgressView(value: min((q.fiveHourUsed ?? 0) / 100.0, 1.0))
                                        .tint((q.fiveHourUsed ?? 0) >= 80 ? DS.Palette.danger : DS.Palette.accent)
                                }
                            } else if let buckets = q.buckets, !buckets.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(q.account.isEmpty ? q.provider.capitalized : q.account)
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                    ForEach(buckets.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                                        HStack(spacing: 6) {
                                            Text(k).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.secondary)
                                            ProgressView(value: min(max(v / 100.0, 0), 1))
                                                .tint(v >= 80 ? DS.Palette.danger : DS.Palette.accent)
                                            Text(String(format: "%.0f%%", v)).font(.system(size: 9.5, design: .monospaced)).frame(width: 30, alignment: .trailing)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

}
