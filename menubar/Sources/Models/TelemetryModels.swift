import Foundation

// MARK: - Schema v2 Native Value-Type Models (Zero IPC Serialization Overhead)

struct LiveSnapshot: Codable {
    let schemaVersion: Int
    let contentHash: String
    let ts: String
    let today: DaySummary
    let todayByModel: [ModelUsageItem]?
    let costToday: CostTodayDTO
    let alerts: [AlertItem]?
}

struct SummarySnapshot: Codable {
    let schemaVersion: Int
    let contentHash: String?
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
    let providerHealth: [ProviderHealthItem]?
}

struct ProviderHealthItem: Codable {
    let provider: String
    let status: String
    let eventsToday: Int64
    let eventsTotal: Int64
}

struct ProcInfo: Codable, Identifiable {
    var id: String { "\(pid ?? 0):\(name)" }
    let pid: Int32?
    let name: String
    let cpuPct: Double
    let memMB: Double
}

struct TokenBucket: Codable {
    var input: Int64 = 0
    var output: Int64 = 0
    var reasoningOutput: Int64? = nil
    var cacheRead: Int64 = 0
    var cacheWrite: Int64? = nil
    var events: Int64 = 0

    var total: Int64 { input + output + cacheRead + (cacheWrite ?? 0) }
    var cacheHitPct: Double {
        let denom = input + cacheRead
        return denom > 0 ? Double(cacheRead) * 100.0 / Double(denom) : 0
    }

    mutating func add(_ delta: TokenBucket) {
        input += delta.input
        output += delta.output
        let curR = reasoningOutput ?? 0
        let dR = delta.reasoningOutput ?? 0
        reasoningOutput = (curR + dR) > 0 ? (curR + dR) : nil
        cacheRead += delta.cacheRead
        let curCW = cacheWrite ?? 0
        let dCW = delta.cacheWrite ?? 0
        cacheWrite = (curCW + dCW)
        events += delta.events
    }

    mutating func sub(_ prev: TokenBucket) {
        input = max(0, input - prev.input)
        output = max(0, output - prev.output)
        if let curR = reasoningOutput, let pR = prev.reasoningOutput {
            let nextR = max(0, curR - pR)
            reasoningOutput = nextR > 0 ? nextR : nil
        }
        cacheRead = max(0, cacheRead - prev.cacheRead)
        cacheWrite = max(0, (cacheWrite ?? 0) - (prev.cacheWrite ?? 0))
        events = max(0, events - prev.events)
    }

    enum CodingKeys: String, CodingKey {
        case input, output, events
        case reasoningOutput = "reasoning_output"
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
    }
}

struct BalanceDayStat: Codable {
    var startCNY: Double
    var latestCNY: Double
    var spentCNY: Double

    enum CodingKeys: String, CodingKey {
        case startCNY = "start_cny"
        case latestCNY = "latest_cny"
        case spentCNY = "spent_cny"
    }
}

struct DaySummary: Codable, Identifiable {
    var id: String { date }
    let date: String
    var total: TokenBucket
    var cacheHitRatePct: Double

    var shortDate: String {
        date.count >= 10 ? String(date.suffix(5)) : date
    }
}

struct CostTodayDTO: Codable {
    let todayUSD: Double
    let todayCacheSavedUSD: Double
}

struct CostSummary: Codable {
    let todayUSD: Double
    let todayCacheSavedUSD: Double
    let last30dUSD: Double
    let last30dCacheSavedUSD: Double
    let grandUSD: Double
    let grandCacheSavedUSD: Double
}

struct ModelUsageItem: Codable, Identifiable {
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
}

struct AlertItem: Codable, Identifiable {
    var id: String { "\(category):\(message)" }
    let level: String
    let category: String
    let message: String
}

struct QuotaInfo: Codable, Identifiable {
    var id: String { "\(provider):\(account)" }
    let provider: String
    let account: String
    var planType: String? = nil
    var status: String
    var fiveHourUsed: Double? = nil
    var fiveHourReset: Int64? = nil
    var weeklyUsed: Double? = nil
    var weeklyReset: Int64? = nil
    var burnRatePctHr: Double? = nil
    var estExhaustMins: Int? = nil
    var buckets: [String: Double]? = nil
    var balanceCNY: Double? = nil
    var spentTodayCNY: Double? = nil
    var spent7dCNY: Double? = nil
}

struct EgressTZInfo: Codable {
    let node: String?
    let country: String?
    let city: String?
    let tz: String?
    let locale: String?
    var ip: String? = nil
}

struct NetSnapshot: Codable {
    let surgeRunning: Bool
    let aiExitTZ: EgressTZInfo?
    let checkedAt: String?
}

struct NetPoint: Identifiable {
    let id: Int
    let timeLabel: String
    let rx: Double
    let tx: Double
}
