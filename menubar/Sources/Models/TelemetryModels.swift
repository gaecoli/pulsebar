import Foundation

// MARK: - Schema v2 Read-Only DTOs

struct LiveSnapshot: Decodable {
    let schemaVersion: Int
    let contentHash: String
    let ts: String
    let host: HostStatus
    let today: DaySummary
    let todayByModel: [ModelUsageItem]?
    let costToday: CostTodayDTO
    let alerts: [AlertItem]?
    let watchMode: String?
    let watchedFds: Int?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case contentHash = "content_hash"
        case ts, host, today
        case todayByModel = "today_by_model"
        case costToday = "cost_today"
        case alerts
        case watchMode = "watch_mode"
        case watchedFds = "watched_fds"
    }
}

struct SummarySnapshot: Decodable {
    let schemaVersion: Int
    let contentHash: String?
    let host: HostStatus
    let quotas: [QuotaInfo]?
    let network: NetSnapshot?
    let cost: CostSummary?
    let alerts: [AlertItem]?
    let grandTotal: TokenBucket
    let today: DaySummary
    let todayByModel: [ModelUsageItem]?
    let allByModel: [ModelUsageItem]?
    let last7Days: [DaySummary]?
    let last30Days: [DaySummary]?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case contentHash = "content_hash"
        case host, quotas, network, cost, alerts, today
        case grandTotal = "grand_total"
        case todayByModel = "today_by_model"
        case allByModel = "all_by_model"
        case last7Days = "last_7_days"
        case last30Days = "last_30_days"
    }
}

struct ProcInfo: Decodable, Identifiable {
    var id: String { "\(pid ?? 0):\(name)" }
    let pid: Int32?
    let name: String
    let cpuPct: Double
    let memMB: Double

    enum CodingKeys: String, CodingKey {
        case pid, name
        case cpuPct = "cpu_pct"
        case memMB = "mem_mb"
    }
}

struct HostStatus: Decodable {
    let deviceLabel: String
    let presence: String
    let screenLocked: Bool?
    let idleSeconds: Int64
    let cpuCores: Int
    let cpuUsedPct: Double
    let load1: Double
    let memUsedPct: Double
    let memTotalGB: Double
    let diskUsedGB: Double
    let diskFreeGB: Double
    let diskTotalGB: Double
    let diskUsedPct: Double
    let netRxKBps: Double
    let netTxKBps: Double
    let topProcs: [ProcInfo]?
    let topMemProcs: [ProcInfo]?
    let batteryPct: Int
    let charging: Bool
    let batteryHealthPct: Int
    let batteryCycles: Int
    let activeAgents: [String]?
    let exporterRSSMB: Double

    enum CodingKeys: String, CodingKey {
        case deviceLabel = "device_label"
        case presence
        case screenLocked = "screen_locked"
        case idleSeconds = "idle_seconds"
        case cpuCores = "cpu_cores"
        case cpuUsedPct = "cpu_used_pct"
        case load1 = "load_1m"
        case memUsedPct = "mem_used_pct"
        case memTotalGB = "mem_total_gb"
        case diskUsedGB = "disk_used_gb"
        case diskFreeGB = "disk_free_gb"
        case diskTotalGB = "disk_total_gb"
        case diskUsedPct = "disk_used_pct"
        case netRxKBps = "net_rx_kbps"
        case netTxKBps = "net_tx_kbps"
        case topProcs = "top_procs"
        case topMemProcs = "top_mem_procs"
        case batteryPct = "battery_pct"
        case charging
        case batteryHealthPct = "battery_health_pct"
        case batteryCycles = "battery_cycles"
        case activeAgents = "active_agents"
        case exporterRSSMB = "exporter_rss_mb"
    }
}

struct TokenBucket: Decodable {
    let input: Int64
    let output: Int64
    let cacheRead: Int64
    let cacheWrite: Int64?
    let events: Int64

    var total: Int64 { input + output + cacheRead + (cacheWrite ?? 0) }
    var cacheHitPct: Double {
        let denom = input + cacheRead
        return denom > 0 ? Double(cacheRead) * 100.0 / Double(denom) : 0
    }

    enum CodingKeys: String, CodingKey {
        case input, output, events
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
    }
}

struct DaySummary: Decodable, Identifiable {
    var id: String { date }
    let date: String
    let total: TokenBucket
    let cacheHitRatePct: Double

    var shortDate: String {
        date.count >= 10 ? String(date.suffix(5)) : date
    }

    enum CodingKeys: String, CodingKey {
        case date, total
        case cacheHitRatePct = "cache_hit_rate_pct"
    }
}

struct CostTodayDTO: Decodable {
    let todayUSD: Double
    let todayCacheSavedUSD: Double

    enum CodingKeys: String, CodingKey {
        case todayUSD = "today_usd"
        case todayCacheSavedUSD = "today_cache_saved_usd"
    }
}

struct CostSummary: Decodable {
    let todayUSD: Double
    let todayCacheSavedUSD: Double
    let last30dUSD: Double
    let last30dCacheSavedUSD: Double
    let grandUSD: Double
    let grandCacheSavedUSD: Double

    enum CodingKeys: String, CodingKey {
        case todayUSD = "today_usd"
        case todayCacheSavedUSD = "today_cache_saved_usd"
        case last30dUSD = "last_30d_usd"
        case last30dCacheSavedUSD = "last_30d_cache_saved_usd"
        case grandUSD = "grand_usd"
        case grandCacheSavedUSD = "grand_cache_saved_usd"
    }
}

struct ModelUsageItem: Decodable, Identifiable {
    var id: String { "\(tool):\(model)" }
    let tool: String
    let model: String
    let input: Int64
    let output: Int64
    let cacheRead: Int64
    let events: Int64
    let cacheHitRatePct: Double
    let usd: Double
    let cacheSavedUSD: Double

    var totalTokens: Int64 { input + output + cacheRead }

    enum CodingKeys: String, CodingKey {
        case tool, model, input, output, events, usd
        case cacheRead = "cache_read"
        case cacheHitRatePct = "cache_hit_rate_pct"
        case cacheSavedUSD = "cache_saved_usd"
    }
}

struct AlertItem: Decodable, Identifiable {
    var id: String { "\(category):\(message)" }
    let level: String
    let category: String
    let message: String
}

struct QuotaInfo: Decodable, Identifiable {
    var id: String { "\(provider):\(account)" }
    let provider: String
    let account: String
    let planType: String?
    let status: String
    let fiveHourUsed: Double?
    let weeklyUsed: Double?
    let burnRatePctHr: Double?
    let estExhaustMins: Int?
    let buckets: [String: Double]?
    let balanceCNY: Double?
    let spentTodayCNY: Double?
    let spent7dCNY: Double?

    enum CodingKeys: String, CodingKey {
        case provider, account, status, buckets
        case planType = "plan_type"
        case fiveHourUsed = "five_hour_used_pct"
        case weeklyUsed = "weekly_used_pct"
        case burnRatePctHr = "burn_rate_pct_hr"
        case estExhaustMins = "est_exhaust_mins"
        case balanceCNY = "balance_cny"
        case spentTodayCNY = "spent_today_cny"
        case spent7dCNY = "spent_7d_cny"
    }
}

struct NodeLatency: Decodable, Identifiable {
    var id: String { name }
    let name: String
    let group: String
    let switchGroup: String?
    let ok: Bool
    let level: String
    let rttMs: Int?
    let tcpMs: Int?
    let error: String?
    let slots24h: String?
    let uptime24hPct: Double?

    enum CodingKeys: String, CodingKey {
        case name, group, ok, level, error
        case switchGroup = "switch_group"
        case rttMs = "rtt_ms"
        case tcpMs = "tcp_ms"
        case slots24h = "slots_24h"
        case uptime24hPct = "uptime_24h_pct"
    }
}

struct EgressTZInfo: Decodable {
    let node: String?
    let country: String?
    let city: String?
    let tz: String?
    let locale: String?
}

struct NetSnapshot: Decodable {
    let surgeRunning: Bool
    let groups: [String: String]?
    let selected: [String: String]?
    let nodes: [NodeLatency]?
    let aiExitTZ: EgressTZInfo?
    let checkedAt: String?

    enum CodingKeys: String, CodingKey {
        case surgeRunning = "surge_running"
        case groups, selected, nodes
        case aiExitTZ = "ai_exit_tz"
        case checkedAt = "checked_at"
    }
}

struct NetPoint: Identifiable {
    let id: Int
    let timeLabel: String
    let rx: Double
    let tx: Double
}

