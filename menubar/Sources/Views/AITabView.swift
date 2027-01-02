import SwiftUI

enum AIBreakdownMode: String, CaseIterable, Identifiable {
    case models
    case projects

    var id: String { rawValue }
}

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
        case "claude", "claude-code": return Color(red: 0.85, green: 0.47, blue: 0.34) // Anthropic warm terracotta
        case "codex", "openai": return Color(nsColor: NSColor(name: nil) { app in
            let dark = app.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]) == .darkAqua
                || app.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]) == .vibrantDark
            return dark ? NSColor(calibratedWhite: 0.88, alpha: 1.0) : NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.20, alpha: 1.0)
        })
        case "antigravity": return DS.Palette.accent
        case "copilot": return DS.Palette.indigo
        case "gemini", "gemini-cli": return DS.Palette.accentSoft
        case "deepseek": return DS.Palette.sky
        case "cursor": return DS.Palette.plum
        case "windsurf": return DS.Palette.teal
        case "opencode": return DS.Palette.teal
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
                    .fill(
                        LinearGradient(
                            colors: [color.opacity(0.84), color],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .scaleEffect(x: max(0.03, CGFloat(clamped)), y: 1.0, anchor: .leading)
            }
        }
        .frame(height: height)
        .clipShape(Capsule())
    }
}

// MARK: - Official Bundled AI Brand Icons (40+ Built-in Light/Dark 64px PNGs + Local App Fallback + Monogram)

@MainActor
private enum AIProviderIconCache {
    private static var cache: [String: NSImage] = [:]
    private static var missing: Set<String> = []

    // Maps any provider name, CLI alias, or model prefix to its bundled official icon key.
    static func canonicalKey(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.contains("antigravity") { return "antigravity" }
        if s.contains("claude") || s.contains("anthropic") { return "claude" }
        if s.contains("copilot") { return "copilot" }
        if s.contains("codex") || s.contains("openai") || s.hasPrefix("gpt") || s.hasPrefix("o1") || s.hasPrefix("o3") || s.hasPrefix("o4") { return "openai" }
        if s.contains("gemini") { return "gemini" }
        if s.contains("deepseek") { return "deepseek" }
        if s.contains("cursor") { return "cursor" }
        if s.contains("windsurf") || s.contains("codeium") { return "windsurf" }
        if s.contains("cline") || s.contains("roo") { return "cline" }
        if s.contains("opencode") { return "opencode" }
        if s.contains("kiro") { return "kiro" }
        if s.contains("trae") { return "trae" }
        if s.contains("qwen") || s.contains("tongyi") { return "qwen" }
        if s.contains("kimi") { return "kimi" }
        if s.contains("moonshot") { return "moonshot" }
        if s.contains("zhipu") || s.contains("glm") { return "zhipu" }
        if s.contains("minimax") || s.contains("abab") { return "minimax" }
        if s.contains("doubao") || s.contains("ark") { return "doubao" }
        if s.contains("grok") { return "grok" }
        if s == "xai" { return "xai" }
        if s.contains("llama") || s.contains("meta") { return "meta" }
        if s.contains("mistral") || s.contains("mixtral") || s.contains("codestral") { return "mistral" }
        if s.contains("perplexity") || s.contains("sonar") { return "perplexity" }
        if s.contains("cohere") || s.contains("command-") { return "cohere" }
        if s.contains("ollama") { return "ollama" }
        if s.contains("openrouter") { return "openrouter" }
        if s.contains("lmstudio") || s.contains("lm-studio") { return "lmstudio" }
        if s.contains("groq") { return "groq" }
        if s.contains("together") { return "together" }
        if s.contains("fireworks") { return "fireworks" }
        if s.contains("silicon") { return "siliconcloud" }
        if s.contains("bedrock") { return "bedrock" }
        if s.contains("vertex") { return "vertexai" }
        if s.contains("azure") { return "azure" }
        if s.contains("hugging") { return "huggingface" }
        if s == "v0" { return "v0" }
        if s.contains("replit") { return "replit" }
        if s.contains("poe") { return "poe" }
        if s.contains("stepfun") || s.hasPrefix("step-") { return "stepfun" }
        if s.contains("baichuan") { return "baichuan" }
        if s == "yi" || s.hasPrefix("yi-") { return "yi" }
        return s
    }

    static func image(for provider: String, dark: Bool) -> NSImage? {
        let key = canonicalKey(provider)
        let theme = dark ? "dark" : "light"
        let cacheKey = "\(theme)/\(key)"
        if let hit = cache[cacheKey] { return hit }
        if missing.contains(cacheKey) { return nil }

        // Layer 1: Built-in official brand PNG (light/dark matched)
        if let resURL = Bundle.main.resourceURL {
            let fileURL = resURL.appendingPathComponent("providers/\(theme)/\(key).png")
            if let img = NSImage(contentsOf: fileURL) {
                cache[cacheKey] = img
                return img
            }
            let altTheme = dark ? "light" : "dark"
            let altURL = resURL.appendingPathComponent("providers/\(altTheme)/\(key).png")
            if let img = NSImage(contentsOf: altURL) {
                cache[cacheKey] = img
                return img
            }
        }

        // Layer 2: Automatic fallback to installed local macOS desktop app icon (e.g., Muse.app, Zed.app, future tools)
        let display = AIViewHelpers.prettyProviderName(provider)
        let home = NSHomeDirectory()
        for candidate in ["/Applications/\(display).app", "\(home)/Applications/\(display).app"] {
            if FileManager.default.fileExists(atPath: candidate) {
                let appIcon = AppIconCache.icon(forPath: candidate)
                cache[cacheKey] = appIcon
                return appIcon
            }
        }

        missing.insert(cacheKey)
        return nil
    }
}

private struct AIProviderBadge: View {
    let provider: String
    var size: CGFloat = 18
    var showContainer: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    private var tint: Color { AIViewHelpers.providerColor(provider) }

    var body: some View {
        let img = AIProviderIconCache.image(for: provider, dark: colorScheme == .dark)
        let glyphSize = showContainer ? size * 0.68 : size
        if showContainer {
            ZStack {
                RoundedRectangle(cornerRadius: max(5, size * 0.28), style: .continuous)
                    .fill(DS.Palette.cardFill.opacity(0.95))
                    .overlay(
                        RoundedRectangle(cornerRadius: max(5, size * 0.28), style: .continuous)
                            .strokeBorder(DS.Palette.hairline, lineWidth: 0.6)
                    )
                iconContent(img: img, glyphSize: glyphSize)
            }
            .frame(width: size, height: size)
        } else {
            iconContent(img: img, glyphSize: glyphSize)
                .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private func iconContent(img: NSImage?, glyphSize: CGFloat) -> some View {
        if let img {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: glyphSize, height: glyphSize)
        } else {
            // Layer 3: Crisp typographic monogram fallback for any future unknown provider
            let label = String(AIViewHelpers.prettyProviderName(provider).prefix(1)).uppercased()
            Text(label.isEmpty ? "A" : label)
                .font(.system(size: max(8, glyphSize * 0.78), weight: .bold, design: .rounded))
                .foregroundStyle(tint)
        }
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
                        Text(status.detail)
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
                        summary: store.summary
                    )
                }

                AIModelBreakdownCard(
                    store: store,
                    range: range,
                    mode: $aiBreakdownMode,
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
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(String(format: "$%.2f", stats.usd))
                            .font(DS.Typography.kpiValue)
                            .tracking(-0.2)
                            .monospacedDigit()
                        let budget = MenuBarPreferences.shared.aiDailyBudgetUSD
                        HStack(spacing: 4.5) {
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
                                    .fixedSize()
                            }
                            Text(String(format: L("省 $%.2f", "Saved $%.2f"), stats.savedUSD))
                                .font(.system(size: 9.5, weight: .medium))
                                .monospacedDigit()
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(DS.Palette.success.opacity(0.12), in: Capsule())
                                .foregroundStyle(DS.Palette.success)
                                .fixedSize()

                            Button {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    aiBreakdownMode = (aiBreakdownMode == .projects) ? .models : .projects
                                }
                                if aiBreakdownMode == .projects {
                                    store.refreshAIProjectUsage(range: range)
                                }
                            } label: {
                                HStack(spacing: 3.5) {
                                    Image(systemName: "folder.fill")
                                        .font(.system(size: 8.5, weight: .semibold))
                                    Text(aiBreakdownMode == .projects ? L("看模型", "Models") : L("项目去向", "Projects"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                }
                                .padding(.horizontal, 7.5)
                                .padding(.vertical, 2)
                                .background(
                                    (aiBreakdownMode == .projects ? DS.Palette.indigo : DS.Palette.accent).opacity(0.13),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder((aiBreakdownMode == .projects ? DS.Palette.indigo : DS.Palette.accent).opacity(0.28), lineWidth: 0.5)
                                )
                                .foregroundStyle(aiBreakdownMode == .projects ? DS.Palette.indigo : DS.Palette.accent)
                                .fixedSize()
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .help(L("查看 AI 用量分别花在了哪些项目", "Inspect which projects consumed your AI usage"))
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
                                AIProviderBadge(provider: q.provider, size: 15, showContainer: false)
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

// MARK: - Isolated AI Trend Chart Card (Single-Pass Metal Canvas + Single ContinuousHover -> <0.2ms/frame, 0% CPU spike on 120Hz scrub!)

private struct AITrendChartCard: View {
    let range: TokenRange
    let summary: SummarySnapshot?

    @State private var aiChartUSD: Bool = false
    @State private var hoveredIdx: Int?

    var body: some View {
        let days = (range == .d7 ? summary?.last7Days : summary?.last30Days) ?? []
        let hoveredDay: DaySummary? = {
            guard let idx = hoveredIdx, idx >= 0, idx < days.count else { return nil }
            return days[idx]
        }()
        let values: [Double] = days.map { d in
            aiChartUSD ? (d.estimatedUSD ?? 0) : Double(d.total.total)
        }
        let fmtVal: (Double) -> String = { v in
            aiChartUSD ? String(format: "$%.2f", v) : AIViewHelpers.fmtTok(Int64(v))
        }
        var activeCount = 0
        var activeSum = 0.0
        var maxTot = aiChartUSD ? 0.01 : 1.0
        for (i, d) in days.enumerated() {
            let v = values[i]
            if v > maxTot { maxTot = v }
            if d.total.total > 0 {
                activeCount += 1
                activeSum += v
            }
        }
        let avgTok: Double = activeCount > 0 ? (activeSum / Double(activeCount)) : 0
        let yMax = maxTot * 1.18

        return LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    CardIconBadge(systemName: "chart.xyaxis.line", tint: DS.Palette.accent)
                    Text(range == .d7 ? L("近 7 天趋势", "7-Day Trend") : L("近 30 天趋势", "30-Day Trend"))
                        .font(DS.Typography.sectionTitle)
                    HStack(spacing: 2) {
                        Button {
                            aiChartUSD = false
                        } label: {
                            Text("Token")
                                .font(.system(size: 9.5, weight: !aiChartUSD ? .semibold : .regular))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(!aiChartUSD ? DS.Palette.accent.opacity(0.16) : Color.clear, in: Capsule())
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
                    if let idx = hoveredIdx, let hd = hoveredDay {
                        let hv = values[idx]
                        let diffPct = avgTok > 0 ? ((hv - avgTok) / avgTok * 100.0) : 0
                        let diffStr = avgTok > 0 ? String(format: L(" · 较日均 %+.0f%%", " · %+.0f%% vs avg"), diffPct) : ""
                        Text("\(hd.shortDate) · \(fmtVal(hv))\(diffStr)")
                            .font(.system(size: 10, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(DS.Palette.accent)
                    } else {
                        Text(L("\(activeCount) 天活跃", "\(activeCount) active days"))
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
                            TrendCanvasPlot(
                                days: days,
                                values: values,
                                is7d: range == .d7,
                                maxTot: maxTot,
                                yMax: yMax,
                                avgTok: avgTok,
                                fmtVal: fmtVal,
                                hoveredIdx: $hoveredIdx
                            )
                            .frame(height: 116)

                            if !days.isEmpty {
                                if range == .d7 {
                                    HStack(spacing: 0) {
                                        ForEach(Array(days.enumerated()), id: \.element.id) { idx, d in
                                            Text(d.shortDate.replacingOccurrences(of: "-", with: "/"))
                                                .font(.system(size: 8.8, weight: hoveredIdx == idx ? .semibold : .regular))
                                                .monospacedDigit()
                                                .foregroundStyle(hoveredIdx == idx ? DS.Palette.accent : .secondary)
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
            .transaction { $0.animation = nil }
        }
        .onChange(of: range) { _, _ in
            hoveredIdx = nil
        }
    }
}

// Single-pass Canvas chart with ONE .onContinuousHover handler (replaces GeometryReader + 30 tracking views -> <0.2ms/frame!)
private struct TrendCanvasPlot: View {
    let days: [DaySummary]
    let values: [Double]
    let is7d: Bool
    let maxTot: Double
    let yMax: Double
    let avgTok: Double
    let fmtVal: (Double) -> String
    @Binding var hoveredIdx: Int?

    @State private var plotWidth: CGFloat = 1

    var body: some View {
        Canvas { ctx, size in
            let w = max(size.width, 1)
            let h = max(size.height, 1)
            let n = max(days.count, 1)
            let colW = w / CGFloat(n)
            let barW: CGFloat = is7d ? min(28, max(14, colW * 0.42)) : min(10, max(4, colW * 0.58))
            let cornerR: CGFloat = is7d ? 6 : 2.5
            let topPad: CGFloat = is7d ? 16 : 6
            let usableH = max(h - topPad - 2, 1)
            let yFor: (Double) -> CGFloat = { val in
                h - CGFloat(min(max(val / yMax, 0), 1)) * usableH - 2
            }

            // 1. Horizontal gridlines
            for frac in [0.0, 0.5, 1.0] {
                let gy = yFor(maxTot * frac)
                var p = Path()
                p.move(to: CGPoint(x: 0, y: gy))
                p.addLine(to: CGPoint(x: w, y: gy))
                ctx.stroke(p, with: .color(DS.Palette.hairline), lineWidth: 0.6)
            }

            // 2. Average dashed line
            if avgTok > 0 {
                let avgY = yFor(avgTok)
                var p = Path()
                p.move(to: CGPoint(x: 0, y: avgY))
                p.addLine(to: CGPoint(x: w, y: avgY))
                ctx.stroke(p, with: .color(Color.secondary.opacity(0.6)), style: StrokeStyle(lineWidth: 1.1, dash: [4, 3]))
            }

            // 3. Frosted-glass bars (single GPU draw pass)
            var trendPts: [CGPoint] = []
            trendPts.reserveCapacity(n)

            for i in 0..<days.count {
                let hasVal = days[i].total.total > 0
                let dv = values[i]
                let cx = colW * (CGFloat(i) + 0.5)
                let barTopY = yFor(dv)
                let barH = hasVal ? max(4, h - barTopY) : 2.5
                let rect = CGRect(x: cx - barW / 2, y: h - barH, width: barW, height: barH)
                let barPath = Path(roundedRect: rect, cornerRadius: cornerR, style: .continuous)

                let isHov = hoveredIdx == i
                let dimFactor: Double = (hoveredIdx == nil || isHov) ? 1.0 : 0.45

                if !hasVal {
                    ctx.fill(barPath, with: .color(Color.primary.opacity(0.07 * dimFactor)))
                } else {
                    let topColor = isHov ? DS.Palette.accent.opacity(0.42) : DS.Palette.accent.opacity(0.28 * dimFactor)
                    let botColor = isHov ? DS.Palette.indigo.opacity(0.24) : DS.Palette.accent.opacity(0.11 * dimFactor)
                    let grad = Gradient(colors: [topColor, botColor])
                    ctx.fill(
                        barPath,
                        with: .linearGradient(grad, startPoint: CGPoint(x: cx, y: rect.minY), endPoint: CGPoint(x: cx, y: rect.maxY))
                    )
                    let strokeCol = isHov ? DS.Palette.accent.opacity(0.85) : DS.Palette.accent.opacity(0.48 * dimFactor)
                    ctx.stroke(barPath, with: .color(strokeCol), lineWidth: isHov ? 1.1 : 0.7)

                    trendPts.append(CGPoint(x: cx, y: barTopY))

                    if is7d {
                        let label = Text(fmtVal(dv))
                            .font(.system(size: 8.8, weight: isHov ? .semibold : .medium))
                            .monospacedDigit()
                            .foregroundStyle(isHov ? DS.Palette.accent : Color.primary.opacity(0.85 * dimFactor))
                        ctx.draw(label, at: CGPoint(x: cx, y: max(6, rect.minY - 8)), anchor: .center)
                    }
                }
            }

            // 4. Trend curve + crisp dots
            if trendPts.count >= 2 {
                var curve = Path()
                curve.move(to: trendPts[0])
                for pt in trendPts.dropFirst() {
                    curve.addLine(to: pt)
                }
                ctx.stroke(curve, with: .color(DS.Palette.warning), style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
            }
            let dotR: CGFloat = is7d ? 3.5 : 2.3
            for pt in trendPts {
                let dotRect = CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2)
                let dotPath = Path(ellipseIn: dotRect)
                ctx.fill(dotPath, with: .color(DS.Palette.warning))
                ctx.stroke(dotPath, with: .color(DS.Palette.cardFill), lineWidth: 1.4)
            }
        }
        .background(
            GeometryReader { g in
                Color.clear
                    .onAppear { plotWidth = max(g.size.width, 1) }
                    .onChange(of: g.size.width) { _, w in plotWidth = max(w, 1) }
            }
        )
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let loc):
                guard !days.isEmpty, plotWidth > 1 else { return }
                let colW = plotWidth / CGFloat(days.count)
                let idx = min(max(Int(loc.x / colW), 0), days.count - 1)
                if hoveredIdx != idx {
                    hoveredIdx = idx
                }
            case .ended:
                if hoveredIdx != nil {
                    hoveredIdx = nil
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
            let aHigh = a.peakUsedPct >= AlertPolicy.quotaCritical
            let bHigh = b.peakUsedPct >= AlertPolicy.quotaCritical
            if aHigh != bHigh { return aHigh }
            if a.isActive != b.isActive { return a.isActive }
            if abs(a.peakUsedPct - b.peakUsedPct) >= 1 { return a.peakUsedPct > b.peakUsedPct }
            return a.displayProvider < b.displayProvider
        }

        let criticalCount = accountCards.filter { $0.peakUsedPct >= AlertPolicy.quotaCritical }.count
        let elevatedCount = accountCards.filter { $0.peakUsedPct >= AlertPolicy.quotaElevated && $0.peakUsedPct < AlertPolicy.quotaCritical }.count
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
        let quotaRows: [(id: String, left: QuotaAccountCard, right: QuotaAccountCard?)] = stride(from: 0, to: accountCards.count, by: 2).map { idx in
            let left = accountCards[idx]
            let right = (idx + 1 < accountCards.count) ? accountCards[idx + 1] : nil
            return (id: left.id, left: left, right: right)
        }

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
                LiquidGlassCard(padding: 12) {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 7) {
                            CardIconBadge(systemName: "gauge.with.dots.needle.67percent", tint: DS.Palette.accent)
                            Text(L("配额水位", "Quotas"))
                                .font(DS.Typography.sectionTitle)
                                .help(L("已用 65% 起偏高，85% 起告急。开启告警后，5 小时配额达到 90% 时通知。", "Elevated at 65%, critical at 85%. Alerts notify at 90% of the 5-hour quota."))
                            if criticalCount > 0 {
                                Text(L("\(criticalCount) 项偏紧", "\(criticalCount) Low"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(DS.Palette.quotaCriticalText)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.quotaCritical.opacity(0.10), in: Capsule())
                            } else if elevatedCount > 0 {
                                Text(L("\(elevatedCount) 项注意", "\(elevatedCount) Moderate"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(DS.Palette.quotaLowText)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.quotaLow.opacity(0.12), in: Capsule())
                            } else if !accountCards.isEmpty {
                                Text(L("充裕", "Healthy"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(DS.Palette.accent)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.accent.opacity(0.10), in: Capsule())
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
                                            .font(.system(size: 9.5, weight: quotaShowRemaining ? .semibold : .regular))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(quotaShowRemaining ? DS.Palette.accent.opacity(0.18) : Color.clear, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    Button {
                                        quotaShowRemaining = false
                                    } label: {
                                        Text(L("用%", "Used"))
                                            .font(.system(size: 9.5, weight: !quotaShowRemaining ? .semibold : .regular))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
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

                        if !quotaRows.isEmpty {
                            VStack(spacing: 7) {
                                ForEach(quotaRows, id: \.id) { row in
                                    if let right = row.right {
                                        HStack(alignment: .top, spacing: 7) {
                                            quotaTile(row.left)
                                            quotaTile(right)
                                        }
                                        .fixedSize(horizontal: false, vertical: true)
                                    } else {
                                        quotaTile(row.left)
                                    }
                                }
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
                                        HStack(spacing: 4) {
                                            AIProviderBadge(provider: q.provider, size: 12, showContainer: false)
                                            Text(label)
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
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
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                AIProviderBadge(provider: card.provider, size: 19, showContainer: true)
                Text(card.displayProvider)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                if card.isActive {
                    Text(L("当前", "Now"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(DS.Palette.accent.opacity(0.11), in: Capsule())
                        .foregroundStyle(DS.Palette.accent)
                }
                Spacer(minLength: 2)
                if !card.shortAccount.isEmpty {
                    Text(card.shortAccount)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .help(card.fullAccount)

            VStack(spacing: 6) {
                ForEach(card.windows) { w in
                    let clampedUsed = min(max(w.usedPct, 0), 100)
                    let remainPct = max(0, 100 - clampedUsed)
                    // Calm Linear / macOS Usage spectrum: neutral sapphire for normal, soft amber for low, muted coral only when critical
                    let barCol: Color = clampedUsed >= AlertPolicy.quotaCritical
                        ? DS.Palette.quotaCritical
                        : (clampedUsed >= AlertPolicy.quotaElevated ? DS.Palette.quotaLow : DS.Palette.quotaNormal)
                    let textCol: Color = clampedUsed >= AlertPolicy.quotaCritical
                        ? DS.Palette.quotaCriticalText
                        : (clampedUsed >= AlertPolicy.quotaElevated ? DS.Palette.quotaLowText : Color.primary.opacity(0.82))
                    let barFrac = quotaShowRemaining ? (remainPct / 100.0) : (clampedUsed / 100.0)
                    let valLabel = quotaShowRemaining
                        ? String(format: L("剩 %.0f%%", "%.0f%% left"), remainPct)
                        : String(format: L("用 %.0f%%", "%.0f%% used"), clampedUsed)
                    VStack(alignment: .leading, spacing: 3.5) {
                        HStack(spacing: 4) {
                            Text(w.windowLabel)
                                .font(.system(size: 10, weight: .medium))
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
                                        .font(.system(size: 8.5, weight: .medium))
                                    Text(resetText)
                                        .font(.system(size: 9.5, weight: .medium))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                }
                                .foregroundStyle(.secondary)
                                .fixedSize()
                            }
                            Text(valLabel)
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(textCol)
                                .fixedSize()
                                .frame(minWidth: 44, alignment: .trailing)
                        }
                        ZeroGRBar(fraction: barFrac, color: barCol, height: 5)
                    }
                    .help(w.reset?.full ?? w.windowLabel)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.6))
    }
}

// MARK: - Unified Model & Project Breakdown Card (Harmonized Frosted-Glass Jewel Style)

private struct AIModelBreakdownCard: View {
    let store: MonitorStore
    let range: TokenRange
    @Binding var mode: AIBreakdownMode
    let live: LiveSnapshot?
    let summary: SummarySnapshot?
    let onCopyMarkdown: () -> Void
    let onExportCSV: () -> Void

    @State private var showAllModels: Bool = false
    @State private var showAllProjects: Bool = false
    @State private var expandedProjectID: String?

    var body: some View {
        let rawItems: [ModelUsageItem] = switch range {
        case .today: live?.todayByModel ?? summary?.todayByModel ?? []
        case .d7: summary?.weekByModel ?? []
        case .d30: summary?.monthByModel ?? []
        case .all: summary?.allByModel ?? []
        }
        let items = rawItems.sorted { $0.totalTokens > $1.totalTokens }

        LiquidGlassCard(padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                // Header with Model / Project segmented switcher
                HStack(spacing: 7) {
                    HStack(spacing: 2) {
                        tabPill(.models, title: L("模型排行", "Models"), icon: "cpu")
                        tabPill(.projects, title: L("项目去向", "Projects"), icon: "folder.fill")
                    }
                    .padding(2.5)
                    .background(DS.Palette.surfaceSubtle, in: Capsule())
                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))

                    if mode == .models && !items.isEmpty {
                        Text(L("\(items.count) 个模型", "\(items.count) models"))
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    } else if mode == .projects && !store.aiProjectUsages.isEmpty {
                        Text(L("\(store.aiProjectUsages.count) 个项目", "\(store.aiProjectUsages.count) projects"))
                            .font(.system(size: 10))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if mode == .projects {
                        Button {
                            store.refreshAIProjectUsage(range: range, force: true)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .background(DS.Palette.surfaceSubtle, in: Circle())
                                .overlay(Circle().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isScanningAIProjects)
                        .help(L("重新归类各项目 AI 消耗", "Rescan project attribution"))
                    }

                    Button(action: onCopyMarkdown) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(DS.Palette.surfaceSubtle, in: Circle())
                            .overlay(Circle().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))
                    }
                    .buttonStyle(.plain)
                    .help(L("复制 AI 用量 Markdown", "Copy AI usage Markdown"))

                    Button(action: onExportCSV) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(DS.Palette.surfaceSubtle, in: Circle())
                            .overlay(Circle().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))
                    }
                    .buttonStyle(.plain)
                    .help(L("导出 AI 用量 CSV", "Export AI usage CSV"))
                }

                if mode == .models {
                    modelsSection(items: items)
                } else {
                    projectsSection()
                }
            }
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .projects {
                store.refreshAIProjectUsage(range: range)
            }
        }
        .onChange(of: range) { _, newRange in
            if mode == .projects {
                expandedProjectID = nil
                store.refreshAIProjectUsage(range: newRange)
            }
        }
        .onAppear {
            if mode == .projects && store.aiProjectUsagesRange != range {
                store.refreshAIProjectUsage(range: range)
            }
        }
    }

    private func tabPill(_ target: AIBreakdownMode, title: String, icon: String) -> some View {
        let active = mode == target
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                mode = target
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? DS.Palette.accent : .secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(active ? DS.Palette.cardFill : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(active ? DS.Palette.hairline : Color.clear, lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Models Breakdown (Frosted-Glass Harmonized Bars)

    @ViewBuilder
    private func modelsSection(items: [ModelUsageItem]) -> some View {
        let visibleItems = showAllModels ? items : Array(items.prefix(6))
        let maxTok = max(items.first?.totalTokens ?? 1, 1)
        let totalTokensAll = max(Double(items.reduce(Int64(0)) { $0 + $1.totalTokens }), 1.0)

        let toolMap: [String: (tokens: Int64, usd: Double)] = items.reduce(into: [:]) { acc, m in
            let key = AIViewHelpers.prettyProviderName(m.tool)
            var cur = acc[key] ?? (0, 0)
            cur.tokens += m.totalTokens
            cur.usd += m.usd
            acc[key] = cur
        }
        let toolShares = toolMap.map { (tool: $0.key, tokens: $0.value.tokens, usd: $0.value.usd) }
            .sorted { $0.tokens > $1.tokens }
        let palette = DS.Palette.chartSeries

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

                VStack(alignment: .leading, spacing: 5) {
                    Canvas { ctx, size in
                        var x: CGFloat = 0
                        for (idx, w) in weights.enumerated() {
                            let segW = max(3, size.width * CGFloat(w / wSum))
                            let col: Color = idx < topTools.count
                                ? palette[idx % palette.count]
                                : Color.secondary.opacity(0.35)
                            ctx.fill(Path(CGRect(x: x, y: 0, width: segW, height: size.height)), with: .color(col.opacity(0.82)))
                            if idx < weights.count - 1 {
                                ctx.fill(Path(CGRect(x: x + segW - 1, y: 0, width: 1, height: size.height)), with: .color(Color.white.opacity(0.3)))
                            }
                            x += segW
                        }
                    }
                    .frame(height: 8)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))

                    HStack(spacing: 10) {
                        ForEach(Array(topTools.enumerated()), id: \.element.tool) { idx, t in
                            let col = palette[idx % palette.count]
                            let pct = Int(round(Double(t.tokens) / totalTokensAll * 100))
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(col).frame(width: 7, height: 7)
                                Text("\(t.tool) \(pct)%")
                                    .font(.system(size: 9.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(.bottom, 2)
            }

            VStack(spacing: 5.5) {
                ForEach(Array(visibleItems.enumerated()), id: \.element.id) { idx, m in
                    let col = palette[idx % palette.count]
                    let ratio = min(1.0, max(0.04, Double(m.totalTokens) / Double(maxTok)))
                    let sharePct = Double(m.totalTokens) * 100.0 / totalTokensAll
                    let pctStr = sharePct >= 10 ? String(format: "%.0f%%", sharePct) : (sharePct >= 1 ? String(format: "%.1f%%", sharePct) : "<1%")

                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(col)
                            .frame(width: 3.5, height: 22)

                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 5) {
                                Text(m.model)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(AIViewHelpers.prettyProviderName(m.tool))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(DS.Palette.cardFill.opacity(0.85), in: Capsule())
                                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))
                                    .fixedSize()
                            }
                            Text(m.cacheSavedUSD >= 0.01
                                 ? String(format: L("%lld 次调用 · 缓存省 $%.2f", "%lld calls · saved $%.2f"), m.events, m.cacheSavedUSD)
                                 : L("\(m.events) 次调用", "\(m.events) calls"))
                                .font(.system(size: 9.2))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 6)

                        Text(pctStr)
                            .font(.system(size: 9.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(col)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(col.opacity(0.13), in: Capsule())
                            .fixedSize()

                        VStack(alignment: .trailing, spacing: 1) {
                            Text(AIViewHelpers.fmtTok(m.totalTokens))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.primary)
                            Text(String(format: "$%.2f", m.usd))
                                .font(.system(size: 9.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .frame(minWidth: 56, alignment: .trailing)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6.5)
                    .background(
                        ZStack(alignment: .leading) {
                            DS.Palette.surfaceSubtle
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [col.opacity(0.16), col.opacity(0.06)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .scaleEffect(x: CGFloat(ratio), y: 1.0, anchor: .leading)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(col.opacity(0.24), lineWidth: 0.6)
                    )
                    .help("In \(AIViewHelpers.fmtTok(m.input)) · Out \(AIViewHelpers.fmtTok(m.output)) · Cache \(AIViewHelpers.fmtTok(m.cacheRead)) · \(m.events)× · Saved $\(String(format: "%.2f", m.cacheSavedUSD))")
                }
            }

            if items.count > 6 {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { showAllModels.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(showAllModels ? L("收起模型排行", "Show Top 6") : L("展开全部 \(items.count) 个模型", "Show all \(items.count) models"))
                        Image(systemName: showAllModels ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DS.Palette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Projects Attribution Breakdown (Click any project to inspect path, models & sessions)

    @ViewBuilder
    private func projectsSection() -> some View {
        let projects = store.aiProjectUsages
        let palette = DS.Palette.chartSeries

        if store.isScanningAIProjects && (projects.isEmpty || store.aiProjectUsagesRange != range) {
            CompactLoadingRow(message: L("正在按本地会话归类各项目 AI 消耗…", "Attributing AI usage across local projects…"))
                .padding(.vertical, 8)
        } else if projects.isEmpty {
            VStack(spacing: 5) {
                Image(systemName: "folder.badge.questionmark")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(.secondary.opacity(0.65))
                Text(L("\(range.title)暂无可归类的项目会话记录", "No project-attributed sessions for \(range.title)"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        } else {
            let totalTok = max(Double(projects.reduce(Int64(0)) { $0 + $1.totalTokens }), 1.0)
            let maxTok = max(projects.first?.totalTokens ?? 1, 1)

            // Harmonized multi-project share strip
            if projects.count >= 2 {
                let topP = Array(projects.prefix(5))
                let sumTop = topP.reduce(0.0) { $0 + Double($1.totalTokens) }
                let rem = max(0.0, totalTok - sumTop)
                let hasRem = rem / totalTok > 0.01
                let weights = topP.map { Double($0.totalTokens) / totalTok } + (hasRem ? [rem / totalTok] : [])
                let wSum = max(weights.reduce(0, +), 0.0001)

                VStack(alignment: .leading, spacing: 5) {
                    Canvas { ctx, size in
                        var x: CGFloat = 0
                        for (idx, w) in weights.enumerated() {
                            let segW = max(3, size.width * CGFloat(w / wSum))
                            let col: Color = idx < topP.count
                                ? palette[idx % palette.count]
                                : Color.secondary.opacity(0.35)
                            ctx.fill(Path(CGRect(x: x, y: 0, width: segW, height: size.height)), with: .color(col.opacity(0.84)))
                            if idx < weights.count - 1 {
                                ctx.fill(Path(CGRect(x: x + segW - 1, y: 0, width: 1, height: size.height)), with: .color(Color.white.opacity(0.3)))
                            }
                            x += segW
                        }
                    }
                    .frame(height: 9)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Array(topP.enumerated()), id: \.element.id) { idx, p in
                                let col = palette[idx % palette.count]
                                let pct = Int(round(Double(p.totalTokens) / totalTok * 100))
                                HStack(spacing: 4) {
                                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(col).frame(width: 7, height: 7)
                                    Text("\(p.name) \(pct)%")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 2)
            }

            VStack(spacing: 6) {
                ForEach(Array((showAllProjects ? projects : Array(projects.prefix(12))).enumerated()), id: \.element.id) { idx, proj in
                    let col = palette[idx % palette.count]
                    let ratio = min(1.0, max(0.05, Double(proj.totalTokens) / Double(maxTok)))
                    let sharePct = Double(proj.totalTokens) * 100.0 / totalTok
                    let pctStr = sharePct >= 10 ? String(format: "%.0f%%", sharePct) : (sharePct >= 1 ? String(format: "%.1f%%", sharePct) : "<1%")
                    let isExpanded = expandedProjectID == proj.id

                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 9) {
                            if proj.path == nil, let soleTool = proj.tools.first {
                                AIProviderBadge(provider: soleTool, size: 28, showContainer: true)
                            } else {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                        .fill(col.opacity(0.14))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                                .strokeBorder(col.opacity(0.28), lineWidth: 0.5)
                                        )
                                    Image(systemName: proj.path != nil ? "folder.fill" : "bubble.left.and.bubble.right.fill")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(col)
                                }
                                .frame(width: 28, height: 28)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(proj.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    ForEach(proj.tools.prefix(2), id: \.self) { t in
                                        Text(AIViewHelpers.prettyProviderName(t))
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(DS.Palette.cardFill.opacity(0.85), in: Capsule())
                                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.45))
                                            .fixedSize()
                                    }
                                }
                                Text(L("\(proj.sessionCount) 次会话 · \(proj.events) 次调用", "\(proj.sessionCount) sessions · \(proj.events) calls"))
                                    .font(.system(size: 9.5))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 6)

                            Text(pctStr)
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(col)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 1.5)
                                .background(col.opacity(0.13), in: Capsule())
                                .fixedSize()

                            VStack(alignment: .trailing, spacing: 1) {
                                Text(AIViewHelpers.fmtTok(proj.totalTokens))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.primary)
                                Text(String(format: "$%.2f", proj.usd))
                                    .font(.system(size: 9.8, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minWidth: 58, alignment: .trailing)

                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary.opacity(0.6))
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                .frame(width: 12)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.14)) {
                                expandedProjectID = isExpanded ? nil : proj.id
                            }
                        }

                        if isExpanded {
                            projectDetailDrawer(proj: proj, accent: col)
                        }
                    }
                    .background(
                        ZStack(alignment: .leading) {
                            DS.Palette.surfaceSubtle
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [col.opacity(isExpanded ? 0.18 : 0.15), col.opacity(0.05)],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .scaleEffect(x: CGFloat(ratio), y: 1.0, anchor: .leading)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 9.5, style: .continuous))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .strokeBorder(col.opacity(isExpanded ? 0.45 : 0.25), lineWidth: isExpanded ? 0.85 : 0.6)
                    )
                }
            }

            if projects.count > 12 {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { showAllProjects.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(showAllProjects ? L("收起项目列表", "Show Top 12") : L("展开全部 \(projects.count) 个项目", "Show all \(projects.count) projects"))
                        Image(systemName: showAllProjects ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(DS.Palette.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Text(L("基于本地会话归因（Antigravity / Copilot / Claude / Codex / OpenCode），无路径会话归入虚拟项目，占比按这五类来源计算", "Attributed from local sessions (Antigravity / Copilot / Claude / Codex / OpenCode); pathless sessions use virtual projects. Shares use these five sources"))
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .padding(.top, 1)
        }
    }

    private func projectDetailDrawer(proj: AIProjectUsage, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle()
                .fill(DS.Palette.hairline)
                .frame(height: 0.5)

            if let p = proj.path {
                HStack(spacing: 6) {
                    Text(p.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(DS.Typography.code)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button {
                        store.revealInFinder(path: p)
                    } label: {
                        Label(L("在 Finder 打开", "Reveal"), systemImage: "folder")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(DS.Palette.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(DS.Palette.cardFill, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 10) {
                Text("In \(AIViewHelpers.fmtTok(proj.inputTokens))")
                Text("Out \(AIViewHelpers.fmtTok(proj.outputTokens))")
                Text("Cache \(AIViewHelpers.fmtTok(proj.cacheReadTokens))")
                if proj.savedUSD >= 0.01 {
                    Text(String(format: L("省 $%.2f", "Saved $%.2f"), proj.savedUSD))
                        .foregroundStyle(DS.Palette.success)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 9.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.secondary)

            if !proj.topModels.isEmpty {
                VStack(spacing: 4) {
                    ForEach(proj.topModels) { m in
                        HStack(spacing: 6) {
                            Circle().fill(accent.opacity(0.8)).frame(width: 5, height: 5)
                            Text(m.model)
                                .font(.system(size: 10, weight: .medium))
                                .lineLimit(1)
                            Text(AIViewHelpers.prettyProviderName(m.tool))
                                .font(.system(size: 8.8))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Text(AIViewHelpers.fmtTok(m.tokens))
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                            Text(String(format: "$%.2f", m.usd))
                                .font(.system(size: 9.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 42, alignment: .trailing)
                        }
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(DS.Palette.cardFill.opacity(0.8), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.45))
            }

            if !proj.recentTitles.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("近期会话", "Recent Sessions"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    ForEach(proj.recentTitles, id: \.self) { t in
                        HStack(spacing: 5) {
                            Image(systemName: "text.bubble")
                                .font(.system(size: 8.5))
                                .foregroundStyle(.secondary)
                            Text(t)
                                .font(.system(size: 9.8))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}
