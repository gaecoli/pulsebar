import Foundation

extension AITokenLedgerService {
    // MARK: - Rollups, Equivalent API Cost & Quotas

    private struct QuotaDiskCache: Codable {
        let quotas: [QuotaInfo]
        let savedAt: TimeInterval
    }

    private var quotasCachePath: String {
        cacheDir.appendingPathComponent("quotas-cache.json").path
    }

    func loadPersistedQuotasCacheIfNeeded() {
        quotaCond.lock()
        let loadWaitUntil = Date().addingTimeInterval(PulseBarPolicy.diskCacheLoadWaitSec)
        while quotaDiskLoadState == .loading && Date() < loadWaitUntil {
            quotaCond.wait(until: loadWaitUntil)
        }
        if quotaDiskLoadState != .idle {
            quotaCond.unlock()
            return
        }
        quotaDiskLoadState = .loading
        #if PULSEBAR_TESTING
        _quotaDiskLoadAttempts += 1
        let hook = _quotaDiskLoadHook
        #endif
        quotaCond.unlock()

        #if PULSEBAR_TESTING
        hook?()
        #endif
        let loadedEntry: QuotaDiskCache? = {
            guard let data = PulseBarPolicy.readPrivateFileNoFollow(at: quotasCachePath, maxBytes: 256 * 1024) else { return nil }
            return try? JSONDecoder().decode(QuotaDiskCache.self, from: data)
        }()

        if let entry = loadedEntry {
            lock.lock()
            // Preserve valid disk cache even if a 2s timeout caused a concurrent failed/missing-orca refresh to bump lastQuotaFetch
            if !hasLiveQuotaSuccess && cachedQuotas.isEmpty {
                cachedQuotas = entry.quotas
                let diskDate = Date(timeIntervalSince1970: entry.savedAt)
                if lastQuotaFetch == .distantPast || diskDate > lastQuotaFetch {
                    lastQuotaFetch = diskDate
                }
            }
            lock.unlock()
        }

        quotaCond.lock()
        quotaDiskLoadState = .loaded
        quotaCond.broadcast()
        quotaCond.unlock()
    }

    private func savePersistedQuotasCache(_ quotas: [QuotaInfo], at date: Date) {
        guard let data = try? JSONEncoder().encode(QuotaDiskCache(quotas: quotas, savedAt: date.timeIntervalSince1970)) else { return }
        _ = PulseBarPolicy.writePrivateFileAtomic(data: data, to: quotasCachePath)
    }

    // Returns true if any quota reset window was in the future when fetched and has now elapsed (>5s grace).
    static func hasCrossedQuotaReset(quotas: [QuotaInfo], fetchedAt: Date, now: Date) -> Bool {
        let fetchedMs = Int64(fetchedAt.timeIntervalSince1970 * 1000.0)
        let nowGraceMs = Int64((now.timeIntervalSince1970 - 5.0) * 1000.0)
        guard nowGraceMs > fetchedMs else { return false }
        for q in quotas {
            if let r = q.fiveHourReset, r > fetchedMs && r <= nowGraceMs { return true }
            if let r = q.weeklyReset, r > fetchedMs && r <= nowGraceMs { return true }
            if let br = q.bucketResets {
                for r in br.values where r > fetchedMs && r <= nowGraceMs { return true }
            }
        }
        return false
    }

    func buildSnapshots(refreshQuotasAndGeo: Bool = false, allowExternalRefresh: Bool = true, diskUsedPct: Double = 0, diskFreeGB: Double = 0) -> (live: LiveSnapshot, summary: SummarySnapshot) {
        loadPersistedQuotasCacheIfNeeded()
        let netSnap: NetSnapshot
        if allowExternalRefresh {
            let now = Date()
            lock.lock()
            let fetchedAt = lastQuotaFetch
            let quotaAge = now.timeIntervalSince(fetchedAt)
            let resetCrossed = Self.hasCrossedQuotaReset(quotas: cachedQuotas, fetchedAt: fetchedAt, now: now)
            lock.unlock()
            if refreshQuotasAndGeo || quotaAge >= PulseBarPolicy.quotaCacheTTLSec || (resetCrossed && quotaAge >= PulseBarPolicy.quotaFailureBackoffSec) {
                refreshQuotas()
            }
            netSnap = EgressGeoService.shared.collectSnapshot(force: refreshQuotasAndGeo)
        } else {
            netSnap = EgressGeoService.shared.cachedSnapshotOnly()
        }

        lock.lock()
        let buckets = state.buckets
        let quotas = cachedQuotas
        lock.unlock()

        let now = Date()
        let todayStr = formatDay(now)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ledgerTimeZone
        let dayKeys = (0..<30).map { formatDay(calendar.date(byAdding: .day, value: -$0, to: now) ?? now) }
        let cutoff30 = dayKeys[29]
        let cutoff7 = dayKeys[6]
        var dailyCost: [String: Double] = [:], dailySaved: [String: Double] = [:]
        var weekModels: [String: TokenBucket] = [:], monthModels: [String: TokenBucket] = [:]

        var grand = TokenBucket()
        var byToolEvents: [String: (today: Int64, total: Int64)] = [:]
        var dayBuckets: [String: TokenBucket] = [:]
        var todayModelMap: [String: TokenBucket] = [:]
        var allModelMap: [String: TokenBucket] = [:]

        var todayUSD = 0.0, todaySaved = 0.0
        var d30USD = 0.0, d30Saved = 0.0
        var grandUSD = 0.0, grandSaved = 0.0

        for (key, b) in buckets {
            if b.total == 0 && b.events == 0 { continue }
            let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            let day = String(parts[0]), tool = String(parts[1]), mdl = String(parts[2])

            grand.add(b)
            var te = byToolEvents[tool] ?? (0, 0)
            te.total += b.events
            if day == todayStr { te.today += b.events }
            byToolEvents[tool] = te

            var db = dayBuckets[day] ?? TokenBucket()
            db.add(b)
            dayBuckets[day] = db

            let tmKey = "\(tool)|\(mdl)"
            var am = allModelMap[tmKey] ?? TokenBucket()
            am.add(b)
            allModelMap[tmKey] = am

            if day == todayStr {
                var tm = todayModelMap[tmKey] ?? TokenBucket()
                tm.add(b)
                todayModelMap[tmKey] = tm
            }

            let (act, sav) = Self.estimateCost(bucket: b, model: mdl)
            grandUSD += act
            grandSaved += sav
            if day.count == 10 && day >= cutoff30 && day <= todayStr {
                dailyCost[day, default: 0] += act
                dailySaved[day, default: 0] += sav
                monthModels[tmKey, default: TokenBucket()].add(b)
                if day >= cutoff7 { weekModels[tmKey, default: TokenBucket()].add(b) }
                d30USD += act
                d30Saved += sav
            }
            if day == todayStr {
                todayUSD += act
                todaySaved += sav
            }
        }

        let todayBucket = dayBuckets[todayStr] ?? TokenBucket()
        let todaySummary = DaySummary(date: todayStr, total: todayBucket, cacheHitRatePct: Self.round2(todayBucket.cacheHitPct))

        var last30: [DaySummary] = []
        var last7: [DaySummary] = []
        for i in stride(from: 29, through: 0, by: -1) {
            let d = dayKeys[i]
            let b = dayBuckets[d] ?? TokenBucket()
            let ds = DaySummary(date: d, total: b, cacheHitRatePct: Self.round2(b.cacheHitPct), estimatedUSD: dailyCost[d], savedUSD: dailySaved[d])
            last30.append(ds)
            if i < 7 { last7.append(ds) }
        }

        let todayByModel = Self.rankModels(todayModelMap)
        let allByModel = Self.rankModels(allModelMap)
        let cost = CostSummary(
            todayUSD: Self.round2(todayUSD),
            todayCacheSavedUSD: Self.round2(todaySaved),
            last30dUSD: Self.round2(d30USD),
            last30dCacheSavedUSD: Self.round2(d30Saved),
            grandUSD: Self.round2(grandUSD),
            grandCacheSavedUSD: Self.round2(grandSaved)
        )

        var alerts: [AlertItem] = []
        if let spike = checkRunawaySpike(now: now, today: todaySummary) {
            alerts.append(AlertItem(level: "warn", category: "agent", message: spike))
        }
        if diskUsedPct >= 85 {
            alerts.append(AlertItem(level: "warn", category: "host", message: String(format: "磁盘占用 %.1f%%（余 %.1f GB）", diskUsedPct, diskFreeGB)))
        }
        for q in quotas {
            if let fh = q.fiveHourUsed, fh >= 80 {
                alerts.append(AlertItem(level: "warn", category: "quota", message: String(format: "%@ 5h 额度已用 %.0f%%", q.account.isEmpty ? q.provider : q.account, fh)))
            } else if let mins = q.estExhaustMins, mins > 0 && mins < 60 {
                alerts.append(AlertItem(level: "warn", category: "quota", message: "\(q.account.isEmpty ? q.provider : q.account) 预计 \(mins) 分钟触顶"))
            }
            if let bal = q.balanceCNY, bal < 5.0 {
                alerts.append(AlertItem(level: "warn", category: "quota", message: String(format: "%@ 余额 ¥%.2f", q.provider, bal)))
            }
        }

        let pHealth = Self.allProviders.map { name -> ProviderHealthItem in
            let ev = byToolEvents[name] ?? (0, 0)
            return ProviderHealthItem(provider: name, status: ev.total > 0 ? "ok" : "idle", eventsToday: ev.today, eventsTotal: ev.total)
        }

        let hash = "\(todayBucket.total):\(grand.total):\(quotas.count):\(netSnap.aiExitTZ?.tz ?? ""):\(netSnap.aiExitTZ?.ip ?? "")"
        let iso = ISO8601DateFormatter().string(from: now)

        let live = LiveSnapshot(
            schemaVersion: 2,
            contentHash: hash,
            ts: iso,
            today: todaySummary,
            todayByModel: todayByModel,
            costToday: CostTodayDTO(todayUSD: cost.todayUSD, todayCacheSavedUSD: cost.todayCacheSavedUSD),
            alerts: alerts
        )
        let summary = SummarySnapshot(
            schemaVersion: 2,
            contentHash: hash,
            quotas: quotas,
            network: netSnap,
            cost: cost,
            alerts: alerts,
            grandTotal: grand,
            today: todaySummary,
            todayByModel: todayByModel,
            allByModel: allByModel,
            weekByModel: Self.rankModels(weekModels),
            monthByModel: Self.rankModels(monthModels),
            last7Days: last7,
            last30Days: last30,
            providerHealth: pHealth
        )
        return (live, summary)
    }

    func checkRunawaySpike(now: Date, today: DaySummary) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let curTok = today.total.total
        let curEvt = today.total.events
        let cutoff = now.addingTimeInterval(-300)
        tokenSpikeHistory.removeAll { $0.at < cutoff || $0.tokens > curTok || $0.events > curEvt }
        tokenSpikeHistory.append((now, curTok, curEvt))
        if tokenSpikeHistory.count > 20 {
            tokenSpikeHistory.removeFirst(tokenSpikeHistory.count - 20)
        }
        guard let first = tokenSpikeHistory.first, tokenSpikeHistory.count >= 2 else { return nil }
        let dTok = curTok - first.tokens
        let dEvt = curEvt - first.events
        if dTok >= 10_000_000 || dEvt >= 35 {
            return String(format: "AI 高频预警：5分钟 +%lld 次 / +%.1fM Token", dEvt, Double(dTok) / 1e6)
        }
        return nil
    }

    func refreshQuotas() {
        // Single-flight: concurrent callers wait for in-flight refresh instead of spawning duplicate `orca` processes
        quotaCond.lock()
        if isRefreshingQuotas {
            let waitUntil = Date().addingTimeInterval(PulseBarPolicy.quotaProcessTimeoutSec + 2.0)
            while isRefreshingQuotas && Date() < waitUntil {
                quotaCond.wait(until: waitUntil)
            }
            quotaCond.unlock()
            return
        }
        isRefreshingQuotas = true
        #if PULSEBAR_TESTING
        let refreshHook = _quotaRefreshHook
        #endif
        quotaCond.unlock()
        defer {
            quotaCond.lock()
            isRefreshingQuotas = false
            quotaCond.broadcast()
            quotaCond.unlock()
        }
        #if PULSEBAR_TESTING
        refreshHook?()
        #endif

        let attemptAt = Date()
        let defaultOrcaCandidates = [
            "/Applications/Orca.app/Contents/Resources/bin/orca",
            "/opt/homebrew/bin/orca",
            "/usr/local/bin/orca"
        ]
        #if PULSEBAR_TESTING
        quotaCond.lock()
        let orcaCandidates = _orcaCandidatesOverride ?? defaultOrcaCandidates
        quotaCond.unlock()
        #else
        let orcaCandidates = defaultOrcaCandidates
        #endif
        guard let orcaBin = orcaCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            // Consistent 60s backoff across all non-success paths (so newly installed orca is picked up quickly)
            lock.lock()
            lastQuotaFetch = attemptAt.addingTimeInterval(-(PulseBarPolicy.quotaCacheTTLSec - PulseBarPolicy.quotaFailureBackoffSec))
            lock.unlock()
            return
        }

        let (code, out) = PulseBarSystemOps.runProcess(
            path: orcaBin,
            args: ["account", "list", "--json"],
            mergeStderr: false,
            timeoutSeconds: PulseBarPolicy.quotaProcessTimeoutSec
        )
        guard code == 0, let data = out.data(using: .utf8), !data.isEmpty else {
            // Short failure backoff (60s) rather than suppressing retries for full 300s TTL
            lock.lock()
            lastQuotaFetch = attemptAt.addingTimeInterval(-(PulseBarPolicy.quotaCacheTTLSec - PulseBarPolicy.quotaFailureBackoffSec))
            lock.unlock()
            return
        }

        struct OrcaResp: Decodable {
            struct SavedAcc: Decodable {
                let id: String?
                let email: String?
                let name: String?
            }
            struct AccGroup: Decodable {
                let accounts: [SavedAcc]?
                let activeAccountId: String?
            }
            struct Win: Decodable { let usedPercent: Double?; let resetsAt: Int64? }
            struct Bucket: Decodable { let name: String?; let usedPercent: Double?; let resetsAt: Int64? }
            struct GenericRL: Decodable {
                struct Meta: Decodable { struct Acc: Decodable { let id: String?; let email: String? }; let account: Acc? }
                struct PB: Decodable {
                    struct Ent: Decodable { let currencyCode: String?; let total: Double? }
                    let entries: [Ent]?
                }
                let provider: String?
                let status: String?
                let planType: String?
                let session: Win?
                let weekly: Win?
                let buckets: [Bucket]?
                let prepaidBalance: PB?
                let usageMetadata: Meta?
            }
            struct Res: Decodable {
                struct RL: Decodable {
                    struct AgyAcc: Decodable {
                        struct R: Decodable {
                            let status: String?
                            let session: Win?
                            let weekly: Win?
                            let buckets: [Bucket]?
                        }
                        let email: String?
                        let active: Bool?
                        let rateLimits: R?
                    }
                    let antigravityAccounts: [AgyAcc]?
                    let claude: GenericRL?
                    let codex: GenericRL?
                    let gemini: GenericRL?
                    let opencodeGo: GenericRL?
                    let kimi: GenericRL?
                    let minimax: GenericRL?
                    let grok: GenericRL?
                    let copilot: GenericRL?
                    let deepseek: GenericRL?
                }
                let rateLimits: RL?
                let antigravity: AccGroup?
                let claude: AccGroup?
                let codex: AccGroup?
                let opencode: AccGroup?
                let muse: AccGroup?
                let devin: AccGroup?
            }
            let result: Res?
        }

        guard let parsed = try? JSONDecoder().decode(OrcaResp.self, from: data),
              let res = parsed.result else {
            // Back off 60s on malformed/schema-changed JSON so we never hot-loop orca on every tick
            lock.lock()
            lastQuotaFetch = attemptAt.addingTimeInterval(-(PulseBarPolicy.quotaCacheTTLSec - PulseBarPolicy.quotaFailureBackoffSec))
            lock.unlock()
            return
        }
        let rl = res.rateLimits

        let now = Date()
        var list: [QuotaInfo] = []
        var seenKey = Set<String>()

        lock.lock()
        for a in rl?.antigravityAccounts ?? [] {
            let accName = a.email ?? ""
            let st = (a.active == true ? "active:" : "") + (a.rateLimits?.status ?? "ok")
            var bm: [String: Double] = [:]
            var br: [String: Int64] = [:]
            for b in a.rateLimits?.buckets ?? [] {
                if let n = b.name, let u = b.usedPercent {
                    bm[n] = u
                    if let r = b.resetsAt, r > 0 { br[n] = r }
                }
            }
            var q = QuotaInfo(
                provider: "antigravity",
                account: accName,
                status: st,
                fiveHourUsed: a.rateLimits?.session?.usedPercent,
                fiveHourReset: a.rateLimits?.session?.resetsAt,
                weeklyUsed: a.rateLimits?.weekly?.usedPercent,
                weeklyReset: a.rateLimits?.weekly?.resetsAt,
                buckets: bm.isEmpty ? nil : bm,
                bucketResets: br.isEmpty ? nil : br
            )
            if let used = q.fiveHourUsed, used > 0 && used < 100 {
                let key = "antigravity|\(q.account)"
                var hist = (quotaHistory[key] ?? []).filter { now.timeIntervalSince($0.at) <= 3600 && $0.used <= used }
                hist.append((now, used))
                if hist.count > 16 { hist.removeFirst(hist.count - 16) }
                quotaHistory[key] = hist
                if let oldest = hist.first, hist.count >= 2 {
                    let dtHr = now.timeIntervalSince(oldest.at) / 3600.0
                    let dPct = used - oldest.used
                    if dtHr >= 0.08 && dPct > 0.5 {
                        let rate = dPct / dtHr
                        q.burnRatePctHr = Self.round2(rate)
                        let mins = Int((100.0 - used) / rate * 60.0)
                        if mins > 0 {
                            if let rst = q.fiveHourReset, rst > 0 {
                                if now.addingTimeInterval(Double(mins) * 60.0) <= Date(timeIntervalSince1970: Double(rst) / 1000.0) {
                                    q.estExhaustMins = mins
                                }
                            } else {
                                q.estExhaustMins = mins
                            }
                        }
                    }
                }
            }
            seenKey.insert("antigravity|\(accName.lowercased())")
            list.append(q)
        }

        // Include ALL other signed-in Antigravity accounts (even if rate limits haven't been read yet!)
        let activeAgyID = res.antigravity?.activeAccountId
        for acc in res.antigravity?.accounts ?? [] {
            let accName = acc.email ?? acc.name ?? acc.id ?? ""
            guard !accName.isEmpty, seenKey.insert("antigravity|\(accName.lowercased())").inserted else { continue }
            let isAct = (activeAgyID != nil && acc.id == activeAgyID)
            list.append(QuotaInfo(provider: "antigravity", account: accName, status: isAct ? "active:signed-in" : "signed-in"))
        }

        // Generic rate-limit providers (Claude, Codex, Gemini, OpenCode, Kimi, MiniMax, Grok, Copilot)
        let genericProviders: [(String, OrcaResp.GenericRL?)] = [
            ("claude", rl?.claude),
            ("codex", rl?.codex),
            ("gemini", rl?.gemini),
            ("opencode", rl?.opencodeGo),
            ("kimi", rl?.kimi),
            ("minimax", rl?.minimax),
            ("grok", rl?.grok),
            ("copilot", rl?.copilot)
        ]
        for (name, dto) in genericProviders {
            guard let dto else { continue }
            let hasData = dto.session != nil || dto.weekly != nil || !(dto.buckets ?? []).isEmpty || dto.prepaidBalance != nil
            guard dto.status == "ok" || hasData else { continue }
            var bm: [String: Double] = [:]
            var br: [String: Int64] = [:]
            var rst: Int64? = dto.weekly?.resetsAt
            for b in dto.buckets ?? [] {
                if let n = b.name, let u = b.usedPercent {
                    bm[n] = u
                    if let r = b.resetsAt, r > 0 { br[n] = r }
                }
                if rst == nil, let r = b.resetsAt, r > 0 { rst = r }
            }
            let acc = dto.usageMetadata?.account?.email ?? dto.usageMetadata?.account?.id ?? ""
            seenKey.insert("\(name)|\(acc.lowercased())")
            list.append(QuotaInfo(
                provider: name,
                account: acc,
                planType: dto.planType,
                status: dto.status ?? "ok",
                fiveHourUsed: dto.session?.usedPercent,
                fiveHourReset: dto.session?.resetsAt,
                weeklyUsed: dto.weekly?.usedPercent,
                weeklyReset: rst,
                buckets: bm.isEmpty ? nil : bm,
                bucketResets: br.isEmpty ? nil : br
            ))
        }

        // Any other signed-in managed accounts across Claude/Codex/OpenCode/Muse/Devin
        let savedGroups: [(String, OrcaResp.AccGroup?)] = [
            ("claude", res.claude),
            ("codex", res.codex),
            ("opencode", res.opencode),
            ("muse", res.muse),
            ("devin", res.devin)
        ]
        for (prov, grp) in savedGroups {
            for acc in grp?.accounts ?? [] {
                let accName = acc.email ?? acc.name ?? acc.id ?? ""
                guard !accName.isEmpty, seenKey.insert("\(prov)|\(accName.lowercased())").inserted else { continue }
                let isAct = (grp?.activeAccountId != nil && acc.id == grp?.activeAccountId)
                list.append(QuotaInfo(provider: prov, account: accName, status: isAct ? "active:signed-in" : "signed-in"))
            }
        }

        if let ds = rl?.deepseek, ds.status == "ok",
           let cny = ds.prepaidBalance?.entries?.first(where: { $0.currencyCode == "CNY" })?.total {
            let (st, s7) = recordBalanceLocked(provider: "deepseek", balCNY: cny, now: now)
            list.append(QuotaInfo(provider: "deepseek", account: "prepaid-api", status: "ok", balanceCNY: cny, spentTodayCNY: st, spent7dCNY: s7))
            _stateDirty = true
            publishWriteStatusLocked()
        }
        cachedQuotas = list
        lastQuotaFetch = now
        hasLiveQuotaSuccess = true
        lock.unlock()
        // Persist outside lock so disk I/O never blocks ledger lock holders
        savePersistedQuotasCache(list, at: now)
    }

    func recordBalanceLocked(provider: String, balCNY: Double, now: Date) -> (Double, Double) {
        if state.balanceDaily == nil { state.balanceDaily = [:] }
        let todayKey = "\(provider)|\(formatDay(now))"
        var cur = state.balanceDaily?[todayKey] ?? BalanceDayStat(startCNY: balCNY, latestCNY: balCNY, spentCNY: 0)
        if balCNY < cur.latestCNY {
            cur.spentCNY = Self.round2(cur.spentCNY + (cur.latestCNY - balCNY))
        }
        cur.latestCNY = balCNY
        state.balanceDaily?[todayKey] = cur

        let cutoff7 = formatDay(now.addingTimeInterval(-6 * 86400))
        let prefix = "\(provider)|"
        var spent7 = 0.0
        for (k, v) in state.balanceDaily ?? [:] where k.hasPrefix(prefix) && String(k.dropFirst(prefix.count)) >= cutoff7 {
            spent7 += v.spentCNY
        }
        return (cur.spentCNY, Self.round2(spent7))
    }

    // MARK: - In-Process Doctor & 7-Day Markdown Report (Zero Subprocesses!)

    func runDiagnostics() -> [(ok: Bool, label: String, detail: String)] {
        var rows: [(ok: Bool, label: String, detail: String)] = []
        rows.append((true, "单进程引擎", "纯 Swift 原生 · 0 后台守护进程"))

        if ledgerRecoveryBlocked {
            let recoveryDetail = ledgerRecoveryDetail
            rows.append((false, "本地账本存储", recoveryDetail))
            rows.append((false, "账本完整性", recoveryDetail))
        } else {
            let writeStatus = writeStatusSnapshot()
            if writeStatus.mainBlocked {
                rows.append((false, "本地账本存储", writeStatus.detail.isEmpty ? writeStatus.mainBlockedDetail : writeStatus.detail))
            } else {
                var st = stat()
                if Darwin.lstat(binaryLedgerPath, &st) == 0 {
                    let perm = st.st_mode & 0o777
                    let isSym = (st.st_mode & S_IFMT) == S_IFLNK
                    if isSym {
                        rows.append((false, "本地账本存储", "ledger.pbl 为符号链接，存在安全风险"))
                    } else if (perm & 0o077) != 0 {
                        rows.append((false, "本地账本存储", String(format: "权限 %04o 过宽（建议 0600 仅本机可读）", perm)))
                    } else {
                        rows.append((true, "本地账本存储", String(format: "0600 仅本机可读 · %lld B (LZ4)", st.st_size)))
                    }
                } else {
                    rows.append((true, "本地账本存储", "内存就绪（有新记录时自动落盘）"))
                }
            }

            if writeStatus.backupBlocked {
                rows.append((false, "账本备份轮转", writeStatus.backupBlockedDetail))
            }
            rows.append((true, "账本完整性", "PBL3 v3 · \(ledgerTZDisplayDetail) · 已追踪 \(trackedFilesCount) 文件 / \(bucketsCount) 分桶"))
        }

        // Zero-network local provider health summary directly from in-memory ledger buckets (<0.1ms)
        lock.lock()
        var provCounts: [String: Int64] = [:]
        for (k, b) in state.buckets {
            let parts = k.split(separator: "|", maxSplits: 2)
            if parts.count >= 2 {
                provCounts[String(parts[1]), default: 0] += b.events
            }
        }
        lock.unlock()
        let active = Self.allProviders.map { p -> String in
            let cnt = provCounts[p] ?? 0
            return "\(p):\(cnt > 0 ? "ok" : "idle")(\(cnt))"
        }.joined(separator: " ")
        rows.append((true, "AI 工具数据源", active))

        let surgeDir = "\(home)/Library/Application Support/Surge/Profiles"
        if let items = try? FileManager.default.contentsOfDirectory(atPath: surgeDir) {
            let confs = items.filter { $0.hasSuffix(".conf") }.map { "\(surgeDir)/\($0)" }
            if let latestConf = confs.max(by: {
                let m1 = (try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate] as? Date) ?? .distantPast
                let m2 = (try? FileManager.default.attributesOfItem(atPath: $1)[.modificationDate] as? Date) ?? .distantPast
                return m1 < m2
            }), let text = try? String(contentsOfFile: latestConf, encoding: .utf8) {
                if text.contains("udp-policy-not-supported-behaviour = REJECT") {
                    rows.append((true, "Surge 防泄漏", "已拒绝不支持的 UDP（无 QUIC 泄漏）"))
                } else {
                    rows.append((false, "Surge 防泄漏", "缺少 udp-policy-not-supported-behaviour = REJECT"))
                }
            }
        }

        let pubV6 = Self.detectPublicIPv6Addresses()
        if pubV6.isEmpty {
            rows.append((true, "IPv6 泄漏检查", "安全，无公网 IPv6 地址暴露"))
        } else {
            rows.append((false, "IPv6 泄漏检查", "检测到公网 IPv6：\(pubV6.joined(separator: ", "))"))
        }

        let envTZ = ProcessInfo.processInfo.environment["TZ"] ?? ""
        rows.append((true, "零入侵时区隔离", envTZ.isEmpty ? "未污染全局时区，按应用独立隔离" : "已隔离 TZ=\(envTZ)"))

        let extPaths = [
            Bundle.main.resourceURL?.appendingPathComponent("chrome-ext/manifest.json").path,
            "/Applications/PulseBar.app/Contents/Resources/chrome-ext/manifest.json"
        ].compactMap { $0 }
        if extPaths.contains(where: { FileManager.default.fileExists(atPath: $0) }) {
            rows.append((true, "Chrome 隔离扩展", "MV3 时区 + WebRTC + 语言伪装就绪"))
        }

        let hygiene = PulseBarHygiene.scan(home: home, includeSystem: false, includeInstallers: true)
        if let wlErr = hygiene.whitelistError {
            rows.append((false, "缓存与安装包", wlErr))
        } else {
            let selfItems = hygiene.items.filter { $0.scope == .self }
            let dlInstallers = hygiene.items.filter { $0.scope == .installers }
            if selfItems.isEmpty && dlInstallers.isEmpty {
                rows.append((true, "缓存与安装包", "干净，无无用残留与安装包"))
            } else {
                var parts: [String] = []
                if !selfItems.isEmpty {
                    let b = selfItems.reduce(Int64(0)) { $0 + $1.bytes }
                    parts.append("\(selfItems.count) 项旧残留（\(PulseBarHygiene.fmtBytes(b))）")
                }
                if !dlInstallers.isEmpty {
                    let b = dlInstallers.reduce(Int64(0)) { $0 + $1.bytes }
                    parts.append("\(dlInstallers.count) 个下载安装包（\(PulseBarHygiene.fmtBytes(b))）")
                }
                rows.append((selfItems.isEmpty, "缓存与安装包", parts.joined(separator: "，") + " · 可在「清理」中一键处理"))
            }
        }

        return rows
    }

    func generateWeeklyReportMarkdown(deviceLabel: String, cpuPct: Double, cores: Int, memPct: Double, memTotalGB: Double, diskPct: Double, diskFreeGB: Double) -> String {
        guard !ledgerRecoveryBlocked else { return "" }
        _ = scanIncremental()
        let (_, sum) = buildSnapshots(refreshQuotasAndGeo: false, diskUsedPct: diskPct, diskFreeGB: diskFreeGB)
        let todayStr = formatDay(Date())
        var md = "# 个人算力周报（\(todayStr)）\n\n"
        md += "## 1. 宿主机概览（\(deviceLabel)）\n"
        md += String(format: "- CPU: `%.1f%%`（%d核） | 内存: `%.1f%% / %.0f GB` | 磁盘: `%.1f%%`（余 `%.2f GB`）\n\n", cpuPct, cores, memPct, memTotalGB, diskPct, diskFreeGB)

        let days = sum.last7Days ?? []
        let totIn = days.reduce(Int64(0)) { $0 + $1.total.input }
        let totOut = days.reduce(Int64(0)) { $0 + $1.total.output }
        let totCR = days.reduce(Int64(0)) { $0 + $1.total.cacheRead }
        let totEvt = days.reduce(Int64(0)) { $0 + $1.total.events }

        md += "## 2. 近 7 天 AI 算力与省钱明细\n"
        md += "- **近 7 天总计**：`\(totEvt)` 次调用 | Input `\(Self.fmtTok(totIn))` | Output `\(Self.fmtTok(totOut))` | Cache `\(Self.fmtTok(totCR))`\n"
        if let c = sum.cost {
            md += String(format: "- **今日等效价值**：`$%.2f`（缓存省 `$%.2f`）\n", c.todayUSD, c.todayCacheSavedUSD)
            md += String(format: "- **近 30 天等效价值**：`$%.2f`（缓存省 `$%.2f`）\n", c.last30dUSD, c.last30dCacheSavedUSD)
        }

        if let models = sum.allByModel, !models.isEmpty {
            md += "\n### Top 5 常用模型\n| 工具 | 模型 | 调用 | 命中率 | 等效价值 | 缓存省 |\n|---|---|---:|---:|---:|---:|\n"
            for m in models.prefix(5) {
                md += String(format: "| %@ | `%@` | %lld | %.1f%% | $%.2f | $%.2f |\n", m.tool, m.model, m.events, m.cacheHitRatePct, m.usd, m.cacheSavedUSD)
            }
        }
        return md
    }

    /// Exports local AI usage buckets as RFC 4180 CSV (no network, strictly local).
    func exportUsageCSV() -> String {
        guard !ledgerRecoveryBlocked else { return "" }
        _ = scanIncremental()
        lock.lock()
        let snapshotBuckets = state.buckets
        lock.unlock()

        var lines: [String] = ["date,tool,model,input_tokens,output_tokens,cache_read_tokens,cache_write_tokens,events,est_usd,cache_saved_usd"]
        for key in snapshotBuckets.keys.sorted() {
            guard let b = snapshotBuckets[key] else { continue }
            let parts = key.split(separator: "|", maxSplits: 2).map(String.init)
            guard parts.count == 3 else { continue }
            let (usd, saved) = Self.estimateCost(bucket: b, model: parts[2])
            let cw = b.cacheWrite ?? 0
            let safeModel = parts[2].replacingOccurrences(of: "\"", with: "\"\"")
            lines.append(String(format: "%@,%@,\"%@\",%lld,%lld,%lld,%lld,%lld,%.4f,%.4f",
                                parts[0], parts[1], safeModel, b.input, b.output, b.cacheRead, cw, b.events, usd, saved))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Exports local AI usage buckets as a compact Markdown table.
    func exportUsageMarkdown() -> String {
        guard !ledgerRecoveryBlocked else { return "" }
        _ = scanIncremental()
        lock.lock()
        let snapshotBuckets = state.buckets
        lock.unlock()

        var lines: [String] = [
            "| Date | Tool | Model | Input | Output | Cache | Events | Est. USD | Saved |",
            "|---|---|---|---:|---:|---:|---:|---:|---:|"
        ]
        for key in snapshotBuckets.keys.sorted().reversed() {
            guard let b = snapshotBuckets[key] else { continue }
            let parts = key.split(separator: "|", maxSplits: 2).map(String.init)
            guard parts.count == 3 else { continue }
            let (usd, saved) = Self.estimateCost(bucket: b, model: parts[2])
            lines.append(String(format: "| %@ | %@ | `%@` | %@ | %@ | %@ | %lld | $%.2f | $%.2f |",
                                parts[0], parts[1], parts[2],
                                Self.fmtTok(b.input), Self.fmtTok(b.output), Self.fmtTok(b.cacheRead),
                                b.events, usd, saved))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Helpers

    static func detectPublicIPv6Addresses() -> [String] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(first) }
        var out: [String] = []
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cur {
            let e = p.pointee
            if let addr = e.ifa_addr, Int32(addr.pointee.sa_family) == AF_INET6 {
                let sin6 = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                let bytes = withUnsafeBytes(of: sin6.sin6_addr) { Array($0) }
                if bytes.count == 16 {
                    let isLoopback = bytes.dropLast().allSatisfy({ $0 == 0 }) && bytes[15] == 1
                    let isLinkLocal = bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80
                    let isULA = (bytes[0] & 0xFE) == 0xFC
                    if !isLoopback && !isLinkLocal && !isULA && (bytes[0] & 0xE0) == 0x20 {
                        var hostBuf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                        var a6 = sin6.sin6_addr
                        if inet_ntop(AF_INET6, &a6, &hostBuf, socklen_t(hostBuf.count)) != nil {
                            out.append(String(cString: hostBuf))
                        }
                    }
                }
            }
            cur = e.ifa_next
        }
        return out
    }

    func formatDay(_ date: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ledgerTimeZone
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    static let isoFracFmt: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let isoPlainFmt = ISO8601DateFormatter()

    func isoDay(_ ts: String?) -> String {
        guard let ts, ts.count >= 10 else { return "unknown" }
        if let d = Self.isoFracFmt.date(from: ts) ?? Self.isoPlainFmt.date(from: ts) {
            return formatDay(d)
        }
        return String(ts.prefix(10))
    }

    static func lookupPricing(_ modelName: String) -> (inp: Double, out: Double, cr: Double, cw: Double) {
        let m = modelName.lowercased()
        if m.contains("opus-5") || m.contains("opus-4-5") || m.contains("opus-4.5") {
            return (5.0, 25.0, 0.50, 6.25)
        } else if m.contains("opus") {
            return (15.0, 75.0, 1.50, 18.75)
        } else if m.contains("sonnet") {
            return (3.0, 15.0, 0.30, 3.75)
        } else if m.contains("haiku") {
            return (0.80, 4.0, 0.08, 1.0)
        } else if m.contains("gpt-5") || m.contains("o3") {
            return (2.0, 10.0, 0.50, 2.0)
        } else if m.contains("gpt-4o-mini") || m.contains("o4-mini") {
            return (0.60, 2.40, 0.15, 0.60)
        } else if m.contains("gpt-4o") || m.contains("gpt-4.1") {
            return (2.50, 10.0, 1.25, 2.50)
        } else if m.contains("gemini-2.5-flash") || m.contains("flash-lite") {
            return (0.30, 2.50, 0.075, 0.30)
        } else if m.contains("gemini") || m.contains("neon") || m.contains("antigravity") {
            return (1.25, 10.0, 0.3125, 1.25)
        } else if m.contains("deepseek-r1") || m.contains("reasoner") {
            return (0.55, 2.19, 0.14, 0.55)
        } else if m.contains("deepseek") {
            return (0.27, 1.10, 0.07, 0.27)
        } else {
            return (1.25, 10.0, 0.125, 1.25)
        }
    }

    static func estimateCost(bucket: TokenBucket, model: String) -> (actual: Double, saved: Double) {
        let p = lookupPricing(model)
        let cw = bucket.cacheWrite ?? 0
        let actual = (Double(bucket.input) * p.inp + Double(bucket.output) * p.out + Double(bucket.cacheRead) * p.cr + Double(cw) * p.cw) / 1e6
        let noCache = (Double(bucket.input + bucket.cacheRead) * p.inp + Double(bucket.output) * p.out) / 1e6
        return (actual, max(0, noCache - actual))
    }

    static func rankModels(_ map: [String: TokenBucket]) -> [ModelUsageItem] {
        var out: [ModelUsageItem] = []
        out.reserveCapacity(map.count)
        for (k, b) in map {
            let p = k.split(separator: "|", maxSplits: 1).map(String.init)
            guard p.count == 2 else { continue }
            let (usd, saved) = estimateCost(bucket: b, model: p[1])
            out.append(ModelUsageItem(
                tool: p[0],
                model: p[1],
                input: b.input,
                output: b.output,
                cacheRead: b.cacheRead,
                events: b.events,
                cacheHitRatePct: round2(b.cacheHitPct),
                usd: round2(usd),
                cacheSavedUSD: round2(saved),
                cacheWrite: b.cacheWrite
            ))
        }
        out.sort {
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            return $0.model < $1.model
        }
        return out
    }

    static func round2(_ v: Double) -> Double {
        (v * 100.0).rounded() / 100.0
    }

    static func fmtTok(_ n: Int64) -> String {
        if n >= 1_000_000_000 { return String(format: "%.2fB", Double(n) / 1e9) }
        if n >= 1_000_000 { return String(format: "%.2fM", Double(n) / 1e6) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1e3) }
        return "\(n)"
    }
}
