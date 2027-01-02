import Foundation
import Darwin
import SQLite3

// MARK: - On-Demand High-Performance AI Project Usage Attribution
// Zero background cost: scans strictly on demand on a dedicated utility queue,
// caches compact per-file summaries keyed by (path, home, tz, mtimeNS, size, depMtimeNS),
// guards write-back with a generation counter so panel-hide `clearCache()` can never race with an in-flight scan,
// and aligns Antigravity/Claude/Copilot/OpenCode parsing rules with AITokenLedgerService.

struct AIProjectUsage: Identifiable {
    struct ModelBreakdown: Identifiable {
        let id: String
        let tool: String
        let model: String
        let tokens: Int64
        let usd: Double
    }

    let id: String
    let name: String
    let path: String?
    let totalTokens: Int64
    let inputTokens: Int64
    let outputTokens: Int64
    let cacheReadTokens: Int64
    let usd: Double
    let savedUSD: Double
    let events: Int64
    let sessionCount: Int
    let tools: [String]
    let topModels: [ModelBreakdown]
    let recentTitles: [String]
    let lastActiveDay: String
}

// Owned by MonitorStore on the main queue. Scans return a ticket to the same owner.
struct ProjectUsageRequests {
    struct Request {
        let range: TokenRange
        let generation: UInt64
        let cached: [AIProjectUsage]?
    }
    private static let lifetime: TimeInterval = 3
    private var generation: UInt64 = 0
    private var cache: [TokenRange: (ts: Date, items: [AIProjectUsage])] = [:]

    mutating func begin(_ range: TokenRange, force: Bool, now: Date) -> Request {
        // A cache hit also supersedes any outstanding scan.
        generation &+= 1
        if !force, let hit = cache[range], now.timeIntervalSince(hit.ts) < Self.lifetime {
            return Request(range: range, generation: generation, cached: hit.items)
        }
        return Request(range: range, generation: generation, cached: nil)
    }

    mutating func complete(_ request: Request, items: [AIProjectUsage], now: Date) -> Bool {
        guard request.generation == generation else { return false }
        cache[request.range] = (now, items)
        return true
    }

    mutating func clear() {
        generation &+= 1
        cache.removeAll(keepingCapacity: false)
    }
}

enum AIProjectAttributionService {
    private static let projectMarkers = [
        ".git", "package.json", "Package.swift", "Cargo.toml",
        "pyproject.toml", "go.mod", "Makefile", "CMakeLists.txt", "pom.xml"
    ]

    private static let genericFolderNames: Set<String> = [
        "home", "tmp", "temp", "var", "users", "library", "applications", "desktop", "downloads", "documents"
    ]

    private struct FileDayRecord {
        let day: String
        let model: String
        let bucket: TokenBucket
    }

    private struct CachedFileSummary {
        let mtimeNS: Int64
        let size: Int64
        let depMtimeNS: Int64
        let projectPath: String?
        let fallbackName: String
        let title: String?
        let tool: String
        let sessionKey: String
        let records: [FileDayRecord]
    }

    private struct CacheKey: Hashable {
        let path: String
        let home: String
        let tzID: String
    }

    private struct OpenCodeCacheKey: Hashable {
        let dbPath: String
        let tzID: String
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cacheGeneration: UInt64 = 0
    nonisolated(unsafe) private static var fileCache: [CacheKey: CachedFileSummary] = [:]
    nonisolated(unsafe) private static var openCodeCache: [OpenCodeCacheKey: (mtimeNS: Int64, walMtimeNS: Int64, records: [(projectPath: String?, fallbackName: String, sessionKey: String, record: FileDayRecord)])] = [:]

    static func clearCache() {
        cacheLock.lock()
        cacheGeneration &+= 1
        fileCache.removeAll(keepingCapacity: false)
        openCodeCache.removeAll(keepingCapacity: false)
        cacheLock.unlock()
    }

    private static let needleModel: [UInt8] = Array("\"MODEL\"".utf8)
    private static let needleTools: [UInt8] = Array("\"tool_calls\"".utf8)
    private static let needleAssistant: [UInt8] = Array("\"assistant\"".utf8)
    private static let needleCwd: [UInt8] = Array("\"cwd\"".utf8)
    private static let needleToken: [UInt8] = Array("token".utf8)
    private static let needleUsage: [UInt8] = Array("usage".utf8)
    private static let needleSessionMeta: [UInt8] = Array("session_meta".utf8)
    private static let pathRegex = try? NSRegularExpression(pattern: #"/Users/[^\s"'`\\;:,)\]}]+"#)

    @inline(__always)
    private static func containsNeedle(_ ptr: UnsafeRawPointer, _ len: Int, _ needle: [UInt8]) -> Bool {
        guard len >= needle.count else { return false }
        return needle.withUnsafeBytes { nPtr in
            Darwin.memmem(ptr, len, nPtr.baseAddress, needle.count) != nil
        }
    }

    private static func fileMtimeNS(_ path: String) -> Int64 {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return 0 }
        return Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
    }

    private final class MutableProject {
        let id: String
        let name: String
        let path: String?
        var input: Int64 = 0
        var output: Int64 = 0
        var cacheRead: Int64 = 0
        var cacheWrite: Int64 = 0
        var usd: Double = 0
        var savedUSD: Double = 0
        var events: Int64 = 0
        var sessionKeys: Set<String> = []
        var toolTokens: [String: Int64] = [:]
        var modelStats: [String: (tool: String, model: String, tokens: Int64, usd: Double)] = [:]
        var titleDays: [String: String] = [:]
        var lastDay: String = ""

        init(id: String, name: String, path: String?) {
            self.id = id
            self.name = name
            self.path = path
        }

        func add(
            sessionKey: String,
            day: String,
            tool: String,
            model: String,
            bucket: TokenBucket,
            title: String?
        ) {
            let tot = bucket.total
            guard tot > 0 else { return }
            let cost = AITokenLedgerService.estimateCost(bucket: bucket, model: model)
            input += bucket.input
            output += bucket.output
            cacheRead += bucket.cacheRead
            cacheWrite += (bucket.cacheWrite ?? 0)
            usd += cost.actual
            savedUSD += cost.saved
            events += bucket.events
            sessionKeys.insert(sessionKey)
            toolTokens[tool, default: 0] += tot

            let mk = "\(tool)|\(model)"
            if var cur = modelStats[mk] {
                cur.tokens += tot
                cur.usd += cost.actual
                modelStats[mk] = cur
            } else {
                modelStats[mk] = (tool, model, tot, cost.actual)
            }

            if day > lastDay && day != "unknown" {
                lastDay = day
            }
            if let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                if let prevDay = titleDays[t] {
                    if day > prevDay { titleDays[t] = day }
                } else {
                    titleDays[t] = day
                }
            }
        }

        func finalize() -> AIProjectUsage {
            let totalTok = input + output + cacheRead + cacheWrite
            let sortedTools = toolTokens.sorted { $0.value > $1.value }.map(\.key)
            let sortedModels = modelStats.values
                .sorted { $0.tokens > $1.tokens }
                .prefix(4)
                .map { AIProjectUsage.ModelBreakdown(id: "\($0.tool)|\($0.model)", tool: $0.tool, model: $0.model, tokens: $0.tokens, usd: $0.usd) }
            let sortedTitles = titleDays
                .sorted { $0.value > $1.value }
                .prefix(3)
                .map(\.key)
            return AIProjectUsage(
                id: id,
                name: name,
                path: path,
                totalTokens: totalTok,
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                usd: usd,
                savedUSD: savedUSD,
                events: events,
                sessionCount: sessionKeys.count,
                tools: sortedTools,
                topModels: sortedModels,
                recentTitles: sortedTitles,
                lastActiveDay: lastDay
            )
        }
    }

    static func scan(
        range: TokenRange,
        home: String = NSHomeDirectory(),
        timeZone: TimeZone = .current
    ) -> [AIProjectUsage] {
        cacheLock.lock()
        let startGen = cacheGeneration
        cacheLock.unlock()

        let stdHome = (home as NSString).standardizingPath
        let tzID = timeZone.identifier
        let now = Date()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let df = DateFormatter()
        df.calendar = cal
        df.timeZone = timeZone
        df.dateFormat = "yyyy-MM-dd"

        let todayStr = df.string(from: now)
        let minDay: String?
        let minMtime: TimeInterval?
        switch range {
        case .today:
            minDay = todayStr
            minMtime = cal.startOfDay(for: now).timeIntervalSince1970 - 3600
        case .d7:
            let d = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: now)) ?? now
            minDay = df.string(from: d)
            minMtime = d.timeIntervalSince1970 - 3600
        case .d30:
            let d = cal.date(byAdding: .day, value: -29, to: cal.startOfDay(for: now)) ?? now
            minDay = df.string(from: d)
            minMtime = d.timeIntervalSince1970 - 3600
        case .all:
            minDay = nil
            minMtime = nil
        }

        let dayMatches: (String) -> Bool = { day in
            guard let minDay else { return true }
            if range == .today { return day == todayStr }
            return day >= minDay && day != "unknown"
        }

        enum SourceKind { case antigravity, copilot, claude, codex }
        struct Candidate {
            let kind: SourceKind
            let path: String
            let mtimeNS: Int64
            let size: Int64
            let depMtimeNS: Int64
        }

        var candidates: [Candidate] = []
        let agyRoots = [
            "\(stdHome)/Library/Application Support/orca/agy-sessions",
            "\(stdHome)/.gemini/antigravity/brain",
            "\(stdHome)/.gemini/antigravity-cli/brain"
        ]

        func probeBrainDir(_ brainDir: String, summaryDBMtime: Int64) {
            guard let dp = Darwin.opendir(brainDir) else { return }
            defer { Darwin.closedir(dp) }
            while let ep = Darwin.readdir(dp) {
                var entry = ep.pointee
                let conv = withUnsafePointer(to: &entry.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.d_namlen) + 1) { String(cString: $0) }
                }
                if conv.hasPrefix(".") { continue }
                let logPath = "\(brainDir)/\(conv)/.system_generated/logs/transcript.jsonl"
                var st = stat()
                if Darwin.lstat(logPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                    if let minMtime, Double(st.st_mtimespec.tv_sec) < minMtime { continue }
                    let mns = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
                    candidates.append(Candidate(kind: .antigravity, path: logPath, mtimeNS: mns, size: st.st_size, depMtimeNS: summaryDBMtime))
                }
            }
        }

        if let dp = Darwin.opendir(agyRoots[0]) {
            defer { Darwin.closedir(dp) }
            while let ep = Darwin.readdir(dp) {
                var entry = ep.pointee
                let sess = withUnsafePointer(to: &entry.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.d_namlen) + 1) { String(cString: $0) }
                }
                if sess.hasPrefix(".") { continue }
                let sessPath = "\(agyRoots[0])/\(sess)"
                let dbMtime = max(
                    fileMtimeNS("\(sessPath)/conversation_summaries.db"),
                    fileMtimeNS("\(sessPath)/conversation_summaries.db-wal")
                )
                probeBrainDir("\(sessPath)/brain", summaryDBMtime: dbMtime)
            }
        }
        probeBrainDir(agyRoots[1], summaryDBMtime: 0)
        probeBrainDir(agyRoots[2], summaryDBMtime: 0)

        walkFiles(root: "\(stdHome)/.copilot/session-state", maxDepth: 4) { path, st in
            guard path.hasSuffix(".jsonl") else { return }
            if let minMtime, Double(st.st_mtimespec.tv_sec) < minMtime { return }
            let mns = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
            let yamlMtime = fileMtimeNS("\((path as NSString).deletingLastPathComponent)/workspace.yaml")
            candidates.append(Candidate(kind: .copilot, path: path, mtimeNS: mns, size: st.st_size, depMtimeNS: yamlMtime))
        }
        walkFiles(root: "\(stdHome)/.claude/projects", maxDepth: 4) { path, st in
            guard path.hasSuffix(".jsonl") else { return }
            if let minMtime, Double(st.st_mtimespec.tv_sec) < minMtime { return }
            let mns = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
            candidates.append(Candidate(kind: .claude, path: path, mtimeNS: mns, size: st.st_size, depMtimeNS: 0))
        }
        for r in ["\(stdHome)/.codex/sessions", "\(stdHome)/.codex/archived_sessions"] {
            walkFiles(root: r, maxDepth: 5) { path, st in
                guard path.hasSuffix(".jsonl") else { return }
                if let minMtime, Double(st.st_mtimespec.tv_sec) < minMtime { return }
                let mns = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
                candidates.append(Candidate(kind: .codex, path: path, mtimeNS: mns, size: st.st_size, depMtimeNS: 0))
            }
        }

        // Partition cache hits vs misses (keyed by path + home + tz + mtimeNS + size + depMtimeNS)
        var cachedHits: [CachedFileSummary] = []
        var misses: [Candidate] = []
        cachedHits.reserveCapacity(candidates.count)

        cacheLock.lock()
        for c in candidates {
            let key = CacheKey(path: c.path, home: stdHome, tzID: tzID)
            if let hit = fileCache[key],
               hit.mtimeNS == c.mtimeNS && hit.size == c.size && hit.depMtimeNS == c.depMtimeNS {
                cachedHits.append(hit)
            } else {
                misses.append(c)
            }
        }
        cacheLock.unlock()

        if !misses.isEmpty {
            var agySummaries: [String: (workspace: String?, title: String?)] = [:]
            if misses.contains(where: { $0.kind == .antigravity }) {
                let fm = FileManager.default
                let orcaAgy = agyRoots[0]
                if let subs = try? fm.contentsOfDirectory(atPath: orcaAgy) {
                    for sub in subs where !sub.hasPrefix(".") {
                        let dbp = "\(orcaAgy)/\(sub)/conversation_summaries.db"
                        if fm.fileExists(atPath: dbp) {
                            for (k, v) in loadAntigravitySummaries(dbPath: dbp) {
                                agySummaries[k] = v
                            }
                        }
                    }
                }
            }

            let missCount = misses.count
            let slotResults = UnsafeMutablePointer<CachedFileSummary?>.allocate(capacity: missCount)
            slotResults.initialize(repeating: nil, count: missCount)
            defer {
                slotResults.deinitialize(count: missCount)
                slotResults.deallocate()
            }

            let summariesSnapshot = agySummaries
            DispatchQueue.concurrentPerform(iterations: missCount) { idx in
                let c = misses[idx]
                autoreleasepool {
                    let localDF = DateFormatter()
                    var localCal = Calendar(identifier: .gregorian)
                    localCal.timeZone = timeZone
                    localDF.calendar = localCal
                    localDF.timeZone = timeZone
                    localDF.dateFormat = "yyyy-MM-dd"
                    let isoWithFrac = ISO8601DateFormatter()
                    isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    let isoBasic = ISO8601DateFormatter()
                    isoBasic.formatOptions = [.withInternetDateTime]

                    let parseDay: (String?) -> String = { raw in
                        guard let raw, !raw.isEmpty else { return "unknown" }
                        if let d = isoWithFrac.date(from: raw) ?? isoBasic.date(from: raw) {
                            return localDF.string(from: d)
                        }
                        return raw.count >= 10 ? String(raw.prefix(10)) : "unknown"
                    }

                    switch c.kind {
                    case .antigravity:
                        slotResults[idx] = parseAntigravityFile(
                            path: c.path, mtimeNS: c.mtimeNS, size: c.size, depMtimeNS: c.depMtimeNS,
                            home: stdHome, summaryMap: summariesSnapshot, parseISODay: parseDay
                        )
                    case .copilot:
                        slotResults[idx] = parseCopilotFile(
                            path: c.path, mtimeNS: c.mtimeNS, size: c.size, depMtimeNS: c.depMtimeNS,
                            home: stdHome, parseISODay: parseDay
                        )
                    case .claude:
                        slotResults[idx] = parseClaudeFile(
                            path: c.path, mtimeNS: c.mtimeNS, size: c.size, depMtimeNS: c.depMtimeNS,
                            home: stdHome, parseISODay: parseDay
                        )
                    case .codex:
                        slotResults[idx] = parseCodexFile(
                            path: c.path, mtimeNS: c.mtimeNS, size: c.size, depMtimeNS: c.depMtimeNS,
                            home: stdHome, parseISODay: parseDay
                        )
                    }
                }
            }

            // Guard cache write-back with cacheGeneration so panel-hide `clearCache()` is never undone!
            cacheLock.lock()
            let canWriteCache = (cacheGeneration == startGen)
            if canWriteCache && fileCache.count > 512 {
                fileCache.removeAll(keepingCapacity: true)
            }
            for i in 0..<missCount {
                if let parsed = slotResults[i] {
                    if canWriteCache {
                        fileCache[CacheKey(path: misses[i].path, home: stdHome, tzID: tzID)] = parsed
                    }
                    cachedHits.append(parsed)
                }
            }
            cacheLock.unlock()
        }

        // Aggregate matched summaries into project buckets
        var projects: [String: MutableProject] = [:]
        func bucketFor(_ projectPath: String?, _ fallbackName: String) -> MutableProject {
            if let rawPath = projectPath, !rawPath.isEmpty {
                let norm = (rawPath as NSString).standardizingPath
                let name = (norm as NSString).lastPathComponent
                let displayName = name.isEmpty ? fallbackName : name
                if let existing = projects[norm] { return existing }
                let created = MutableProject(id: norm, name: displayName, path: norm)
                projects[norm] = created
                return created
            }
            let key = "__virtual__:\(fallbackName)"
            if let existing = projects[key] { return existing }
            let created = MutableProject(id: key, name: fallbackName, path: nil)
            projects[key] = created
            return created
        }

        for summary in cachedHits {
            var proj: MutableProject?
            for rec in summary.records where dayMatches(rec.day) {
                let target = proj ?? {
                    let p = bucketFor(summary.projectPath, summary.fallbackName)
                    proj = p
                    return p
                }()
                target.add(
                    sessionKey: summary.sessionKey,
                    day: rec.day,
                    tool: summary.tool,
                    model: rec.model,
                    bucket: rec.bucket,
                    title: summary.title
                )
            }
        }

        for item in loadOpenCodeRecords(home: stdHome, tzID: tzID, df: df, startGen: startGen) where dayMatches(item.record.day) {
            let proj = bucketFor(item.projectPath, item.fallbackName)
            proj.add(
                sessionKey: item.sessionKey,
                day: item.record.day,
                tool: "opencode",
                model: item.record.model,
                bucket: item.record.bucket,
                title: nil
            )
        }

        return projects.values
            .map { $0.finalize() }
            .filter { $0.totalTokens > 0 }
            .sorted {
                if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
                return $0.usd > $1.usd
            }
    }

    // MARK: - Project Path Inference Helpers

    private static func isScratchOrInternal(_ path: String) -> Bool {
        let low = path.lowercased()
        return low.contains("/chat-scratch/")
            || low.contains("/.system_generated/")
            || low.contains("/agy-sessions/")
            || low.contains("/.gemini/")
            || low.hasPrefix("/tmp/")
            || low == "/tmp"
            || low.hasPrefix("/private/tmp/")
    }

    private static func isGenericWorkspace(_ path: String, home: String) -> Bool {
        let std = (path as NSString).standardizingPath
        let stdHome = (home as NSString).standardizingPath
        if std == stdHome || std == "/" { return true }
        if isScratchOrInternal(std) { return true }
        let last = (std as NSString).lastPathComponent.lowercased()
        return genericFolderNames.contains(last)
    }

    static func inferProjectRoot(fromFileOrDir rawPath: String, home: String, fm: FileManager = .default) -> String? {
        let std = (rawPath as NSString).standardizingPath
        guard std.hasPrefix("/"), !isScratchOrInternal(std) else { return nil }
        let stdHome = (home as NSString).standardizingPath

        var cur = std
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: cur, isDirectory: &isDir) {
            if !isDir.boolValue {
                cur = (cur as NSString).deletingLastPathComponent
            }
        } else {
            // If path doesn't exist on disk, only trim last component when it looks like a file with extension
            if !(cur as NSString).pathExtension.isEmpty {
                cur = (cur as NSString).deletingLastPathComponent
            }
        }

        var probe = cur
        var bestUnderProjectsRoot: String?
        for _ in 0..<8 {
            if probe == "/" || probe == stdHome || probe.isEmpty { break }
            let parent = (probe as NSString).deletingLastPathComponent
            let parentBase = (parent as NSString).lastPathComponent.lowercased()
            if ["projects", "code", "dev", "workspace", "workspaces", "repos", "src", "github"].contains(parentBase) {
                if !isGenericWorkspace(probe, home: home) {
                    bestUnderProjectsRoot = probe
                }
            }
            for marker in projectMarkers {
                if fm.fileExists(atPath: "\(probe)/\(marker)") {
                    if !isGenericWorkspace(probe, home: home) {
                        return probe
                    }
                }
            }
            if parent == probe { break }
            probe = parent
        }
        if let bestUnderProjectsRoot { return bestUnderProjectsRoot }
        if !isGenericWorkspace(cur, home: home), cur.hasPrefix(stdHome + "/") {
            return cur
        }
        return nil
    }

    private static func parseWorkspaceURI(_ uri: String) -> String? {
        if uri.hasPrefix("file://") {
            let trimmed = String(uri.dropFirst("file://".count))
            return trimmed.removingPercentEncoding ?? trimmed
        }
        return uri.hasPrefix("/") ? uri : nil
    }

    // MARK: - Antigravity Parser (step_index ?? 0 matches AITokenLedgerService)

    private static func loadAntigravitySummaries(dbPath: String) -> [String: (workspace: String?, title: String?)] {
        var out: [String: (String?, String?)] = [:]
        guard FileManager.default.fileExists(atPath: dbPath) else { return out }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            return out
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 300)

        let sql = "SELECT conversation_id, workspace_uris, title FROM conversation_summaries;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return out }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idPtr = sqlite3_column_text(stmt, 0) else { continue }
            let cid = String(cString: idPtr)
            let urisRaw = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let title = sqlite3_column_text(stmt, 2).map { String(cString: $0) }

            var bestWS: String?
            if let data = urisRaw.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [String] {
                let paths = arr.compactMap(parseWorkspaceURI)
                bestWS = paths.first { !isScratchOrInternal($0) } ?? paths.first
            }
            out[cid] = (bestWS, title)
        }
        return out
    }

    private static func parseAntigravityFile(
        path: String,
        mtimeNS: Int64,
        size: Int64,
        depMtimeNS: Int64,
        home: String,
        summaryMap: [String: (workspace: String?, title: String?)],
        parseISODay: (String?) -> String
    ) -> CachedFileSummary? {
        struct AgyLine: Decodable {
            let step_index: Int?
            let source: String?
            let created_at: String?
            let model: String?
            let input_tokens: Int64?
            let output_tokens: Int64?
            let cache_read_tokens: Int64?
            let cache_write_tokens: Int64?
        }

        let fm = FileManager.default
        let dec = JSONDecoder()

        let comps = path.split(separator: "/").map(String.init)
        let convID: String
        if let brainIdx = comps.firstIndex(of: "brain"), brainIdx + 1 < comps.count {
            convID = comps[brainIdx + 1]
        } else {
            convID = (path as NSString).deletingLastPathComponent
        }

        let meta = summaryMap[convID]
        var stepBuckets: [Int: FileDayRecord] = [:]
        var projectVotes: [String: Int] = [:]
        var totalVoteCount = 0

        let opened = forEachLineRaw(in: path) { ptr, len in
            let hasModel = containsNeedle(ptr, len, needleModel)
            let needsVote = totalVoteCount < 6 && containsNeedle(ptr, len, needleTools)
            guard hasModel || needsVote else { return }

            autoreleasepool {
                let lineData = Data(bytes: ptr, count: len)
                if needsVote, let regex = pathRegex, let text = String(data: lineData, encoding: .utf8) {
                    let ns = text as NSString
                    let matches = regex.matches(in: text, range: NSRange(location: 0, length: min(ns.length, 4096)))
                    for m in matches.prefix(5) {
                        let candidate = ns.substring(with: m.range)
                        if let root = inferProjectRoot(fromFileOrDir: candidate, home: home, fm: fm) {
                            projectVotes[root, default: 0] += 1
                            totalVoteCount += 1
                        }
                    }
                }

                guard hasModel, let rec = try? dec.decode(AgyLine.self, from: lineData), rec.source == "MODEL" else { return }
                let inp = rec.input_tokens ?? 0
                let out = rec.output_tokens ?? 0
                let cr = rec.cache_read_tokens ?? 0
                let cw = rec.cache_write_tokens ?? 0
                guard inp > 0 || out > 0 || cr > 0 || cw > 0 else { return }
                let day = parseISODay(rec.created_at)
                let mdl = (rec.model?.isEmpty == false) ? rec.model! : "antigravity-default"
                let b = TokenBucket(input: inp, output: out, cacheRead: cr, cacheWrite: cw, events: 1)
                stepBuckets[rec.step_index ?? 0] = FileDayRecord(day: day, model: mdl, bucket: b)
            }
        }
        guard opened else { return nil }

        let metaRoot = meta?.workspace.flatMap { inferProjectRoot(fromFileOrDir: $0, home: home, fm: fm) }
        let votedProject = projectVotes.max(by: { $0.value < $1.value })?.key
        let chosenPath = metaRoot ?? votedProject

        return CachedFileSummary(
            mtimeNS: mtimeNS,
            size: size,
            depMtimeNS: depMtimeNS,
            projectPath: chosenPath,
            fallbackName: L("未归类会话", "General Chats"),
            title: meta?.title,
            tool: "antigravity",
            sessionKey: "agy:\(convID)",
            records: compactDayRecords(Array(stepBuckets.values))
        )
    }

    // MARK: - Copilot Parser (matches AITokenLedgerService first-seen legacy vs usage_record precedence)

    private static func parseCopilotFile(
        path: String,
        mtimeNS: Int64,
        size: Int64,
        depMtimeNS: Int64,
        home: String,
        parseISODay: (String?) -> String
    ) -> CachedFileSummary? {
        struct CopEntry: Decodable {
            struct Metric: Decodable {
                struct U: Decodable {
                    let inputTokens: Int64?
                    let outputTokens: Int64?
                    let cacheReadTokens: Int64?
                    let cacheWriteTokens: Int64?
                }
                let usage: U?
            }
            struct D: Decodable {
                struct UsageRecord: Decodable {
                    let model: String?
                    let inputTokens: Int64?
                    let outputTokens: Int64?
                    let cacheReadTokens: Int64?
                    let cacheWriteTokens: Int64?
                    let reasoningTokens: Int64?
                }
                let cwd: String?
                let model: String?
                let inputTokens: Int64?
                let outputTokens: Int64?
                let cacheReadTokens: Int64?
                let cacheWriteTokens: Int64?
                let modelMetrics: [String: Metric]?
                let usage: UsageRecord?
            }
            let id: String?
            let type: String?
            let timestamp: String?
            let data: D?
        }

        let fm = FileManager.default
        let dec = JSONDecoder()
        let dir = (path as NSString).deletingLastPathComponent
        let yamlPath = "\(dir)/workspace.yaml"
        var cwd: String?
        var title: String?
        if let yaml = try? String(contentsOfFile: yamlPath, encoding: .utf8) {
            for line in yaml.split(separator: "\n") {
                let s = line.trimmingCharacters(in: .whitespaces)
                if s.hasPrefix("cwd:") {
                    cwd = s.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                } else if s.hasPrefix("name:") {
                    title = s.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                }
            }
        }

        var seenIDs = Set<String>()
        var sawUsageRecord = false
        var sawLegacy = false
        var sawAssistant = false
        var records: [FileDayRecord] = []

        let opened = forEachLineRaw(in: path) { ptr, len in
            let interesting = containsNeedle(ptr, len, needleUsage)
                || containsNeedle(ptr, len, needleToken)
                || (cwd == nil && containsNeedle(ptr, len, needleCwd))
            guard interesting else { return }
            autoreleasepool {
                let lineData = Data(bytes: ptr, count: len)
                guard let rec = try? dec.decode(CopEntry.self, from: lineData), let d = rec.data else { return }
                if rec.type == "session.context_changed", let c = d.cwd, !c.isEmpty, cwd == nil {
                    cwd = c
                }
                if let id = rec.id, !id.isEmpty, !seenIDs.insert(id).inserted { return }
                let day = parseISODay(rec.timestamp)

                if rec.type == "session.usage_record", let u = d.usage {
                    guard rec.id?.isEmpty == false, !sawLegacy, let model = u.model, !model.isEmpty else { return }
                    let cr = max(0, u.cacheReadTokens ?? 0), cw = max(0, u.cacheWriteTokens ?? 0)
                    let totalIn = max(0, u.inputTokens ?? 0)
                    guard cr <= totalIn, cw <= totalIn - cr else { return }
                    let inp = totalIn - cr - cw, out = max(0, u.outputTokens ?? 0)
                    if inp > 0 || out > 0 || cr > 0 || cw > 0 {
                        sawUsageRecord = true
                        records.append(FileDayRecord(day: day, model: model, bucket: TokenBucket(input: inp, output: out, reasoningOutput: u.reasoningTokens, cacheRead: cr, cacheWrite: cw, events: 1)))
                    }
                } else if rec.type == "assistant.usage" {
                    guard !sawUsageRecord else { return }
                    let inp = d.inputTokens ?? 0, out = d.outputTokens ?? 0, cr = d.cacheReadTokens ?? 0, cw = d.cacheWriteTokens ?? 0
                    if inp > 0 || out > 0 || cr > 0 || cw > 0 {
                        sawLegacy = true
                        sawAssistant = true
                        records.append(FileDayRecord(day: day, model: d.model ?? "copilot-default", bucket: TokenBucket(input: inp, output: out, cacheRead: cr, cacheWrite: cw, events: 1)))
                    }
                } else if rec.type == "session.shutdown", let mm = d.modelMetrics {
                    guard !sawUsageRecord, !sawAssistant else { return }
                    sawLegacy = true
                    for (mdl, m) in mm {
                        guard let u = m.usage else { continue }
                        let inp = u.inputTokens ?? 0, out = u.outputTokens ?? 0, cr = u.cacheReadTokens ?? 0, cw = u.cacheWriteTokens ?? 0
                        if inp > 0 || out > 0 || cr > 0 || cw > 0 {
                            records.append(FileDayRecord(day: day, model: mdl, bucket: TokenBucket(input: inp, output: out, cacheRead: cr, cacheWrite: cw, events: 1)))
                        }
                    }
                }
            }
        }
        guard opened else { return nil }

        // Never fall back to raw /tmp or home cwd when inferProjectRoot rejects it!
        let resolved = cwd.flatMap { inferProjectRoot(fromFileOrDir: $0, home: home, fm: fm) }
        return CachedFileSummary(
            mtimeNS: mtimeNS,
            size: size,
            depMtimeNS: depMtimeNS,
            projectPath: resolved,
            fallbackName: "Copilot",
            title: title,
            tool: "copilot",
            sessionKey: "cop:\(path)",
            records: compactDayRecords(records)
        )
    }

    // MARK: - Claude Code Parser (skips <synthetic> zero-IO matching AITokenLedgerService)

    private static func parseClaudeFile(
        path: String,
        mtimeNS: Int64,
        size: Int64,
        depMtimeNS: Int64,
        home: String,
        parseISODay: (String?) -> String
    ) -> CachedFileSummary? {
        struct ClaudeLine: Decodable {
            struct Msg: Decodable {
                struct U: Decodable {
                    let input_tokens: Int64?
                    let output_tokens: Int64?
                    let cache_read_input_tokens: Int64?
                    let cache_creation_input_tokens: Int64?
                }
                let id: String?
                let model: String?
                let usage: U?
            }
            let type: String?
            let cwd: String?
            let timestamp: String?
            let requestId: String?
            let message: Msg?
        }

        let fm = FileManager.default
        let dec = JSONDecoder()
        var cwd: String?
        var byReq: [String: FileDayRecord] = [:]
        var anonIdx = 0

        let opened = forEachLineRaw(in: path) { ptr, len in
            guard containsNeedle(ptr, len, needleAssistant) || (cwd == nil && containsNeedle(ptr, len, needleCwd)) else { return }
            autoreleasepool {
                let lineData = Data(bytes: ptr, count: len)
                guard let rec = try? dec.decode(ClaudeLine.self, from: lineData) else { return }
                if cwd == nil, let c = rec.cwd, !c.isEmpty { cwd = c }
                guard rec.type == "assistant", let msg = rec.message, let u = msg.usage else { return }
                let inp = u.input_tokens ?? 0, out = u.output_tokens ?? 0
                let cr = u.cache_read_input_tokens ?? 0, cw = u.cache_creation_input_tokens ?? 0
                if msg.model == "<synthetic>" && inp == 0 && out == 0 { return }
                guard inp > 0 || out > 0 || cr > 0 || cw > 0 else { return }
                let day = parseISODay(rec.timestamp)
                let mdl = (msg.model?.isEmpty == false) ? msg.model! : "claude-unknown"
                let reqID = (rec.requestId?.isEmpty == false) ? rec.requestId! : (msg.id ?? "anon:\(anonIdx)")
                anonIdx += 1
                byReq[reqID] = FileDayRecord(day: day, model: mdl, bucket: TokenBucket(input: inp, output: out, cacheRead: cr, cacheWrite: cw, events: 1))
            }
        }
        guard opened else { return nil }

        let resolved = cwd.flatMap { inferProjectRoot(fromFileOrDir: $0, home: home, fm: fm) }
        return CachedFileSummary(
            mtimeNS: mtimeNS,
            size: size,
            depMtimeNS: depMtimeNS,
            projectPath: resolved,
            fallbackName: "Claude",
            title: nil,
            tool: "claude",
            sessionKey: "claude:\(path)",
            records: compactDayRecords(Array(byReq.values))
        )
    }

    // MARK: - Codex Parser

    private static func parseCodexFile(
        path: String,
        mtimeNS: Int64,
        size: Int64,
        depMtimeNS: Int64,
        home: String,
        parseISODay: (String?) -> String
    ) -> CachedFileSummary? {
        struct CodexLine: Decodable {
            struct PL: Decodable {
                struct Info: Decodable {
                    struct Tot: Decodable { let total_tokens: Int64? }
                    struct Last: Decodable {
                        let input_tokens: Int64?
                        let cached_input_tokens: Int64?
                        let cache_write_input_tokens: Int64?
                        let output_tokens: Int64?
                        let reasoning_output_tokens: Int64?
                        let total_tokens: Int64?
                    }
                    let total_token_usage: Tot?
                    let last_token_usage: Last?
                }
                let type: String?
                let cwd: String?
                let model: String?
                let info: Info?
            }
            let type: String?
            let timestamp: String?
            let payload: PL?
        }

        let fm = FileManager.default
        let dec = JSONDecoder()
        var cwd: String?
        var lastModel = "codex-default"
        var lastTotal: Int64 = 0
        var records: [FileDayRecord] = []

        let opened = forEachLineRaw(in: path) { ptr, len in
            guard containsNeedle(ptr, len, needleToken) || (cwd == nil && containsNeedle(ptr, len, needleSessionMeta)) else { return }
            autoreleasepool {
                let lineData = Data(bytes: ptr, count: len)
                guard let rec = try? dec.decode(CodexLine.self, from: lineData), let pl = rec.payload else { return }
                if rec.type == "session_meta", let c = pl.cwd, !c.isEmpty { cwd = c }
                if let m = pl.model, !m.isEmpty { lastModel = m }
                guard rec.type == "event_msg", pl.type == "token_count", let info = pl.info, let u = info.last_token_usage else { return }
                if let tot = info.total_token_usage?.total_tokens, tot > 0 {
                    if tot <= lastTotal { return }
                    lastTotal = tot
                }
                let day = parseISODay(rec.timestamp)
                let cached = u.cached_input_tokens ?? 0
                var uncached = u.input_tokens ?? 0
                if cached > 0 && uncached >= cached { uncached -= cached }
                let out = u.output_tokens ?? 0, cw = u.cache_write_input_tokens ?? 0
                if uncached == 0 && out == 0 && cached == 0 && cw == 0 {
                    guard let tt = u.total_tokens, tt > 0 else { return }
                    uncached = tt
                }
                records.append(FileDayRecord(day: day, model: lastModel, bucket: TokenBucket(input: uncached, output: out, reasoningOutput: u.reasoning_output_tokens, cacheRead: cached, cacheWrite: cw, events: 1)))
            }
        }
        guard opened else { return nil }

        let resolved = cwd.flatMap { inferProjectRoot(fromFileOrDir: $0, home: home, fm: fm) }
        return CachedFileSummary(
            mtimeNS: mtimeNS,
            size: size,
            depMtimeNS: depMtimeNS,
            projectPath: resolved,
            fallbackName: "Codex",
            title: nil,
            tool: "codex",
            sessionKey: "codex:\(path)",
            records: compactDayRecords(records)
        )
    }

    private static func compactDayRecords(_ raw: [FileDayRecord]) -> [FileDayRecord] {
        var map: [String: FileDayRecord] = [:]
        for r in raw {
            let key = "\(r.day)|\(r.model)"
            if let ex = map[key] {
                let merged = TokenBucket(
                    input: ex.bucket.input + r.bucket.input,
                    output: ex.bucket.output + r.bucket.output,
                    reasoningOutput: (ex.bucket.reasoningOutput ?? 0) + (r.bucket.reasoningOutput ?? 0),
                    cacheRead: ex.bucket.cacheRead + r.bucket.cacheRead,
                    cacheWrite: (ex.bucket.cacheWrite ?? 0) + (r.bucket.cacheWrite ?? 0),
                    events: ex.bucket.events + r.bucket.events
                )
                map[key] = FileDayRecord(day: r.day, model: r.model, bucket: merged)
            } else {
                map[key] = r
            }
        }
        return Array(map.values)
    }

    // MARK: - OpenCode SQLite (WAL-aware read-only, schema-probed, only caches on SQLITE_DONE)

    private static func sqliteHasColumn(_ db: OpaquePointer, table: String, column: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let namePtr = sqlite3_column_text(stmt, 1), String(cString: namePtr) == column {
                return true
            }
        }
        return false
    }

    private static func loadOpenCodeRecords(
        home: String,
        tzID: String,
        df: DateFormatter,
        startGen: UInt64
    ) -> [(projectPath: String?, fallbackName: String, sessionKey: String, record: FileDayRecord)] {
        let dbPath = "\(home)/.local/share/opencode/opencode.db"
        let mns = fileMtimeNS(dbPath)
        guard mns > 0 else { return [] }
        let walMns = fileMtimeNS("\(dbPath)-wal")
        let cacheKey = OpenCodeCacheKey(dbPath: dbPath, tzID: tzID)

        cacheLock.lock()
        if let cached = openCodeCache[cacheKey], cached.mtimeNS == mns && cached.walMtimeNS == walMns {
            cacheLock.unlock()
            return cached.records
        }
        cacheLock.unlock()

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 400)

        let hasSessionV2 = sqliteHasColumn(db, table: "session_v2", column: "id")
        let hasProjectTable = sqliteHasColumn(db, table: "project", column: "worktree")
        let hasSessionDir = hasSessionV2 && sqliteHasColumn(db, table: "session_v2", column: "directory")

        let sql: String
        if hasSessionV2 && hasProjectTable && hasSessionDir {
            sql = """
            SELECT m.session_id, m.time_created, m.data, COALESCE(NULLIF(p.worktree, ''), s.directory), p.name
            FROM session_message m
            LEFT JOIN session_v2 s ON m.session_id = s.id
            LEFT JOIN project p ON s.project_id = p.id
            WHERE m.data LIKE '%tokens%';
            """
        } else if hasSessionV2 && hasProjectTable {
            sql = """
            SELECT m.session_id, m.time_created, m.data, p.worktree, p.name
            FROM session_message m
            LEFT JOIN session_v2 s ON m.session_id = s.id
            LEFT JOIN project p ON s.project_id = p.id
            WHERE m.data LIKE '%tokens%';
            """
        } else {
            sql = "SELECT session_id, time_created, data, NULL, NULL FROM session_message WHERE data LIKE '%tokens%';"
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        struct OCMsg: Decodable {
            struct Tok: Decodable {
                struct Cache: Decodable { let read: Int64?; let write: Int64? }
                let input: Int64?
                let output: Int64?
                let reasoning: Int64?
                let cache: Cache?
            }
            let modelID: String?
            let model: String?
            let tokens: Tok?
        }

        let fm = FileManager.default
        let dec = JSONDecoder()
        var out: [(String?, String, String, FileDayRecord)] = []
        var stepRC: Int32 = SQLITE_OK

        while true {
            stepRC = sqlite3_step(stmt)
            if stepRC != SQLITE_ROW { break }
            let sid = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "oc"
            let tsRaw = sqlite3_column_int64(stmt, 1)
            guard let cPtr = sqlite3_column_text(stmt, 2) else { continue }
            let len = Int(sqlite3_column_bytes(stmt, 2))
            guard len > 2 else { continue }
            let rawWorktree = sqlite3_column_text(stmt, 3).map { String(cString: $0) }
            let pName = sqlite3_column_text(stmt, 4).map { String(cString: $0) }

            autoreleasepool {
                let data = Data(bytes: cPtr, count: len)
                guard let msg = try? dec.decode(OCMsg.self, from: data), let t = msg.tokens else { return }
                let inp = t.input ?? 0, outTok = t.output ?? 0, cr = t.cache?.read ?? 0, cw = t.cache?.write ?? 0
                guard inp > 0 || outTok > 0 || cr > 0 || cw > 0 else { return }

                var day = "unknown"
                if tsRaw > 0 {
                    let sec = tsRaw > 1_000_000_000_000 ? Double(tsRaw) / 1000.0 : Double(tsRaw)
                    day = df.string(from: Date(timeIntervalSince1970: sec))
                }
                let mdl = msg.modelID ?? msg.model ?? "opencode-default"
                let resolved = rawWorktree.flatMap { inferProjectRoot(fromFileOrDir: $0, home: home, fm: fm) }
                out.append((
                    resolved,
                    (pName?.isEmpty == false) ? pName! : "OpenCode",
                    "oc:\(sid)",
                    FileDayRecord(day: day, model: mdl, bucket: TokenBucket(input: inp, output: outTok, reasoningOutput: t.reasoning, cacheRead: cr, cacheWrite: cw, events: 1))
                ))
            }
        }

        // Only cache on clean SQLITE_DONE + matching cacheGeneration
        if stepRC == SQLITE_DONE {
            cacheLock.lock()
            if cacheGeneration == startGen {
                openCodeCache[cacheKey] = (mns, walMns, out)
            }
            cacheLock.unlock()
        }
        return out
    }

    // MARK: - Low-Level Zero-Allocation POSIX Walk & Line Scanner

    private static func walkFiles(root: String, maxDepth: Int, depth: Int = 0, onFile: (String, stat) -> Void) {
        guard depth <= maxDepth, let dp = Darwin.opendir(root) else { return }
        defer { Darwin.closedir(dp) }
        while let ep = Darwin.readdir(dp) {
            var entry = ep.pointee
            let name = withUnsafePointer(to: &entry.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || name == "node_modules" || name == ".git" { continue }
            let full = "\(root)/\(name)"
            if entry.d_type == DT_DIR {
                if depth < maxDepth {
                    walkFiles(root: full, maxDepth: maxDepth, depth: depth + 1, onFile: onFile)
                }
            } else {
                var st = stat()
                if Darwin.lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                    onFile(full, st)
                }
            }
        }
    }

    @discardableResult
    private static func forEachLineRaw(in path: String, body: (UnsafeRawPointer, Int) -> Void) -> Bool {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var carry = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            chunk.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                let bytesPtr = base.assumingMemoryBound(to: UInt8.self)
                var start = 0
                while start < n {
                    guard let nlRaw = Darwin.memchr(base.advanced(by: start), 0x0A, n - start) else {
                        carry.append(contentsOf: UnsafeBufferPointer(start: bytesPtr.advanced(by: start), count: n - start))
                        if carry.count > 4 * 1024 * 1024 { carry.removeAll(keepingCapacity: false) }
                        break
                    }
                    let nlIdx = base.distance(to: nlRaw)
                    let len = nlIdx - start
                    if carry.isEmpty {
                        if len > 2 && len <= 4 * 1024 * 1024 {
                            body(base.advanced(by: start), len)
                        }
                    } else {
                        if len > 0 {
                            carry.append(contentsOf: UnsafeBufferPointer(start: bytesPtr.advanced(by: start), count: len))
                        }
                        if carry.count > 2 && carry.count <= 4 * 1024 * 1024 {
                            carry.withUnsafeBytes { cRaw in
                                if let cBase = cRaw.baseAddress {
                                    body(cBase, carry.count)
                                }
                            }
                        }
                        carry.removeAll(keepingCapacity: true)
                    }
                    start = nlIdx + 1
                }
            }
        }
        if carry.count > 2 && carry.count <= 4 * 1024 * 1024 {
            carry.withUnsafeBytes { cRaw in
                if let cBase = cRaw.baseAddress {
                    body(cBase, carry.count)
                }
            }
        }
        return true
    }
}
