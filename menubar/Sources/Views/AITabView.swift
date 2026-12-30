import SwiftUI

extension PopoverView {
    // MARK: - Tab 2: AI 算力

    var aiRangeBar: some View {
        HStack(spacing: 3) {
            ForEach(TokenRange.allCases, id: \.self) { r in
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { range = r }
                } label: {
                    Text(r.rawValue)
                        .font(.system(size: 11, weight: range == r ? .semibold : .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .background {
                            if range == r {
                                Capsule()
                                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.9))
                                    .shadow(color: Color.black.opacity(0.06), radius: 2, x: 0, y: 1)
                            }
                        }
                        .foregroundStyle(range == r ? .primary : .secondary)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(DS.Palette.surfaceSubtle, in: Capsule())
        .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
    }

    var aiTab: some View {
        VStack(spacing: 10) {
            aiHeroCard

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
                        Text("\(range.rawValue)用量")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(fmtTok(stats.total))
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(String(format: "$%.2f", stats.usd))
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        Text(String(format: "省 $%.2f", stats.savedUSD))
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(DS.Palette.success.opacity(0.12), in: Capsule())
                            .foregroundStyle(DS.Palette.success)
                    }
                }
                HStack(spacing: 0) {
                    miniStat(label: "Input", value: fmtTok(stats.input), color: DS.Palette.accent)
                    Divider().frame(height: 20).opacity(0.2)
                    miniStat(label: "Output", value: fmtTok(stats.output), color: DS.Palette.indigo)
                    Divider().frame(height: 20).opacity(0.2)
                    miniStat(label: "Cache", value: fmtTok(stats.cacheRead), color: DS.Palette.teal)
                    Divider().frame(height: 20).opacity(0.2)
                    miniStat(label: "命中率", value: String(format: "%.1f%%", stats.hitPct), color: DS.Palette.success)
                }
                .padding(.vertical, 7)
                .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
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
                            .foregroundStyle(DS.Palette.accent)
                    } else {
                        Text(range == .d7 ? "7 天走势" : "30 天走势")
                            .font(.system(size: 11.5, weight: .semibold))
                        Spacer()
                        Text("\(days.filter { $0.total.total > 0 }.count) 天活跃")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                // Pure SwiftUI bar chart (zero Charts.framework overhead)
                let maxTot = max(1.0, days.map { Double($0.total.total) }.max() ?? 1.0)
                VStack(spacing: 4) {
                    GeometryReader { geo in
                        let barH = max(geo.size.height, 1)
                        HStack(alignment: .bottom, spacing: range == .d7 ? 8 : 3) {
                            ForEach(days) { d in
                                let isHov = hoveredDay?.shortDate == d.shortDate
                                let hasVal = d.total.total > 0
                                let frac = CGFloat(Double(d.total.total) / maxTot)
                                ZStack(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: range == .d7 ? 5 : 2.5, style: .continuous)
                                        .fill(
                                            !hasVal
                                            ? LinearGradient(colors: [Color.primary.opacity(0.08), Color.primary.opacity(0.08)], startPoint: .bottom, endPoint: .top)
                                            : (isHov
                                               ? LinearGradient(colors: [DS.Palette.indigo, DS.Palette.accent], startPoint: .bottom, endPoint: .top)
                                               : LinearGradient(colors: [DS.Palette.accentSoft.opacity(0.85), DS.Palette.accent], startPoint: .bottom, endPoint: .top))
                                        )
                                        .opacity(hoveredDay == nil || isHov ? 1.0 : 0.42)
                                        .frame(width: range == .d7 ? 20 : 8, height: hasVal ? max(4, frac * barH) : 2.5)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    hoveredDayDate = inside ? d.shortDate : (hoveredDayDate == d.shortDate ? nil : hoveredDayDate)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                    .frame(height: 96)

                    if !days.isEmpty {
                        HStack {
                            Text(days.first?.shortDate ?? "")
                            Spacer()
                            if days.count > 2 {
                                Text(days[days.count / 2].shortDate)
                                Spacer()
                            }
                            Text(days.last?.shortDate ?? "")
                        }
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                }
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
                    Text(range == .today ? "模型明细" : "模型排行")
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Text("\(items.count) 个")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                ForEach(items) { m in
                    VStack(alignment: .leading, spacing: 3.5) {
                        HStack(spacing: 6) {
                            Text(m.model).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                            Text(m.tool)
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(DS.Palette.accent.opacity(0.10), in: Capsule())
                                .foregroundStyle(DS.Palette.accent)
                            Spacer()
                            Text(fmtTok(m.totalTokens))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            Text(String(format: "$%.2f", m.usd))
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(DS.Palette.surfaceSubtle)
                                Capsule()
                                    .fill(LinearGradient(colors: [DS.Palette.accentSoft, DS.Palette.accent], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(6, geo.size.width * CGFloat(Double(m.totalTokens) / Double(maxTok))))
                            }
                        }
                        .frame(height: 4.5)
                        HStack {
                            Text("In \(fmtTok(m.input)) · Out \(fmtTok(m.output)) · Cache \(fmtTok(m.cacheRead))")
                            Spacer()
                            Text("\(m.events)次 · 省$\(String(format: "%.2f", m.cacheSavedUSD))")
                                .foregroundStyle(DS.Palette.success)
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
                        HStack {
                            Text("已登录账号与配额").font(.system(size: 11.5, weight: .semibold))
                            Spacer()
                            Text("\(quotas.count) 个")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(quotas) { q in
                            let isActive = q.status.hasPrefix("active:")
                            let displayName = q.account.isEmpty ? q.provider.capitalized : q.account
                            VStack(alignment: .leading, spacing: 3.5) {
                                HStack(spacing: 5) {
                                    Text(q.provider.capitalized)
                                        .font(.system(size: 8.8, weight: .semibold))
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(DS.Palette.accent.opacity(0.10), in: Capsule())
                                        .foregroundStyle(DS.Palette.accent)
                                    Text(displayName)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .lineLimit(1)
                                    if isActive {
                                        Text("使用中")
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(DS.Palette.success.opacity(0.12), in: Capsule())
                                            .foregroundStyle(DS.Palette.success)
                                    }
                                    Spacer(minLength: 4)
                                    if let bal = q.balanceCNY {
                                        if let st = q.spentTodayCNY {
                                            Text(String(format: "今日-¥%.2f", st))
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(String(format: "¥%.2f", bal))
                                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(bal < 5 ? DS.Palette.danger : DS.Palette.success)
                                    } else if q.fiveHourUsed != nil || q.weeklyUsed != nil {
                                        Text(String(format: "5h %.0f%% · 7d %.0f%%", q.fiveHourUsed ?? 0, q.weeklyUsed ?? 0))
                                            .font(.system(size: 9.8, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    } else if (q.buckets ?? [:]).isEmpty {
                                        Text("已登录 · 待刷新")
                                            .font(.system(size: 9.2))
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                if let fh = q.fiveHourUsed {
                                    ProgressView(value: min(max(fh / 100.0, 0), 1.0))
                                        .tint(fh >= 80 ? DS.Palette.danger : DS.Palette.accent)
                                }

                                if let buckets = q.buckets, !buckets.isEmpty {
                                    ForEach(buckets.sorted(by: { $0.key < $1.key }), id: \.key) { k, v in
                                        HStack(spacing: 6) {
                                            Text(k)
                                                .font(.system(size: 9, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            ProgressView(value: min(max(v / 100.0, 0), 1))
                                                .tint(v >= 80 ? DS.Palette.danger : DS.Palette.accent)
                                                .frame(width: 68)
                                            Text(String(format: "%.0f%%", v))
                                                .font(.system(size: 9, design: .monospaced))
                                                .frame(width: 28, alignment: .trailing)
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
        }
    }

}
