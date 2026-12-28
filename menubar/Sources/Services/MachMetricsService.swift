import Foundation
import Darwin

// MARK: - Native Mach & Darwin Host Telemetry Service (Zero SwiftUI, Zero Subprocesses, ~0.01ms)

final class MachMetricsService {
    struct MemorySample {
        let usedGB: Double
        let usedPct: Double
    }

    struct DiskSample {
        let freeGB: Double
        let usedPct: Double
    }

    private var prevCPUTicks: (user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)?
    private var cachedDisk: DiskSample?
    private var lastDiskAt: Date = .distantPast

    // Matches macOS Activity Monitor CPU% (user + sys + nice delta across all cores).
    func sampleCPUPercent() -> Double? {
        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        let kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &numCPUInfo)
        guard kr == KERN_SUCCESS, let info = cpuInfo else { return nil }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }
        var u: UInt64 = 0, s: UInt64 = 0, i: UInt64 = 0, n: UInt64 = 0
        let stride = Int(CPU_STATE_MAX)
        for core in 0..<Int(cpuCount) {
            let base = core * stride
            u += UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_USER)]))
            s += UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_SYSTEM)]))
            i += UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_IDLE)]))
            n += UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_NICE)]))
        }
        defer { prevCPUTicks = (u, s, i, n) }
        guard let prev = prevCPUTicks else { return nil }
        let du = u >= prev.user ? u - prev.user : 0
        let ds = s >= prev.sys ? s - prev.sys : 0
        let di = i >= prev.idle ? i - prev.idle : 0
        let dn = n >= prev.nice ? n - prev.nice : 0
        let total = du + ds + di + dn
        guard total > 0 else { return nil }
        return min(100, max(0, Double(du + ds + dn) * 100.0 / Double(total)))
    }

    // Matches macOS Activity Monitor "Memory Used" = App (internal - purgeable) + Wired + Compressed.
    func sampleMemory() -> MemorySample? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { iptr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, iptr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let pageSize = UInt64(vm_kernel_page_size)
        let totalBytes = ProcessInfo.processInfo.physicalMemory
        guard totalBytes > 0 else { return nil }
        let internalPages = UInt64(vm.internal_page_count)
        let purgeablePages = UInt64(vm.purgeable_count)
        let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : 0
        let usedBytes = (appPages + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * pageSize
        let usedGB = Double(usedBytes) / (1024.0 * 1024.0 * 1024.0)
        let pct = min(100, max(0, Double(usedBytes) * 100.0 / Double(totalBytes)))
        return MemorySample(usedGB: usedGB, usedPct: pct)
    }

    // Matches macOS Finder / System Settings exact APFS available space (SI decimal GB, includes purgeable).
    // Cached for 60s because `volumeAvailableCapacityForImportantUsageKey` triggers a `cachedelete` XPC RPC.
    func sampleFinderDisk(force: Bool = false) -> DiskSample? {
        if !force, let c = cachedDisk, Date().timeIntervalSince(lastDiskAt) < 60 {
            return c
        }
        guard let rv = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let tot = rv.volumeTotalCapacity, tot > 0,
              let avail = rv.volumeAvailableCapacityForImportantUsage, avail >= 0 else {
            return cachedDisk
        }
        let totGB = Double(tot) / 1_000_000_000.0
        let avGB = Double(avail) / 1_000_000_000.0
        let usedPct = max(0, min(100, (totGB - avGB) * 100.0 / totGB))
        let sample = DiskSample(freeGB: avGB, usedPct: usedPct)
        cachedDisk = sample
        lastDiskAt = Date()
        return sample
    }

    // Exact macOS Activity Monitor per-process "Memory" (ri_phys_footprint via proc_pid_rusage, ~0.002ms, zero subprocesses).
    // Eliminates ps RSS dyld_shared_cache inflation on user processes.
    static func processFootprintMB(pid: Int32?) -> Double? {
        guard let p = pid, p > 0 else { return nil }
        var ri = rusage_info_v4()
        let kr = withUnsafeMutablePointer(to: &ri) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { ptr in
                proc_pid_rusage(p, RUSAGE_INFO_V4, ptr)
            }
        }
        guard kr == 0, ri.ri_phys_footprint > 0 else { return nil }
        return Double(ri.ri_phys_footprint) / (1024.0 * 1024.0)
    }
}
