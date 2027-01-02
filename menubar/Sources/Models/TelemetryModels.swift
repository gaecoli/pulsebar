import Foundation

enum TokenRange: String, CaseIterable {
    case today = "今日"
    case d7 = "7天"
    case d30 = "30天"
    case all = "累计"

    var title: String {
        switch self {
        case .today: return L("今日", "Today")
        case .d7: return L("7天", "7d")
        case .d30: return L("30天", "30d")
        case .all: return L("累计", "All")
        }
    }
}

// MARK: - Schema v2 Native Value-Type Models (Zero IPC Serialization Overhead)

struct LiveSnapshot: Codable {
    let schemaVersion: Int
    let contentHash: String
    let ts: String
    let today: DaySummary
    let todayByModel: [ModelUsageItem]?
    let costToday: CostTodayDTO
    let alerts: [AlertItem]?

    func hasSameContent(as other: LiveSnapshot) -> Bool {
        schemaVersion == other.schemaVersion && today == other.today
            && todayByModel == other.todayByModel && costToday == other.costToday && alerts == other.alerts
    }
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
    var weekByModel: [ModelUsageItem]? = nil
    var monthByModel: [ModelUsageItem]? = nil
    let last7Days: [DaySummary]?
    let last30Days: [DaySummary]?
    let providerHealth: [ProviderHealthItem]?

    func hasSameContent(as other: SummarySnapshot) -> Bool {
        schemaVersion == other.schemaVersion && quotas == other.quotas
            && network?.surgeRunning == other.network?.surgeRunning
            && network?.aiExitTZ == other.network?.aiExitTZ
            && cost == other.cost && alerts == other.alerts
            && grandTotal == other.grandTotal && today == other.today
            && todayByModel == other.todayByModel && allByModel == other.allByModel
            && weekByModel == other.weekByModel && monthByModel == other.monthByModel
            && last7Days == other.last7Days && last30Days == other.last30Days
            && providerHealth == other.providerHealth
    }
}

struct ProviderHealthItem: Codable, Equatable {
    let provider: String
    let status: String
    let eventsToday: Int64
    let eventsTotal: Int64
}

struct ProcessStart: Hashable, Codable {
    let sec: UInt64
    let usec: UInt64
}

struct ProcessIdentity: Hashable {
    let pid: Int32
    let start: ProcessStart
}

struct ProcInfo: Codable, Identifiable {
    var id: String { "\(pid ?? 0):\(name)" }
    let pid: Int32?
    let name: String
    let cpuPct: Double
    let memMB: Double
    var systemSample: Bool? = nil
    var memoryIsRSS: Bool? = nil
    var startTimeSec: UInt64? = nil
    var startTimeUsec: UInt64? = nil

    // A stop requires both wall-clock start fields; usec == 0 is a valid value, nil is not.
    var hasCompleteStartIdentity: Bool {
        guard let sec = startTimeSec, sec > 0, startTimeUsec != nil else { return false }
        return true
    }
}

enum SystemProcessStatus: Equatable {
    case localOnly, loading, sampled, failed, identityUnavailable
}

struct TokenBucket: Codable, Equatable {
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

struct DaySummary: Codable, Identifiable, Equatable {
    var id: String { date }
    let date: String
    var total: TokenBucket
    var cacheHitRatePct: Double

    var estimatedUSD: Double? = nil
    var savedUSD: Double? = nil

    var shortDate: String {
        date.count >= 10 ? String(date.suffix(5)) : date
    }
}

struct CostTodayDTO: Codable, Equatable {
    let todayUSD: Double
    let todayCacheSavedUSD: Double
}

struct CostSummary: Codable, Equatable {
    let todayUSD: Double
    let todayCacheSavedUSD: Double
    let last30dUSD: Double
    let last30dCacheSavedUSD: Double
    let grandUSD: Double
    let grandCacheSavedUSD: Double
}

struct ModelUsageItem: Codable, Identifiable, Equatable {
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

    var cacheWrite: Int64? = nil
    var totalTokens: Int64 { input + output + cacheRead + (cacheWrite ?? 0) }
}

struct AlertItem: Codable, Identifiable, Equatable {
    var id: String { "\(category):\(message)" }
    let level: String
    let category: String
    let message: String
}

struct QuotaInfo: Codable, Identifiable, Equatable {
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
    var bucketResets: [String: Int64]? = nil
    var balanceCNY: Double? = nil
    var spentTodayCNY: Double? = nil
    var spent7dCNY: Double? = nil
}

struct EgressTZInfo: Codable, Equatable {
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

struct MetricSmoother {
    let weight: Double
    let threshold: Double
    private(set) var published: Double?
    private(set) var filtered: Double?
    mutating func push(_ value: Double) -> Double? {
        let next = filtered.map { $0 * (1 - weight) + value * weight } ?? value
        filtered = next
        if let published, abs(next - published) < threshold { return nil }
        published = next
        return next
    }
}
