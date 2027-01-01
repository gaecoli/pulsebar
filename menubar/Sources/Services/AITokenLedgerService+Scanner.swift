import Foundation
import SQLite3

extension AITokenLedgerService {
    private static let copilotMigrationMarker = "pulsebar:copilot-usage-v1"
    private static let copilotUsageMarker = "pulsebar:copilot-usage-records"
    private static let copilotLegacyMarker = "pulsebar:copilot-legacy-records"
    private static let copilotAssistantMarker = "pulsebar:copilot-assistant-usage"

    @discardableResult
    func scanIncremental() -> Bool {
        guard !ledgerRecoveryBlocked else { return false }
        let start = ProcessInfo.processInfo.systemUptime
        var anyChanged = false

        lock.lock()
        for tgt in lineTargets {
            if scanDirectoryLocked(target: tgt) {
                anyChanged = true
            }
        }
        if scanOpenCodeSQLiteLocked() {
            anyChanged = true
        }
        let elapsedMs = Int64((ProcessInfo.processInfo.systemUptime - start) * 1000.0)
        state.lastScanMs = elapsedMs
        state.lastScanAt = ISO8601DateFormatter().string(from: Date())
        if anyChanged {
            _stateDirty = true
            publishWriteStatusLocked()
        }
        lock.unlock()

        if anyChanged {
            flushState(force: false)
        }
        return anyChanged
    }

    func discoverActiveWatchFiles(maxFiles: Int) -> [String] {
        let cutoffSec = Date().addingTimeInterval(-86400).timeIntervalSince1970
        var active: [(path: String, mtime: Int)] = []
        var dirs = Set<String>()
        for tgt in lineTargets {
            var rootSt = Darwin.stat()
            guard Self.posixStat(tgt.root, &rootSt) == 0 else { continue }
            dirs.insert(tgt.root)
            walkBounded(root: tgt.root, depth: 0) { fullPath, st in
                guard fullPath.hasSuffix(tgt.suffix) else { return }
                if Double(st.st_mtimespec.tv_sec) >= cutoffSec {
                    active.append((fullPath, st.st_mtimespec.tv_sec))
                    dirs.insert((fullPath as NSString).deletingLastPathComponent)
                }
            }
        }
        active.sort { $0.mtime > $1.mtime }
        var out = active.prefix(maxFiles).map(\.path)
        for d in dirs where out.count < maxFiles + 8 {
            out.append(d)
        }
        return out
    }

    func walkBounded(root: String, depth: Int, onFile: (String, stat) -> Void) {
        guard depth <= Self.maxWalkDepth, let dp = Darwin.opendir(root) else { return }
        defer { Darwin.closedir(dp) }

        while let ep = Darwin.readdir(dp) {
            var entry = ep.pointee
            let name = withUnsafePointer(to: &entry.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            if Self.skipDirs.contains(name) { continue }

            let full = "\(root)/\(name)"
            if entry.d_type == DT_DIR {
                if depth < Self.maxWalkDepth {
                    walkBounded(root: full, depth: depth + 1, onFile: onFile)
                }
            } else if entry.d_type == DT_REG || entry.d_type == DT_UNKNOWN {
                var st = Darwin.stat()
                if Self.posixStat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                    onFile(full, st)
                }
            }
        }
    }

    func scanDirectoryLocked(target: ScanTarget) -> Bool {
        guard !ledgerRecoveryBlocked else { return false }
        var rootSt = Darwin.stat()
        guard Self.posixStat(target.root, &rootSt) == 0 else { return false }
        var changed = false
        walkBounded(root: target.root, depth: 0) { fullPath, st in
            guard fullPath.hasSuffix(target.suffix) else { return }
            if processFileLocked(path: fullPath, st: st, provider: target.provider) {
                changed = true
            }
        }
        return changed
    }

    func processFileLocked(path: String, st: stat, provider: String) -> Bool {
        guard !ledgerRecoveryBlocked else { return false }
        let dev = UInt64(bitPattern: Int64(st.st_dev))
        let ino = st.st_ino
        let size = st.st_size
        let mtimeNS = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)

        var migrated = false
        if provider == "copilot", let existing = state.files[path],
           existing.inode == ino, (existing.deviceID == nil || existing.deviceID == 0 || existing.deviceID == dev),
           existing.offset > 0, size >= existing.offset,
           existing.museSeenIDs?[Self.copilotMigrationMarker] == nil {
            migrated = migrateCopilotUsageLocked(path: path, cursor: existing)
        }

        if let existing = state.files[path],
           existing.inode == ino,
           (existing.deviceID == nil || existing.deviceID == 0 || existing.deviceID == dev),
           existing.offset == size,
           existing.lastSize == size,
           (existing.mtimeNS == nil || existing.mtimeNS == 0 || existing.mtimeNS == mtimeNS) {
            return migrated // Fast O(1) skip after migration
        }

        let fc: FileCursor
        if let ex = state.files[path],
           ex.inode == ino,
           (ex.deviceID == nil || ex.deviceID == 0 || ex.deviceID == dev),
           size >= ex.offset,
           !(ex.offset == size && (ex.mtimeNS ?? 0) != 0 && ex.mtimeNS != mtimeNS) {
            ex.deviceID = dev
            fc = ex
        } else {
            fc = FileCursor(deviceID: dev, inode: ino, mtimeNS: mtimeNS)
            if provider == "copilot" {
                _ = fc.markSeenID(Self.copilotMigrationMarker)
            }
            state.files[path] = fc
        }

        let progressed = readIncrementalLinesLocked(path: path, fc: fc, provider: provider)
        fc.lastSize = size
        fc.mtimeNS = mtimeNS
        return progressed || migrated
    }

    private func migrateCopilotUsageLocked(path: String, cursor: FileCursor) -> Bool {
        let probe = FileCursor()
        probe.museSeenIDs = cursor.museSeenIDs
        guard readIncrementalLinesLocked(path: path, fc: probe, provider: "copilot-migration-probe") else { return false }
        if probe.museSeenIDs?[Self.copilotLegacyMarker] != nil {
            _ = cursor.markSeenID(Self.copilotLegacyMarker)
            if probe.museSeenIDs?[Self.copilotAssistantMarker] != nil {
                _ = cursor.markSeenID(Self.copilotAssistantMarker)
            }
        } else {
            let replay = FileCursor()
            guard readIncrementalLinesLocked(path: path, fc: replay, provider: "copilot-migration-replay") else { return false }
            for id in (replay.museSeenIDs ?? [:]).keys {
                _ = cursor.markSeenID(id)
            }
        }
        _ = cursor.markSeenID(Self.copilotMigrationMarker)
        return true
    }

    @inline(__always)
    static func containsNeedle(_ haystack: UnsafeRawPointer, _ hayLen: Int, _ needle: [UInt8]) -> Bool {
        guard hayLen >= needle.count else { return false }
        return needle.withUnsafeBytes { nPtr in
            Darwin.memmem(haystack, hayLen, nPtr.baseAddress, needle.count) != nil
        }
    }

    static let needleToken: [UInt8] = Array("token".utf8)
    static let needleUsage: [UInt8] = Array("usage".utf8)

    func readIncrementalLinesLocked(path: String, fc: FileCursor, provider: String) -> Bool {
        let fd = Darwin.open(path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        if fc.offset > 0 {
            guard Darwin.lseek(fd, fc.offset, SEEK_SET) == fc.offset else { return false }
        }

        var carry = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        var consumed: Int64 = 0
        var progressed = false

        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }

            chunk.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                let bytesPtr = base.assumingMemoryBound(to: UInt8.self)
                var start = 0

                while start < n {
                    // Hardware-accelerated SIMD `memchr` search for '\n'
                    guard let nlRaw = Darwin.memchr(base.advanced(by: start), 0x0A, n - start) else {
                        carry.append(contentsOf: UnsafeBufferPointer(start: bytesPtr.advanced(by: start), count: n - start))
                        if carry.count > 8 * 1024 * 1024 {
                            consumed += Int64(carry.count)
                            carry.removeAll(keepingCapacity: false)
                        }
                        break
                    }
                    let nlIdx = base.distance(to: nlRaw)
                    let linePartLen = nlIdx - start
                    consumed += Int64(carry.count + linePartLen + 1)
                    progressed = true

                    if carry.isEmpty {
                        if linePartLen > 2 && linePartLen <= 8 * 1024 * 1024 {
                            let linePtr = base.advanced(by: start)
                            // SIMD `memmem` filter BEFORE allocating any Foundation Data!
                            if Self.containsNeedle(linePtr, linePartLen, Self.needleToken) ||
                               Self.containsNeedle(linePtr, linePartLen, Self.needleUsage) {
                                autoreleasepool {
                                    let data = Data(bytes: linePtr, count: linePartLen)
                                    self.parseLineLocked(data: data, provider: provider, fc: fc)
                                }
                            }
                        }
                    } else {
                        if linePartLen > 0 {
                            carry.append(contentsOf: UnsafeBufferPointer(start: bytesPtr.advanced(by: start), count: linePartLen))
                        }
                        let totalLen = carry.count
                        if totalLen > 2 && totalLen <= 8 * 1024 * 1024 {
                            carry.withUnsafeBytes { cRaw in
                                if let cBase = cRaw.baseAddress,
                                   (Self.containsNeedle(cBase, totalLen, Self.needleToken) ||
                                    Self.containsNeedle(cBase, totalLen, Self.needleUsage)) {
                                    autoreleasepool {
                                        let data = Data(bytes: cBase, count: totalLen)
                                        self.parseLineLocked(data: data, provider: provider, fc: fc)
                                    }
                                }
                            }
                        }
                        carry.removeAll(keepingCapacity: true)
                    }
                    start = nlIdx + 1
                }
            }
        }

        fc.offset += consumed
        return progressed
    }

    // MARK: - 7 Universal AI Provider Parsers

    func parseLineLocked(data: Data, provider: String, fc: FileCursor) {
        let dec = JSONDecoder()
        switch provider {
        case "antigravity":
            guard data.range(of: Data("\"MODEL\"".utf8)) != nil else { return }
            struct Entry: Decodable {
                let step_index: Int?
                let source: String?
                let created_at: String?
                let model: String?
                let input_tokens: Int64?
                let output_tokens: Int64?
                let cache_read_tokens: Int64?
                let cache_write_tokens: Int64?
            }
            guard let rec = try? dec.decode(Entry.self, from: data), rec.source == "MODEL" else { return }
            let inp = rec.input_tokens ?? 0, out = rec.output_tokens ?? 0
            let cr = rec.cache_read_tokens ?? 0, cw = rec.cache_write_tokens ?? 0
            guard inp > 0 || out > 0 || cr > 0 || cw > 0 else { return }
            let day = isoDay(rec.created_at)
            let mdl = (rec.model?.isEmpty == false) ? rec.model! : "antigravity-default"
            let b = TokenBucket(input: inp, output: out, cacheRead: cr, cacheWrite: cw, events: 1)
            if let prev = fc.recordClaude(reqID: "step:\(rec.step_index ?? 0)", day: day, model: mdl, bucket: b) {
                let p = prev.prevKey.split(separator: "|", maxSplits: 1).map(String.init)
                if p.count == 2 { state.subBucket(day: p[0], tool: "antigravity", model: p[1], prev: prev.prev) }
            }
            state.addBucket(day: day, tool: "antigravity", model: mdl, delta: b)

        case "claude":
            guard data.range(of: Data("\"assistant\"".utf8)) != nil else { return }
            struct Entry: Decodable {
                struct Msg: Decodable {
                    struct Usage: Decodable {
                        let input_tokens: Int64?
                        let output_tokens: Int64?
                        let cache_read_input_tokens: Int64?
                        let cache_creation_input_tokens: Int64?
                    }
                    let id: String?
                    let model: String?
                    let usage: Usage?
                }
                let type: String?
                let timestamp: String?
                let requestId: String?
                let message: Msg?
            }
            guard let rec = try? dec.decode(Entry.self, from: data),
                  rec.type == "assistant",
                  let msg = rec.message, let u = msg.usage else { return }
            let inp = u.input_tokens ?? 0, out = u.output_tokens ?? 0
            let cr = u.cache_read_input_tokens ?? 0, cw = u.cache_creation_input_tokens ?? 0
            if msg.model == "<synthetic>" && inp == 0 && out == 0 { return }
            guard inp > 0 || out > 0 || cr > 0 || cw > 0 else { return }
            let day = isoDay(rec.timestamp)
            let mdl = (msg.model?.isEmpty == false) ? msg.model! : "claude-unknown"
            let b = TokenBucket(input: inp, output: out, cacheRead: cr, cacheWrite: cw, events: 1)
            let reqID = (rec.requestId?.isEmpty == false) ? rec.requestId! : (msg.id ?? "")
            if !reqID.isEmpty, let prev = fc.recordClaude(reqID: reqID, day: day, model: mdl, bucket: b) {
                let p = prev.prevKey.split(separator: "|", maxSplits: 1).map(String.init)
                if p.count == 2 { state.subBucket(day: p[0], tool: "claude", model: p[1], prev: prev.prev) }
            }
            state.addBucket(day: day, tool: "claude", model: mdl, delta: b)

        case "codex":
            struct Entry: Decodable {
                struct Payload: Decodable {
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
                    let model: String?
                    let info: Info?
                }
                let timestamp: String?
                let type: String?
                let payload: Payload?
            }
            guard let rec = try? dec.decode(Entry.self, from: data), let pl = rec.payload else { return }
            if let m = pl.model, !m.isEmpty { fc.lastModel = m }
            guard rec.type == "event_msg", pl.type == "token_count", let info = pl.info, let u = info.last_token_usage else { return }
            if let tot = info.total_token_usage?.total_tokens, tot > 0 {
                let lastTot = fc.codexLastTotal ?? 0
                if tot <= lastTot { return }
                fc.codexLastTotal = tot
            }
            let cached = u.cached_input_tokens ?? 0
            var uncached = u.input_tokens ?? 0
            if cached > 0 && uncached >= cached { uncached -= cached }
            let out = u.output_tokens ?? 0, cw = u.cache_write_input_tokens ?? 0
            if uncached == 0 && out == 0 && cached == 0 && cw == 0 {
                guard let tt = u.total_tokens, tt > 0 else { return }
                uncached = tt
            }
            let mdl = (fc.lastModel?.isEmpty == false) ? fc.lastModel! : "codex-default"
            state.addBucket(
                day: isoDay(rec.timestamp),
                tool: "codex",
                model: mdl,
                delta: TokenBucket(input: uncached, output: out, reasoningOutput: u.reasoning_output_tokens, cacheRead: cached, cacheWrite: cw, events: 1)
            )

        case "copilot", "copilot-migration-probe", "copilot-migration-replay":
            struct Entry: Decodable {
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
            guard let rec = try? dec.decode(Entry.self, from: data), let d = rec.data else { return }
            if provider == "copilot-migration-probe" {
                let hasAssistantUsage = rec.type == "assistant.usage"
                    && ((d.inputTokens ?? 0) > 0 || (d.outputTokens ?? 0) > 0 || (d.cacheReadTokens ?? 0) > 0 || (d.cacheWriteTokens ?? 0) > 0)
                let hasShutdownUsage = rec.type == "session.shutdown" && !(d.modelMetrics?.isEmpty ?? true)
                if (hasAssistantUsage || hasShutdownUsage),
                   let id = rec.id, fc.museSeenIDs?[id] != nil {
                    _ = fc.markSeenID(Self.copilotLegacyMarker)
                    if hasAssistantUsage {
                        _ = fc.markSeenID(Self.copilotAssistantMarker)
                    }
                }
                return
            }
            if provider == "copilot-migration-replay" && rec.type != "session.usage_record" { return }
            if let id = rec.id, !id.isEmpty, !fc.markSeenID(id) { return }
            let day = isoDay(rec.timestamp)
            if rec.type == "session.usage_record", let u = d.usage {
                guard rec.id?.isEmpty == false, fc.museSeenIDs?[Self.copilotLegacyMarker] == nil else { return }
                guard let model = u.model, !model.isEmpty else { return }
                let cr = max(0, u.cacheReadTokens ?? 0), cw = max(0, u.cacheWriteTokens ?? 0)
                let totalInput = max(0, u.inputTokens ?? 0)
                guard cr <= totalInput, cw <= totalInput - cr else { return }
                let inp = totalInput - cr - cw, out = max(0, u.outputTokens ?? 0)
                guard inp > 0 || out > 0 || cr > 0 || cw > 0 else { return }
                _ = fc.markSeenID(Self.copilotUsageMarker)
                state.addBucket(day: day, tool: "copilot", model: model, delta: TokenBucket(input: inp, output: out, reasoningOutput: u.reasoningTokens, cacheRead: cr, cacheWrite: cw, events: 1))
            } else if rec.type == "assistant.usage" {
                guard fc.museSeenIDs?[Self.copilotUsageMarker] == nil else { return }
                let inp = d.inputTokens ?? 0, out = d.outputTokens ?? 0, cr = d.cacheReadTokens ?? 0, cw = d.cacheWriteTokens ?? 0
                guard inp > 0 || out > 0 || cr > 0 || cw > 0 else { return }
                _ = fc.markSeenID(Self.copilotLegacyMarker)
                _ = fc.markSeenID(Self.copilotAssistantMarker)
                state.addBucket(day: day, tool: "copilot", model: d.model ?? "copilot-default", delta: TokenBucket(input: inp, output: out, cacheRead: cr, cacheWrite: cw, events: 1))
            } else if rec.type == "session.shutdown", let mm = d.modelMetrics {
                guard fc.museSeenIDs?[Self.copilotUsageMarker] == nil,
                      fc.museSeenIDs?[Self.copilotAssistantMarker] == nil else { return }
                _ = fc.markSeenID(Self.copilotLegacyMarker)
                for (mdl, m) in mm {
                    guard let u = m.usage else { continue }
                    let inp = u.inputTokens ?? 0, out = u.outputTokens ?? 0, cr = u.cacheReadTokens ?? 0, cw = u.cacheWriteTokens ?? 0
                    if inp > 0 || out > 0 || cr > 0 || cw > 0 {
                        state.addBucket(day: day, tool: "copilot", model: mdl, delta: TokenBucket(input: inp, output: out, cacheRead: cr, cacheWrite: cw, events: 1))
                    }
                }
            }

        case "deepseek":
            struct Entry: Decodable {
                struct U: Decodable {
                    let prompt_tokens: Int64?
                    let completion_tokens: Int64?
                    let prompt_cache_hit_tokens: Int64?
                    let prompt_cache_miss_tokens: Int64?
                    let input_tokens: Int64?
                    let output_tokens: Int64?
                }
                let id: String?
                let timestamp: String?
                let created_at: String?
                let model: String?
                let usage: U?
            }
            guard let rec = try? dec.decode(Entry.self, from: data), let u = rec.usage else { return }
            let cr = u.prompt_cache_hit_tokens ?? 0
            var inp = u.prompt_cache_miss_tokens ?? 0
            if inp == 0 {
                if let it = u.input_tokens, it > 0 { inp = it }
                else if let pt = u.prompt_tokens { inp = pt >= cr ? (pt - cr) : pt }
            }
            let out = (u.completion_tokens ?? 0) > 0 ? (u.completion_tokens ?? 0) : (u.output_tokens ?? 0)
            guard inp > 0 || out > 0 || cr > 0 else { return }
            if let id = rec.id, !id.isEmpty, !fc.markSeenID(id) { return }
            state.addBucket(day: isoDay(rec.timestamp ?? rec.created_at), tool: "deepseek", model: rec.model ?? "deepseek-chat", delta: TokenBucket(input: inp, output: out, cacheRead: cr, events: 1))

        case "cursor", "gemini", "windsurf", "cline", "aider", "kiro", "zed":
            guard data.range(of: Data("token".utf8)) != nil || data.range(of: Data("usage".utf8)) != nil else { return }
            struct GenericEntry: Decodable {
                struct U: Decodable {
                    let input_tokens: Int64?
                    let output_tokens: Int64?
                    let prompt_tokens: Int64?
                    let completion_tokens: Int64?
                    let cached_tokens: Int64?
                    let cache_read_input_tokens: Int64?
                }
                let id: String?
                let model: String?
                let timestamp: String?
                let created_at: String?
                let usage: U?
                let usageMetadata: U?
            }
            guard let rec = try? dec.decode(GenericEntry.self, from: data),
                  let u = rec.usage ?? rec.usageMetadata else { return }
            let inp = (u.input_tokens ?? 0) > 0 ? (u.input_tokens ?? 0) : (u.prompt_tokens ?? 0)
            let out = (u.output_tokens ?? 0) > 0 ? (u.output_tokens ?? 0) : (u.completion_tokens ?? 0)
            let cr = (u.cached_tokens ?? 0) > 0 ? (u.cached_tokens ?? 0) : (u.cache_read_input_tokens ?? 0)
            guard inp > 0 || out > 0 || cr > 0 else { return }
            if let id = rec.id, !id.isEmpty, !fc.markSeenID(id) { return }
            let defaultModel = provider == "cursor" ? "cursor-agent" : "gemini-2.5-pro"
            state.addBucket(day: isoDay(rec.timestamp ?? rec.created_at), tool: provider, model: rec.model ?? defaultModel, delta: TokenBucket(input: inp, output: out, cacheRead: cr, events: 1))

        case "muse":
            guard data.range(of: Data("goal_usage_attribution".utf8)) != nil else { return }
            struct Entry: Decodable {
                struct PL: Decodable {
                    struct Ev: Decodable {
                        struct Rec: Decodable {
                            struct Q: Decodable {
                                let input_tokens: Int64?
                                let output_tokens: Int64?
                                let cached_tokens: Int64?
                            }
                            let model: String?
                            let quantity: Q?
                        }
                        let kind: String?
                        let record: Rec?
                    }
                    let event: Ev?
                }
                let id: String?
                let recorded_at: Int64?
                let payload: PL?
            }
            guard let rec = try? dec.decode(Entry.self, from: data),
                  rec.payload?.event?.kind == "goal_usage_attribution",
                  let r = rec.payload?.event?.record, let q = r.quantity else { return }
            let inp = q.input_tokens ?? 0, out = q.output_tokens ?? 0, cr = q.cached_tokens ?? 0
            guard inp > 0 || out > 0 || cr > 0 else { return }
            if let id = rec.id, !id.isEmpty, !fc.markSeenID(id) { return }
            var day = "unknown"
            if let ts = rec.recorded_at, ts > 0 {
                let sec: Double = ts > 100_000_000_000_000 ? Double(ts) / 1e6 : (ts > 100_000_000_000 ? Double(ts) / 1e3 : Double(ts))
                day = formatDay(Date(timeIntervalSince1970: sec))
            }
            state.addBucket(day: day, tool: "muse", model: r.model ?? "muse-meta", delta: TokenBucket(input: inp, output: out, cacheRead: cr, events: 1))

        default:
            break
        }
    }

    // Native C SQLite3 Read-Only Scanner for OpenCode (paginated drain-all; advances mtime ONLY on clean SQLITE_DONE)
    func scanOpenCodeSQLiteLocked() -> Bool {
        guard !ledgerRecoveryBlocked else { return false }
        let dbPath = "\(home)/.local/share/opencode/opencode.db"
        var st = Darwin.stat()
        guard Self.posixStat(dbPath, &st) == 0 else { return false }
        let mtimeNS = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        if mtimeNS == openCodeLastMtimeNS { return false }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if db != nil { sqlite3_close(db) }
            return false
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)

        let pageSize = PulseBarPolicy.sqlitePageSize
        let sql = "SELECT rowid, time_created, data FROM session_message WHERE rowid > ? AND data LIKE '%tokens%' ORDER BY rowid ASC LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }

        struct OpenCodeMsg: Decodable {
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

        let dec = JSONDecoder()
        var lastRow = state.sqliteRowIDs[dbPath] ?? 0
        var changed = false
        var fullyDrained = false

        for _ in 0..<PulseBarPolicy.sqliteMaxPagesPerScan {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_int64(stmt, 1, lastRow)
            sqlite3_bind_int64(stmt, 2, Int64(pageSize))

            var pageRows = 0
            var pageMaxRow = lastRow
            var stepRC: Int32 = SQLITE_OK

            while true {
                stepRC = sqlite3_step(stmt)
                if stepRC != SQLITE_ROW { break }
                pageRows += 1
                let rid = sqlite3_column_int64(stmt, 0)
                if rid > pageMaxRow { pageMaxRow = rid }
                let tsRaw = sqlite3_column_int64(stmt, 1)
                guard let cPtr = sqlite3_column_text(stmt, 2) else { continue }
                let len = Int(sqlite3_column_bytes(stmt, 2))
                guard len > 2 else { continue }

                let data = Data(bytes: cPtr, count: len)
                guard let msg = try? dec.decode(OpenCodeMsg.self, from: data), let t = msg.tokens else { continue }
                let inp = t.input ?? 0, out = t.output ?? 0, cr = t.cache?.read ?? 0, cw = t.cache?.write ?? 0
                guard inp > 0 || out > 0 || cr > 0 || cw > 0 else { continue }

                var day = "unknown"
                if tsRaw > 0 {
                    let sec = tsRaw > 1_000_000_000_000 ? Double(tsRaw) / 1000.0 : Double(tsRaw)
                    day = formatDay(Date(timeIntervalSince1970: sec))
                }
                let mdl = msg.modelID ?? msg.model ?? "opencode-default"
                state.addBucket(
                    day: day,
                    tool: "opencode",
                    model: mdl,
                    delta: TokenBucket(input: inp, output: out, reasoningOutput: t.reasoning, cacheRead: cr, cacheWrite: cw, events: 1)
                )
                changed = true
            }

            if pageMaxRow > lastRow {
                lastRow = pageMaxRow
                state.sqliteRowIDs[dbPath] = lastRow
                changed = true
            }

            if stepRC != SQLITE_DONE {
                // Transient SQLITE_BUSY/error: keep mtime unchanged so next scan retries cleanly
                fullyDrained = false
                break
            }
            if pageRows < pageSize {
                fullyDrained = true
                break
            }
        }

        if fullyDrained {
            openCodeLastMtimeNS = mtimeNS
        }
        return changed
    }

}
