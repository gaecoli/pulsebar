import SwiftUI

// MARK: - Shared AI Formatting Helpers (Zero UI State)

enum AIViewHelpers {
    static func fmtTok(_ n: Int64) -> String {
        switch n {
        case 1_000_000_000...: return String(format: "%.2fB", Double(n) / 1e9)
        case 1_000_000...: return String(format: "%.2fM", Double(n) / 1e6)
        case 1_000...: return String(format: "%.1fK", Double(n) / 1e3)
        default: return "\(n)"
        }
    }

    static func prettyProviderName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "claude", "claude-code": return "Claude"
        case "codex": return "Codex"
        case "antigravity": return "Antigravity"
        case "copilot": return "Copilot"
        case "gemini", "gemini-cli": return "Gemini"
        case "cursor": return "Cursor"
        case "opencode", "opencode-go", "opencodego": return "OpenCode"
        case "deepseek": return "DeepSeek"
        case "kimi": return "Kimi"
        case "minimax": return "MiniMax"
        case "grok": return "Grok"
        case "windsurf": return "Windsurf"
        case "cline": return "Cline"
        case "roo", "roo-code": return "Roo Code"
        case "muse": return "Muse"
        case "devin": return "Devin"
        default: return raw.isEmpty ? "AI" : raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    static func providerColor(_ raw: String) -> Color {
        switch raw.lowercased() {
        case "claude", "claude-code": return DS.Palette.warning
        case "codex": return DS.Palette.success
        case "antigravity": return DS.Palette.accent
        case "copilot": return DS.Palette.indigo
        case "gemini", "gemini-cli": return DS.Palette.teal
        case "deepseek": return Color.cyan
        case "cursor": return DS.Palette.indigo
        default: return DS.Palette.accent
        }
    }

    static let quotaResetFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "M/d HH:mm"
        return df
    }()

    static let quotaResetTimeFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    static let quotaResetDateFmt: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "M/d"
        return df
    }()

    struct ResetDisplay {
        let short: String       // e.g. "14m后" / "1d17h后" / "即将重置"
        let clock: String       // e.g. "23:40" or "1/2"
        let full: String        // tooltip: "14m后重置 (12/31 23:40)"
        let remainingSec: Int
        let resetAtMs: Int64
    }

    static func fmtResetCompact(_ ms: Int64?) -> ResetDisplay? {
        guard let ms, ms > 0 else { return nil }
        let target = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let stamp = quotaResetFmt.string(from: target)
        let delta = Int(target.timeIntervalSinceNow)
        if delta <= 0 {
            return ResetDisplay(
                short: L("即将重置", "Resetting"),
                clock: "",
                full: L("配额即将刷新 (\(stamp))", "Quota refreshing soon (\(stamp))"),
                remainingSec: 0,
                resetAtMs: ms
            )
        }
        if delta < 60 {
            let hhmm = quotaResetTimeFmt.string(from: target)
            return ResetDisplay(
                short: L("<1m", "<1m"),
                clock: hhmm,
                full: L("不到 1 分钟后重置 (\(stamp))", "Resets in <1m (\(stamp))"),
                remainingSec: delta,
                resetAtMs: ms
            )
        }
        let d = delta / 86400
        let h = (delta % 86400) / 3600
        let m = (delta % 3600) / 60
        let rel = d > 0 ? "\(d)d\(h)h" : (h > 0 ? "\(h)h\(m)m" : "\(m)m")
        let clock = delta < 86400 ? quotaResetTimeFmt.string(from: target) : quotaResetDateFmt.string(from: target)
        return ResetDisplay(
            short: rel,
            clock: clock,
            full: L("\(rel)后重置 (\(stamp))", "Resets in \(rel) (\(stamp))"),
            remainingSec: delta,
            resetAtMs: ms
        )
    }

    static func shortAccountName(_ account: String, planType: String?) -> String {
        var base = account
        if let at = base.firstIndex(of: "@") {
            base = String(base[..<at])
        }
        if let plan = planType, !plan.isEmpty {
            if base.isEmpty { return plan }
            return "\(base) · \(plan)"
        }
        return base
    }

    static func fmtBucketLabel(_ raw: String) -> String {
        var s = raw
        let replacements: [(String, String)] = [
            ("Claude and GPT models", "Claude/GPT"),
            ("Gemini Models", "Gemini"),
            ("Five Hours", "5h"),
            ("Five Hour", "5h"),
            ("5 hours", "5h"),
            ("5 hour", "5h"),
            ("Weekly", "7d"),
            ("Week", "7d"),
            ("7 days", "7d"),
            (" models", ""),
            (" model", ""),
        ]
        for (pattern, target) in replacements {
            s = s.replacingOccurrences(of: pattern, with: target, options: .caseInsensitive)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// Zero-GeometryReader proportional capsule bar (eliminates layout thrashing during rapid vertical scrolling).
private struct ZeroGRBar: View {
    let fraction: Double
    let color: Color
    let height: CGFloat

    var body: some View {
        let clamped = min(max(fraction, 0), 1)
        ZStack(alignment: .leading) {
            Capsule().fill(DS.Palette.trackBg)
            if clamped > 0 {
                Capsule()
                    .fill(color)
                    .scaleEffect(x: max(0.03, CGFloat(clamped)), y: 1.0, anchor: .leading)
            }
        }
        .frame(height: height)
        .clipShape(Capsule())
    }
}

extension PopoverView {
    // MARK: - Tab 2: AI 算力

    var aiRangeBar: some View {
        HStack(spacing: 3) {
            ForEach(TokenRange.allCases, id: \.self) { r in
                Button {
                    range = r
                } label: {
                    Text(r.title)
                        .font(.system(size: 11, weight: range == r ? .semibold : .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4.5)
                        .background {
                            if range == r {
                                Capsule()
                                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.95))
                                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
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
        let stats = currentRangeStats
        return VStack(spacing: 10) {
            if !store.ledger.ledgerRecoveryBlocked,
               let status = store.ledgerWriteStatus, status.isBlocked {
                LiquidGlassCard(padding: 11) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(status.mainBlocked
                              ? L("账本写入受阻", "Ledger write blocked")
                              : L("账本备份受阻", "Ledger backup blocked"),
                              systemImage: "exclamationmark.triangle")
                            .font(DS.Typography.meta)
                            .foregroundStyle(DS.Palette.warning)
                        Text(store.ledger.writeStatusSnapshot().detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if store.ledger.ledgerRecoveryBlocked {
                LiquidGlassCard(padding: 11) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(L("账本恢复受阻", "Ledger recovery blocked"),
                              systemImage: "exclamationmark.triangle")
                            .font(DS.Typography.meta)
                            .foregroundStyle(DS.Palette.warning)
                        Text(store.ledger.ledgerRecoveryDetail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if store.live == nil || store.summary == nil {
                LiquidGlassCard(padding: 11) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L("正在加载用量", "Loading usage"))
                            .font(DS.Typography.meta)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                aiHeroCard(stats: stats)
                AIQuotasCard(summary: store.summary)

                if range == .d7 || range == .d30 {
                    AITrendChartCard(
                        range: range,
                        summary: store.summary,
                        rangeUSD: stats.usd
                    )
                }

                AIModelBreakdownCard(
                    range: range,
                    live: store.live,
                    summary: store.summary,
                    onCopyMarkdown: { store.copyAIUsageMarkdown() },
                    onExportCSV: { store.exportAIUsageCSV() }
                )
            }
        }
    }

    private func aiHeroCard(stats: RangeStats) -> some View {
        let balanceQuotas = (store.summary?.quotas ?? []).filter { $0.balanceCNY != nil }
        let ledger = store.ledger
        let timezoneUnknown = ledger.ledgerTimeZoneSource == .legacyUnknownFallback
            || ledger.ledgerTimeZoneSource == .recordedInvalid
        return LiquidGlassCard(padding: 11) {
            VStack(spacing: 8) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(L("\(range.title)用量", "\(range.title) Usage"))
                            .font(DS.Typography.meta)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 3) {
                            if timezoneUnknown {
                                Image(systemName: "exclamationmark.triangle")
                            }
                            Text(timezoneUnknown
                                 ? L("账本时区未知", "Ledger timezone unknown")
                                 : L("账本时区 \(ledger.ledgerTZIdentifier)", "Ledger timezone \(ledger.ledgerTZIdentifier)"))
                                .lineLimit(1)
                        }
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .help(ledger.ledgerTZDisplayDetail)
                        Text(fmtTok(stats.total))
                            .font(DS.Typography.heroMetric)
                            .tracking(-0.6)
                            .monospacedDigit()
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3.5) {
                        Text(String(format: "$%.2f", stats.usd))
                            .font(DS.Typography.kpiValue)
                            .tracking(-0.2)
                            .monospacedDigit()
                        let budget = MenuBarPreferences.shared.aiDailyBudgetUSD
                        HStack(spacing: 4) {
                            if range == .today, budget > 0 {
                                let over = AlertPolicy.isOverBudget(todayUSD: stats.usd, dailyBudgetUSD: budget)
                                let bColor = over ? DS.Palette.danger : DS.Palette.accent
                                Text(String(format: L("预算 $%.0f", "Budget $%.0f"), budget))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .monospacedDigit()
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2)
                                    .background(bColor.opacity(0.14), in: Capsule())
                                    .foregroundStyle(bColor)
                            }
                            Text(String(format: L("省 $%.2f", "Saved $%.2f"), stats.savedUSD))
                                .font(.system(size: 9.5, weight: .medium))
                                .monospacedDigit()
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DS.Palette.success.opacity(0.12), in: Capsule())
                                .foregroundStyle(DS.Palette.success)
                        }
                    }
                }
                HStack(spacing: 0) {
                    miniStat(label: "Input", value: fmtTok(stats.input), color: DS.Palette.accent)
                    Divider().frame(height: 18).opacity(0.2)
                    miniStat(label: "Output", value: fmtTok(stats.output), color: DS.Palette.indigo)
                    Divider().frame(height: 18).opacity(0.2)
                    miniStat(label: "Cache", value: fmtTok(stats.cacheRead), color: DS.Palette.teal)
                    Divider().frame(height: 18).opacity(0.2)
                    miniStat(label: L("命中率", "Cache Hit"), value: String(format: "%.1f%%", stats.hitPct), color: DS.Palette.success)
                }
                .padding(.vertical, 5.5)
                .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))

                if !balanceQuotas.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(balanceQuotas) { q in
                            let bal = q.balanceCNY ?? 0
                            HStack(spacing: 5) {
                                Circle().fill(bal < 5 ? DS.Palette.danger : DS.Palette.teal).frame(width: 5.5, height: 5.5)
                                Text(AIViewHelpers.prettyProviderName(q.provider))
                                    .font(.system(size: 10, weight: .semibold))
                                Text(String(format: "¥%.2f", bal))
                                    .font(.system(size: 10.5, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(bal < 5 ? DS.Palette.danger : .primary)
                                if let st = q.spentTodayCNY, st > 0 {
                                    Text(String(format: L("今日 -¥%.2f", "Today -¥%.2f"), st))
                                        .font(.system(size: 9))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }
}

// MARK: - Isolated AI Trend Chart Card (local hover/toggle @State -> zero root PopoverView re-renders on rapid horizontal scrub!)

private struct AITrendChartCard: View {
    let range: TokenRange
    let summary: SummarySnapshot?
    let rangeUSD: Double

    @State private var aiChartUSD: Bool = false
    @State private var hoveredDayDate: String?

    var body: some View {
        let days = (range == .d7 ? summary?.last7Days : summary?.last30Days) ?? []
        let hoveredDay = hoveredDayDate.flatMap { dt in days.first(where: { $0.shortDate == dt }) }
        let totalSum = max(1.0, days.reduce(0.0) { $0 + Double($1.total.total) })
        let metricVal: (DaySummary) -> Double = { d in
            aiChartUSD ? (rangeUSD * (Double(d.total.total) / totalSum)) : Double(d.total.total)
        }
        let fmtVal: (Double) -> String = { v in
            aiChartUSD ? String(format: "$%.2f", v) : AIViewHelpers.fmtTok(Int64(v))
        }
        let activeDays = days.filter { $0.total.total > 0 }
        let avgTok: Double = activeDays.isEmpty ? 0 : activeDays.reduce(0.0) { $0 + metricVal($1) } / Double(activeDays.count)
        let maxTot = max(aiChartUSD ? 0.01 : 1.0, days.map { metricVal($0) }.max() ?? 1.0)
        let yMax = maxTot * 1.16

        return LiquidGlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(range == .d7 ? L("近 7 天趋势", "7-Day Trend") : L("近 30 天趋势", "30-Day Trend"))
                        .font(DS.Typography.sectionTitle)
                    HStack(spacing: 2) {
                        Button {
                            aiChartUSD = false
                        } label: {
                            Text("Token")
                                .font(.system(size: 8.5, weight: !aiChartUSD ? .semibold : .regular))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(!aiChartUSD ? DS.Palette.accent.opacity(0.18) : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Button {
                            aiChartUSD = true
                        } label: {
                            Text("$")
                                .font(.system(size: 8.5, weight: aiChartUSD ? .semibold : .regular))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(aiChartUSD ? DS.Palette.accent.opacity(0.18) : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(1.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    Spacer()
                    if let hd = hoveredDay {
                        let hv = metricVal(hd)
                        let diffPct = avgTok > 0 ? ((hv - avgTok) / avgTok * 100.0) : 0
                        let diffStr = avgTok > 0 ? String(format: L(" · 较日均 %+.0f%%", " · %+.0f%% vs avg"), diffPct) : ""
                        Text("\(hd.shortDate) · \(fmtVal(hv))\(diffStr)")
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(DS.Palette.accent)
                    } else {
                        Text(L("\(activeDays.count) 天活跃", "\(activeDays.count) active days"))
                            .font(DS.Typography.meta)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 12) {
                    HStack(spacing: 4) {
                        Circle().fill(DS.Palette.accent).frame(width: 6.5, height: 6.5)
                        Text(aiChartUSD ? L("每日花费", "Daily Cost") : L("每日 Token", "Daily Tokens"))
                    }
                    HStack(spacing: 4) {
                        Capsule().fill(DS.Palette.warning).frame(width: 11, height: 2.2)
                        Text(L("趋势折线", "Trend"))
                    }
                    if avgTok > 0 {
                        HStack(spacing: 4) {
                            Rectangle()
                                .fill(Color.clear)
                                .frame(width: 11, height: 2)
                                .overlay(
                                    Path { p in
                                        p.move(to: CGPoint(x: 0, y: 1))
                                        p.addLine(to: CGPoint(x: 11, y: 1))
                                    }
                                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2]))
                                )
                            Text(L("日均 \(fmtVal(avgTok))", "Avg \(fmtVal(avgTok))"))
                        }
                    }
                    Spacer()
                }
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)

                if summary == nil && days.isEmpty {
                    CompactLoadingRow(message: L("正在加载趋势图表…", "Loading usage trend…"))
                        .frame(height: 116)
                } else {
                    HStack(alignment: .bottom, spacing: 6) {
                        VStack(alignment: .trailing) {
                            Text(fmtVal(maxTot))
                            Spacer()
                            Text(fmtVal(maxTot / 2.0))
                            Spacer()
                            Text("0")
                        }
                        .font(.system(size: 8.8, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 40, height: 116, alignment: .trailing)
                        .padding(.bottom, 16)

                        VStack(spacing: 4) {
                            GeometryReader { geo in
                                let w = max(geo.size.width, 1)
                                let h = max(geo.size.height, 1)
                                let n = max(days.count, 1)
                                let colW = w / CGFloat(n)
                                let barW: CGFloat = range == .d7 ? min(26, max(14, colW * 0.42)) : min(9, max(4, colW * 0.56))
                                let xCenter: (Int) -> CGFloat = { i in colW * (CGFloat(i) + 0.5) }
                                let yFor: (Double) -> CGFloat = { val in
                                    h - CGFloat(min(max(val / yMax, 0), 1)) * (h - 14) - 2
                                }
                                let avgY = yFor(avgTok)

                                ZStack(alignment: .topLeading) {
                                    ForEach([0.0, 0.5, 1.0], id: \.self) { frac in
                                        let gy = yFor(maxTot * frac)
                                        Path { p in
                                            p.move(to: CGPoint(x: 0, y: gy))
                                            p.addLine(to: CGPoint(x: w, y: gy))
                                        }
                                        .stroke(DS.Palette.hairline, lineWidth: 0.6)
                                    }

                                    if avgTok > 0 {
                                        Path { p in
                                            p.move(to: CGPoint(x: 0, y: avgY))
                                            p.addLine(to: CGPoint(x: w, y: avgY))
                                        }
                                        .stroke(Color.secondary.opacity(0.65), style: StrokeStyle(lineWidth: 1.1, dash: [4, 3]))
                                    }

                                    HStack(alignment: .bottom, spacing: 0) {
                                        ForEach(days) { d in
                                            let isHov = hoveredDay?.shortDate == d.shortDate
                                            let hasVal = d.total.total > 0
                                            let dv = metricVal(d)
                                            let barTopY = yFor(dv)
                                            let barH = hasVal ? max(4, h - barTopY) : 2.5
                                            ZStack(alignment: .bottom) {
                                                VStack(spacing: 2) {
                                                    if range == .d7 && hasVal {
                                                        Text(fmtVal(dv))
                                                            .font(.system(size: 8.8, weight: .medium))
                                                            .monospacedDigit()
                                                            .foregroundStyle(isHov ? DS.Palette.accent : .primary)
                                                            .lineLimit(1)
                                                            .fixedSize()
                                                    }
                                                    RoundedRectangle(cornerRadius: range == .d7 ? 5 : 2, style: .continuous)
                                                        .fill(
                                                            !hasVal
                                                            ? LinearGradient(colors: [Color.primary.opacity(0.08), Color.primary.opacity(0.08)], startPoint: .bottom, endPoint: .top)
                                                            : (isHov
                                                               ? LinearGradient(colors: [DS.Palette.indigo, DS.Palette.accent], startPoint: .bottom, endPoint: .top)
                                                               : LinearGradient(colors: [DS.Palette.accentSoft.opacity(0.88), DS.Palette.accent], startPoint: .bottom, endPoint: .top))
                                                        )
                                                        .frame(width: barW, height: barH)
                                                }
                                            }
                                            .opacity(hoveredDay == nil || isHov ? 1.0 : 0.45)
                                            .frame(width: colW, height: h, alignment: .bottom)
                                            .contentShape(Rectangle())
                                            .onHover { inside in
                                                let next = inside ? d.shortDate : (hoveredDayDate == d.shortDate ? nil : hoveredDayDate)
                                                if hoveredDayDate != next { hoveredDayDate = next }
                                            }
                                        }
                                    }

                                    let trendPts: [CGPoint] = days.enumerated().compactMap { idx, d in
                                        guard d.total.total > 0 else { return nil }
                                        return CGPoint(x: xCenter(idx), y: yFor(metricVal(d)))
                                    }
                                    if trendPts.count >= 2 {
                                        Path { p in
                                            p.move(to: trendPts[0])
                                            for pt in trendPts.dropFirst() {
                                                p.addLine(to: pt)
                                            }
                                        }
                                        .stroke(DS.Palette.warning, style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
                                        .allowsHitTesting(false)
                                    }
                                    ForEach(Array(trendPts.enumerated()), id: \.offset) { _, pt in
                                        Circle()
                                            .fill(DS.Palette.warning)
                                            .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                                            .frame(width: range == .d7 ? 7 : 4.5, height: range == .d7 ? 7 : 4.5)
                                            .position(pt)
                                            .allowsHitTesting(false)
                                    }
                                }
                            }
                            .frame(height: 116)

                            if !days.isEmpty {
                                if range == .d7 {
                                    HStack(spacing: 0) {
                                        ForEach(days) { d in
                                            Text(d.shortDate.replacingOccurrences(of: "-", with: "/"))
                                                .font(.system(size: 8.8, weight: .regular))
                                                .monospacedDigit()
                                                .foregroundStyle(hoveredDay?.shortDate == d.shortDate ? DS.Palette.accent : .secondary)
                                                .frame(maxWidth: .infinity)
                                        }
                                    }
                                } else {
                                    HStack {
                                        Text((days.first?.shortDate ?? "").replacingOccurrences(of: "-", with: "/"))
                                        Spacer()
                                        if days.count > 2 {
                                            Text(days[days.count / 2].shortDate.replacingOccurrences(of: "-", with: "/"))
                                            Spacer()
                                        }
                                        Text((days.last?.shortDate ?? "").replacingOccurrences(of: "-", with: "/"))
                                    }
                                    .font(.system(size: 8.8, weight: .regular))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Isolated 2-Column Quotas Card

private struct AIQuotasCard: View {
    let summary: SummarySnapshot?
    @State private var quotaShowRemaining: Bool = true

    private struct QuotaWindowMetric: Identifiable {
        let id: String
        let windowLabel: String
        let reset: AIViewHelpers.ResetDisplay?
        let usedPct: Double
    }

    private struct QuotaAccountCard: Identifiable {
        let id: String
        let provider: String
        let displayProvider: String
        let shortAccount: String
        let fullAccount: String
        let isActive: Bool
        let windows: [QuotaWindowMetric]
        let peakUsedPct: Double
    }

    var body: some View {
        let quotas = summary?.quotas ?? []
        var accountCards: [QuotaAccountCard] = []
        var idleQuotas: [QuotaInfo] = []

        for q in quotas {
            if q.balanceCNY != nil { continue }
            let isActive = q.status.hasPrefix("active:")
            let baseAcct = q.account.isEmpty ? "" : q.account
            let shortAcct = AIViewHelpers.shortAccountName(baseAcct, planType: q.planType)
            let fullAcct = [q.account, q.planType].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")

            var wins: [QuotaWindowMetric] = []
            if let buckets = q.buckets, !buckets.isEmpty {
                for (k, v) in buckets.sorted(by: { $0.key < $1.key }) {
                    let is5h = k.lowercased().contains("five hour") || k.lowercased().contains("5h")
                    let exactMs = q.bucketResets?[k] ?? (is5h ? q.fiveHourReset : q.weeklyReset)
                    let r = AIViewHelpers.fmtResetCompact(exactMs)
                    wins.append(QuotaWindowMetric(
                        id: "\(q.id)-\(k)",
                        windowLabel: AIViewHelpers.fmtBucketLabel(k),
                        reset: r,
                        usedPct: v
                    ))
                }
            } else {
                if let fh = q.fiveHourUsed {
                    let r = AIViewHelpers.fmtResetCompact(q.fiveHourReset)
                    wins.append(QuotaWindowMetric(id: "\(q.id)-5h", windowLabel: "5h", reset: r, usedPct: fh))
                }
                if let wk = q.weeklyUsed {
                    let r = AIViewHelpers.fmtResetCompact(q.weeklyReset)
                    wins.append(QuotaWindowMetric(id: "\(q.id)-7d", windowLabel: "7d", reset: r, usedPct: wk))
                }
            }

            if wins.isEmpty {
                idleQuotas.append(q)
            } else {
                let peak = wins.map(\.usedPct).max() ?? 0
                accountCards.append(QuotaAccountCard(
                    id: q.id,
                    provider: q.provider,
                    displayProvider: AIViewHelpers.prettyProviderName(q.provider),
                    shortAccount: shortAcct,
                    fullAccount: fullAcct.isEmpty ? AIViewHelpers.prettyProviderName(q.provider) : fullAcct,
                    isActive: isActive,
                    windows: wins,
                    peakUsedPct: peak
                ))
            }
        }

        accountCards.sort { a, b in
            let aHigh = a.peakUsedPct >= 80
            let bHigh = b.peakUsedPct >= 80
            if aHigh != bHigh { return aHigh }
            if a.isActive != b.isActive { return a.isActive }
            if abs(a.peakUsedPct - b.peakUsedPct) >= 1 { return a.peakUsedPct > b.peakUsedPct }
            return a.displayProvider < b.displayProvider
        }

        let criticalCount = accountCards.filter { $0.peakUsedPct >= 85 }.count
        let elevatedCount = accountCards.filter { $0.peakUsedPct >= 65 && $0.peakUsedPct < 85 }.count
        // Soonest upcoming reset across all active/used windows for instant glanceability in the header
        let soonestReset: (provider: String, window: String, reset: AIViewHelpers.ResetDisplay)? = {
            var best: (provider: String, window: String, reset: AIViewHelpers.ResetDisplay)?
            for card in accountCards {
                for w in card.windows {
                    guard let r = w.reset, w.usedPct > 0 else { continue }
                    if best == nil || r.resetAtMs < best!.reset.resetAtMs {
                        best = (card.displayProvider, w.windowLabel, r)
                    }
                }
            }
            return best
        }()
        let leftCards = accountCards.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? $0.element : nil }
        let rightCards = accountCards.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? nil : $0.element }

        return Group {
            if summary == nil {
                LiquidGlassCard(padding: 11) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("配额水位", "Quotas"))
                            .font(DS.Typography.sectionTitle)
                        CompactLoadingRow(message: L("正在读取 AI 配额状态…", "Loading AI quotas…"))
                    }
                }
            } else if !accountCards.isEmpty || !idleQuotas.isEmpty {
                LiquidGlassCard(padding: 11) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text(L("配额水位", "Quotas"))
                                .font(DS.Typography.sectionTitle)
                            if criticalCount > 0 {
                                Text(L("\(criticalCount) 项告急", "\(criticalCount) Critical"))
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(DS.Palette.danger)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.danger.opacity(0.13), in: Capsule())
                            } else if elevatedCount > 0 {
                                Text(L("\(elevatedCount) 项偏高", "\(elevatedCount) Elevated"))
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(DS.Palette.warning)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.warning.opacity(0.14), in: Capsule())
                            } else if !accountCards.isEmpty {
                                Text(L("充裕", "Healthy"))
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(DS.Palette.success)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.success.opacity(0.12), in: Capsule())
                            }
                            if let sr = soonestReset {
                                let clockPart = sr.reset.clock.isEmpty ? "" : " (\(sr.reset.clock))"
                                HStack(spacing: 3.5) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.system(size: 8.5, weight: .semibold))
                                    Text(sr.reset.remainingSec <= 0
                                         ? L("下次重置：即将刷新", "Next reset: soon")
                                         : L("下次重置 \(sr.reset.short)\(clockPart)", "Reset in \(sr.reset.short)\(clockPart)"))
                                        .font(.system(size: 9, weight: .medium))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                }
                                .foregroundStyle(DS.Palette.accent)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 1.5)
                                .background(DS.Palette.accent.opacity(0.10), in: Capsule())
                                .help("\(sr.provider) · \(sr.window) · \(sr.reset.full)")
                            }
                            Spacer()
                            if !accountCards.isEmpty {
                                HStack(spacing: 2) {
                                    Button {
                                        quotaShowRemaining = true
                                    } label: {
                                        Text(L("剩%", "Left"))
                                            .font(.system(size: 8.5, weight: quotaShowRemaining ? .semibold : .regular))
                                            .padding(.horizontal, 5.5)
                                            .padding(.vertical, 1.5)
                                            .background(quotaShowRemaining ? DS.Palette.accent.opacity(0.18) : Color.clear, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    Button {
                                        quotaShowRemaining = false
                                    } label: {
                                        Text(L("用%", "Used"))
                                            .font(.system(size: 8.5, weight: !quotaShowRemaining ? .semibold : .regular))
                                            .padding(.horizontal, 5.5)
                                            .padding(.vertical, 1.5)
                                            .background(!quotaShowRemaining ? DS.Palette.accent.opacity(0.18) : Color.clear, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(1.5)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            Text(L("\(accountCards.count + idleQuotas.count) 账号", "\(accountCards.count + idleQuotas.count)"))
                                .font(DS.Typography.meta)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        if !accountCards.isEmpty {
                            HStack(alignment: .top, spacing: 7) {
                                VStack(spacing: 7) {
                                    ForEach(leftCards) { card in
                                        quotaTile(card)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .top)
                                VStack(spacing: 7) {
                                    ForEach(rightCards) { card in
                                        quotaTile(card)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .top)
                            }
                        }

                        if !idleQuotas.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 5) {
                                    Text(L("已登录", "Signed in"))
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    ForEach(idleQuotas) { q in
                                        let acct = AIViewHelpers.shortAccountName(q.account, planType: q.planType)
                                        let label = acct.isEmpty ? AIViewHelpers.prettyProviderName(q.provider) : "\(AIViewHelpers.prettyProviderName(q.provider)) · \(acct)"
                                        Text(label)
                                            .font(.system(size: 9))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6.5)
                                            .padding(.vertical, 2)
                                            .background(DS.Palette.surfaceSubtle, in: Capsule())
                                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                                            .help(q.account.isEmpty ? q.provider : q.account)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func quotaTile(_ card: QuotaAccountCard) -> some View {
        let isCritical = card.peakUsedPct >= 85
        let borderCol: Color = isCritical
            ? DS.Palette.danger.opacity(0.45)
            : (card.isActive ? DS.Palette.accent.opacity(0.28) : DS.Palette.hairline)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4.5) {
                Circle()
                    .fill(AIViewHelpers.providerColor(card.provider))
                    .frame(width: 6, height: 6)
                Text(card.displayProvider)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                if card.isActive {
                    Text(L("当前", "Now"))
                        .font(.system(size: 7.8, weight: .semibold))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 0.5)
                        .background(DS.Palette.accent.opacity(0.14), in: Capsule())
                        .foregroundStyle(DS.Palette.accent)
                }
                Spacer(minLength: 2)
                if !card.shortAccount.isEmpty {
                    Text(card.shortAccount)
                        .font(.system(size: 8.8))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .help(card.fullAccount)

            VStack(spacing: 5) {
                ForEach(card.windows) { w in
                    let clampedUsed = min(max(w.usedPct, 0), 100)
                    let remainPct = max(0, 100 - clampedUsed)
                    let col: Color = clampedUsed >= 85 ? DS.Palette.danger : (clampedUsed >= 60 ? DS.Palette.warning : DS.Palette.success)
                    let barFrac = quotaShowRemaining ? (remainPct / 100.0) : (clampedUsed / 100.0)
                    let valLabel = quotaShowRemaining
                        ? String(format: L("剩 %.0f%%", "%.0f%% left"), remainPct)
                        : String(format: L("用 %.0f%%", "%.0f%% used"), clampedUsed)
                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 4) {
                            Text(w.windowLabel)
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.88))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let r = w.reset {
                                let resetText: String = {
                                    if r.remainingSec <= 0 { return r.short }
                                    return r.clock.isEmpty
                                        ? L("重置 \(r.short)", "Reset \(r.short)")
                                        : L("\(r.short)重置 · \(r.clock)", "Reset \(r.short) · \(r.clock)")
                                }()
                                HStack(spacing: 2.5) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.system(size: 7.8, weight: .medium))
                                    Text(resetText)
                                        .font(.system(size: 8.6, weight: .medium))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                }
                                .foregroundStyle(.secondary)
                                .fixedSize()
                            }
                            Text(valLabel)
                                .font(.system(size: 9.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(col)
                                .fixedSize()
                        }
                        ZeroGRBar(fraction: barFrac, color: col, height: 5)
                    }
                    .help(w.reset?.full ?? w.windowLabel)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(isCritical ? DS.Palette.danger.opacity(0.05) : DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(borderCol, lineWidth: isCritical ? 0.9 : 0.5))
    }
}

// MARK: - Isolated Model Breakdown Card (zero per-row GeometryReader, local expand @State)

private struct AIModelBreakdownCard: View {
    let range: TokenRange
    let live: LiveSnapshot?
    let summary: SummarySnapshot?
    let onCopyMarkdown: () -> Void
    let onExportCSV: () -> Void

    @State private var showAllModels: Bool = false

    var body: some View {
        let rawItems: [ModelUsageItem] = range == .today
            ? (live?.todayByModel ?? summary?.todayByModel ?? [])
            : (summary?.allByModel ?? [])
        let items = rawItems.sorted { $0.totalTokens > $1.totalTokens }
        let visibleItems = showAllModels ? items : Array(items.prefix(5))
        let maxTok = max(items.first?.totalTokens ?? 1, 1)
        let totalTokensAll = max(Double(items.reduce(Int64(0)) { $0 + $1.totalTokens }), 1.0)

        var toolMap: [String: (tokens: Int64, usd: Double)] = [:]
        for m in items {
            let key = AIViewHelpers.prettyProviderName(m.tool)
            var cur = toolMap[key] ?? (0, 0)
            cur.tokens += m.totalTokens
            cur.usd += m.usd
            toolMap[key] = cur
        }
        let toolShares = toolMap.map { (tool: $0.key, tokens: $0.value.tokens, usd: $0.value.usd) }
            .sorted { $0.tokens > $1.tokens }
        let toolPalette: [Color] = [DS.Palette.accent, DS.Palette.success, DS.Palette.indigo, DS.Palette.warning, DS.Palette.teal]

        return LiquidGlassCard(padding: 11) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(range == .today ? L("模型排行", "Top Models Today") : L("模型排行", "Top Models"))
                        .font(DS.Typography.sectionTitle)
                    if !items.isEmpty {
                        Text(L("共 \(items.count) 个", "\(items.count) total"))
                            .font(.system(size: 9.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: onCopyMarkdown) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L("复制 AI 用量 Markdown", "Copy AI usage Markdown"))
                    Button(action: onExportCSV) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L("导出 AI 用量 CSV", "Export AI usage CSV"))
                }

                if summary == nil && items.isEmpty {
                    CompactLoadingRow(message: L("正在加载模型用量明细…", "Loading model usage…"))
                } else if items.isEmpty {
                    Text(L("暂无用量记录", "No usage recorded yet"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    if toolShares.count >= 2 {
                        let topTools = Array(toolShares.prefix(4))
                        let sumTop = topTools.reduce(0.0) { $0 + Double($1.tokens) }
                        let rem = max(0.0, totalTokensAll - sumTop)
                        let hasRem = rem / totalTokensAll > 0.01
                        let weights = topTools.map { Double($0.tokens) / totalTokensAll } + (hasRem ? [rem / totalTokensAll] : [])
                        let wSum = max(weights.reduce(0, +), 0.0001)

                        VStack(alignment: .leading, spacing: 4.5) {
                            Canvas { ctx, size in
                                var x: CGFloat = 0
                                for (idx, w) in weights.enumerated() {
                                    let segW = max(3, size.width * CGFloat(w / wSum))
                                    let col: Color = idx < topTools.count
                                        ? toolPalette[idx % toolPalette.count]
                                        : Color.secondary.opacity(0.35)
                                    ctx.fill(Path(CGRect(x: x, y: 0, width: segW, height: size.height)), with: .color(col))
                                    x += segW
                                }
                            }
                            .frame(height: 5.5)
                            .clipShape(Capsule())

                            HStack(spacing: 8) {
                                ForEach(Array(topTools.enumerated()), id: \.element.tool) { idx, t in
                                    let col = toolPalette[idx % toolPalette.count]
                                    let pct = Int(round(Double(t.tokens) / totalTokensAll * 100))
                                    HStack(spacing: 3.5) {
                                        Circle().fill(col).frame(width: 5.5, height: 5.5)
                                        Text("\(t.tool) \(pct)%")
                                            .font(.system(size: 9.2, weight: .medium))
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                        }
                        .padding(.bottom, 2)
                    }

                    VStack(spacing: 6) {
                        ForEach(visibleItems) { m in
                            let col = AIViewHelpers.providerColor(m.tool)
                            let ratio = min(1.0, max(0.03, Double(m.totalTokens) / Double(maxTok)))
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 5) {
                                    Circle().fill(col).frame(width: 5.5, height: 5.5)
                                    Text(m.model)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.primary.opacity(0.92))
                                        .lineLimit(1)
                                    Text(AIViewHelpers.prettyProviderName(m.tool))
                                        .font(.system(size: 8.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(DS.Palette.surfaceSubtle, in: Capsule())
                                    Spacer(minLength: 4)
                                    Text(AIViewHelpers.fmtTok(m.totalTokens))
                                        .font(.system(size: 10, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.primary)
                                    Text(String(format: "$%.2f", m.usd))
                                        .font(.system(size: 9.8, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                HStack(spacing: 8) {
                                    ZeroGRBar(fraction: ratio, color: col.opacity(0.85), height: 4.5)
                                    Text(m.cacheSavedUSD >= 0.01
                                         ? String(format: L("省$%.2f", "-$%.2f"), m.cacheSavedUSD)
                                         : L("\(m.events)次", "\(m.events)×"))
                                        .font(.system(size: 8.8))
                                        .monospacedDigit()
                                        .foregroundStyle(m.cacheSavedUSD >= 0.01 ? DS.Palette.success : .secondary)
                                        .frame(width: 48, alignment: .trailing)
                                }
                            }
                            .help("In \(AIViewHelpers.fmtTok(m.input)) · Out \(AIViewHelpers.fmtTok(m.output)) · Cache \(AIViewHelpers.fmtTok(m.cacheRead)) · \(m.events)× · Saved $\(String(format: "%.2f", m.cacheSavedUSD))")
                        }
                    }

                    if items.count > 5 {
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) { showAllModels.toggle() }
                        } label: {
                            HStack(spacing: 4) {
                                Text(showAllModels ? L("收起模型排行", "Show Top 5") : L("展开全部 \(items.count) 个模型", "Show all \(items.count) models"))
                                Image(systemName: showAllModels ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(DS.Palette.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
