import Foundation

enum SystemProcessSampler {
    enum Sample {
        case success([ProcInfo], missing: Int)
        case failure
        case cancelled
    }

    static func parse(_ output: String, allowedPIDs: Set<Int32>) -> [ProcInfo]? {
        var result: [ProcInfo] = []
        var seen = Set<Int32>()
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
            guard fields.count == 4,
                  let pid = Int32(fields[0]), pid > 0, allowedPIDs.contains(pid),
                  seen.insert(pid).inserted,
                  let cpu = Double(fields[1].replacingOccurrences(of: ",", with: ".")), cpu.isFinite, cpu >= 0,
                  let rss = Double(fields[2]), rss.isFinite, rss >= 0 else { return nil }
            let name = (String(fields[3]) as NSString).lastPathComponent
            guard !name.isEmpty else { return nil }
            result.append(ProcInfo(pid: pid, name: name, cpuPct: cpu, memMB: rss / 1024,
                                   systemSample: true, memoryIsRSS: true))
        }
        return result
    }

    static func sample(
        pids: [Int32],
        expectedStarts: [Int32: ProcessStart] = [:],
        isCancelled: () -> Bool = { false }
    ) -> Sample {
        let unique = Array(Set(pids.filter { $0 > 0 })).sorted()
        guard !unique.isEmpty else { return .success([], missing: 0) }
        var results: [ProcInfo] = []
        let outputLimit = 1_048_576
        for start in stride(from: 0, to: unique.count, by: 512) {
            if isCancelled() { return .cancelled }
            let chunk = Array(unique[start..<min(start + 512, unique.count)])
            let ids = chunk.map(String.init).joined(separator: ",")
            let (code, output) = PulseBarSystemOps.runProcess(
                path: "/bin/ps", args: ["-co", "pid=,pcpu=,rss=,comm=", "-p", ids],
                mergeStderr: false, timeoutSeconds: 2, maxOutputBytes: outputLimit
            )
            if isCancelled() { return .cancelled }
            guard code == 0, output.utf8.count < outputLimit,
                  let parsed = parse(output, allowedPIDs: Set(chunk)) else { return .failure }
            results.append(contentsOf: parsed)
        }
        // ps itself returned no rows: every requested PID exited before ps ran. This is a
        // successful (empty) supplementary sample, not an identity-verification failure.
        guard !results.isEmpty else { return .success([], missing: unique.count) }
        // Re-snapshot after ps finishes so each row is attached to the exact (pid, start)
        // that existed when the row was produced. If the snapshot cannot be trusted, fail closed.
        guard let liveStarts = MachMetricsService.processStartSnapshot() else { return .failure }
        var verified: [ProcInfo] = []
        var unverifiableRows = 0
        for var row in results {
            guard let pid = row.pid else { continue }
            guard let expected = expectedStarts[pid], expected.sec > 0 else {
                unverifiableRows += 1
                continue
            }
            guard let live = liveStarts[pid], expected == live else { continue }
            row.startTimeSec = live.sec
            row.startTimeUsec = live.usec
            verified.append(row)
        }
        if verified.isEmpty {
            // Distinguish "nothing could be verified" (identity data missing/tampered) from
            // "ps reported rows for processes that simply exited/reused their PID before the
            // post-ps snapshot" (safe empty success, no unverified rows shown).
            if unverifiableRows > 0 { return .failure }
            return .success([], missing: unique.count)
        }
        return .success(verified, missing: unique.count - verified.count)
    }

    /// Fail-closed filter for cached ps rows: keep a row only when it carries a complete
    /// start timestamp and exactly matches the current native sample's start for that PID.
    static func validatedSupplementary(
        _ rows: [ProcInfo],
        allowedPIDs: Set<Int32>,
        currentStarts: [Int32: ProcessStart]
    ) -> [ProcInfo] {
        rows.filter { row in
            guard let pid = row.pid, allowedPIDs.contains(pid),
                  let sec = row.startTimeSec, let usec = row.startTimeUsec,
                  let current = currentStarts[pid] else { return false }
            return current.sec == sec && current.usec == usec
        }
    }

    /// Priority: incomplete/unverifiable native identity > ps failure > in-flight > validated
    /// system snapshot > accessible-only. Incomplete identity must never be disguised as a
    /// complete `.localOnly` ("Accessible") result.
    static func systemStatus(
        sample: MachMetricsService.ProcessScanSample,
        systemSampleFailed: Bool,
        systemSampleInFlight: Bool,
        hasValidatedSupplementary: Bool
    ) -> SystemProcessStatus {
        if sample.identityIncomplete { return .identityUnavailable }
        if sample.unavailablePIDs.isEmpty { return .localOnly }
        if systemSampleFailed { return .failed }
        if systemSampleInFlight { return .loading }
        if hasValidatedSupplementary { return .sampled }
        return .localOnly
    }

    static func merge(native: [ProcInfo], supplementary: [ProcInfo], allowedPIDs: Set<Int32>,
                      currentStarts: [Int32: ProcessStart], limit: Int, byMemory: Bool) -> [ProcInfo] {
        let nativePIDs = Set(native.compactMap(\.pid))
        var seen = nativePIDs
        let verified = validatedSupplementary(supplementary, allowedPIDs: allowedPIDs, currentStarts: currentStarts)
        let extra = verified.filter {
            guard let pid = $0.pid else { return false }
            return seen.insert(pid).inserted
        }
        return Array((native + extra).sorted {
            if byMemory {
                if $0.memMB != $1.memMB { return $0.memMB > $1.memMB }
                return $0.cpuPct > $1.cpuPct
            }
            if $0.cpuPct != $1.cpuPct { return $0.cpuPct > $1.cpuPct }
            return $0.memMB > $1.memMB
        }.prefix(max(0, limit)))
    }
}
