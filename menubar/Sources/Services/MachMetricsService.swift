import Foundation
import Darwin
import IOKit
import IOKit.ps

// MARK: - 100% Zero-Subprocess Darwin/XNU & IOKit Kernel Telemetry Engine (~0.25ms total)

final class MachMetricsService {
    struct MemorySample {
        let usedGB: Double
        let totalGB: Double
        let usedPct: Double
    }

    struct MemoryBreakdown {
        let activeGB: Double
        let wiredGB: Double
        let compressedGB: Double
        let swapUsedGB: Double
    }

    struct LocalNetworkInfo {
        let interface: String
        let ipv4: String
    }

    struct ComputeBreakdown {
        let perfCores: Int
        let effCores: Int
        let gpuUtilPct: Int? // nil when unavailable
    }

    struct DiskSample {
        let freeGB: Double
        let totalGB: Double
        let usedPct: Double
    }

    struct BatterySample {
        let pct: Int          // -1 on desktop Macs without battery
        let charging: Bool    // True ONLY when actively drawing charge into battery
        let onAC: Bool        // True when external AC power is connected (even at 80% optimized hold)
        let healthPct: Int
        let cycles: Int
        let watts: Double?    // Real-time charging (+) or discharging (-) power in Watts
        let adapterWatts: Int?
    }

    struct ProcessScanSample {
        let topCPU: [ProcInfo]
        let topMem: [ProcInfo]
        let activeAgents: [String]
    }

    // Declarative table of known AI coding agents (zero scattered string checks).
    private static let knownAgents: [(displayName: String, matchKey: String)] = [
        ("Orca", "orca"),
        ("Muse", "muse"),
        ("Antigravity", "antigravity"),
        ("Claude Code", "claude"),
        ("Codex", "codex"),
        ("GitHub Copilot", "copilot"),
        ("DeepSeek", "deepseek"),
        ("OpenCode", "opencode")
    ]

    private static let timebaseInfo: mach_timebase_info_data_t = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        if tb.denom == 0 { tb.numer = 1; tb.denom = 1 }
        return tb
    }()

    let deviceLabel: String
    let cpuCores: Int = max(1, ProcessInfo.processInfo.processorCount)
    let memTotalGB: Double = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)

    private var prevCPUTicks: (user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)?
    private var cachedDisk: DiskSample?
    private var lastDiskAt: Date = .distantPast

    private var prevNetRx: UInt64 = 0
    private var prevNetTx: UInt64 = 0
    private var prevNetUptime: TimeInterval = 0

    private var batteryMissCount = 0
    private var lastBatteryMissAt: Date = .distantPast
    private var cachedBattery: BatterySample?
    private var lastBatteryAt: Date = .distantPast
    private var cachedSoCTempC: Double?
    private var lastSoCTempAt: Date = .distantPast
    private var socTempMissCount = 0

    private var prevProcCPUNs: [Int32: UInt64] = [:]
    private var prevProcUptime: TimeInterval = 0
    private var pidNameCache: [Int32: String] = [:]

    init() {
        self.deviceLabel = Self.resolveDeviceLabel()
        // Prime lightweight CPU & interface counters (~0.01ms); defer 250-PID process table scan until panel opens!
        _ = sampleCPUPercent()
        _ = sampleNetSpeedKBps()
    }

    func trimIdleCaches() {
        pidNameCache.removeAll(keepingCapacity: false)
        prevProcCPUNs.removeAll(keepingCapacity: false)
        prevProcUptime = 0
    }

    // Zero-subprocess machine label: prefers real macOS Computer Name ("Peter的Mac Mini"),
    // then Apple Silicon IODeviceTree:/product marketing name ("Mac mini"), then hw.model.
    private static func resolveDeviceLabel() -> String {
        if let localized = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !localized.isEmpty, localized.lowercased() != "localhost" {
            return localized
        }
        let user = NSUserName()
        let model = resolveMarketingModel()
        if !user.isEmpty && !model.isEmpty {
            return "\(user)'s \(model)"
        }
        return model.isEmpty ? "Mac" : model
    }

    private static func resolveMarketingModel() -> String {
        // 1. Apple Silicon stores marketing product-name at IODeviceTree:/product
        let dtEntry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/product")
        if dtEntry != 0 {
            defer { IOObjectRelease(dtEntry) }
            if let prop = IORegistryEntryCreateCFProperty(dtEntry, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                var raw = ""
                if let data = prop as? Data {
                    raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0 \t\n")) ?? ""
                } else if let str = prop as? String {
                    raw = str.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if !raw.isEmpty {
                    return raw.components(separatedBy: "(").first?.trimmingCharacters(in: .whitespaces) ?? raw
                }
            }
        }
        // 2. Fallback: IOPlatformExpertDevice
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        if svc != 0 {
            defer { IOObjectRelease(svc) }
            if let prop = IORegistryEntryCreateCFProperty(svc, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                var raw = ""
                if let data = prop as? Data {
                    raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0 \t\n")) ?? ""
                } else if let str = prop as? String {
                    raw = str.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if !raw.isEmpty {
                    let clean = raw.components(separatedBy: "(").first?.trimmingCharacters(in: .whitespaces) ?? raw
                    if clean.hasPrefix("Mac") || clean.hasPrefix("iMac") {
                        return clean
                    }
                }
            }
        }
        // 3. Fallback: hw.model
        var size: Int = 0
        if sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 {
            var buf = [CChar](repeating: 0, count: size)
            if sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 {
                let hw = String(cString: buf)
                let prefixes: [(prefix: String, label: String)] = [
                    ("MacBookPro", "MacBook Pro"),
                    ("MacBookAir", "MacBook Air"),
                    ("MacBook", "MacBook"),
                    ("Macmini", "Mac mini"),
                    ("MacStudio", "Mac Studio"),
                    ("MacPro", "Mac Pro"),
                    ("iMacPro", "iMac Pro"),
                    ("iMac", "iMac")
                ]
                for item in prefixes where hw.hasPrefix(item.prefix) {
                    return item.label
                }
                return hw
            }
        }
        return "Mac"
    }

    // Standard BSD 1-minute load average (~0.001ms, zero subprocesses).
    func sampleLoad1() -> Double {
        var avg = [Double](repeating: 0, count: 3)
        return getloadavg(&avg, 3) >= 1 ? max(0, avg[0]) : 0
    }

    // Kernel HID idle time via IOHIDSystem (~0.01ms, zero ioreg subprocess).
    func sampleIdleSeconds() -> Int64 {
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard svc != 0 else { return 0 }
        defer { IOObjectRelease(svc) }
        guard let prop = IORegistryEntryCreateCFProperty(svc, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let num = prop as? NSNumber else {
            return 0
        }
        return max(0, num.int64Value / 1_000_000_000)
    }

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
            // Cast via UInt32(bitPattern:) so high-bit kernel ticks NEVER sign-extend to 0xFFFFFFFFxxxxxxxx
            u &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            s &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            i &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            n &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }
        defer { prevCPUTicks = (u, s, i, n) }
        guard let prev = prevCPUTicks else { return nil }
        // Reject impossible backward jumps on 32-bit wraparound instead of zeroing idle -> fake 100% spike
        guard u >= prev.user, s >= prev.sys, i >= prev.idle, n >= prev.nice else { return nil }
        let du = u - prev.user
        let ds = s - prev.sys
        let di = i - prev.idle
        let dn = n - prev.nice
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
        return MemorySample(usedGB: usedGB, totalGB: memTotalGB, usedPct: pct)
    }

    /// Reads Active / Wired / Compressed / Swap breakdown in <0.1ms (zero subprocesses).
    func sampleMemoryBreakdown() -> MemoryBreakdown? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { iptr in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, iptr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let pageSize = Double(vm_kernel_page_size)
        let gb = 1024.0 * 1024.0 * 1024.0
        var swap = xsw_usage()
        var swapLen = MemoryLayout<xsw_usage>.size
        let swapOK = sysctlbyname("vm.swapusage", &swap, &swapLen, nil, 0) == 0
        return MemoryBreakdown(
            activeGB: Double(vm.active_count) * pageSize / gb,
            wiredGB: Double(vm.wire_count) * pageSize / gb,
            compressedGB: Double(vm.compressor_page_count) * pageSize / gb,
            swapUsedGB: swapOK ? Double(swap.xsu_used) / gb : 0
        )
    }

    /// Reads primary local IPv4 address via POSIX getifaddrs in <0.2ms (zero subprocesses).
    func sampleLocalNetwork() -> LocalNetworkInfo? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(first) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        var fallback: LocalNetworkInfo?
        while let p = cur {
            let e = p.pointee
            let name = String(cString: e.ifa_name)
            if let addr = e.ifa_addr, Int32(addr.pointee.sa_family) == AF_INET,
               (Int32(e.ifa_flags) & IFF_LOOPBACK) == 0,
               (Int32(e.ifa_flags) & IFF_UP) != 0 {
                var sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &sin.sin_addr, &buf, socklen_t(buf.count)) != nil {
                    let ip = String(cString: buf)
                    if !ip.hasPrefix("169.254.") {
                        if name == "en0" { return LocalNetworkInfo(interface: name, ipv4: ip) }
                        if fallback == nil && name.hasPrefix("en") {
                            fallback = LocalNetworkInfo(interface: name, ipv4: ip)
                        }
                    }
                }
            }
            cur = e.ifa_next
        }
        return fallback
    }

    /// Reads Apple Silicon P/E core topology + IOKit GPU utilization in <0.4ms (strictly on-demand).
    func sampleComputeBreakdown() -> ComputeBreakdown {
        func sysctlInt(_ name: String) -> Int {
            var val: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &val, &size, nil, 0) == 0 ? Int(val) : 0
        }
        let pCores = sysctlInt("hw.perflevel0.physicalcpu")
        let eCores = sysctlInt("hw.perflevel1.physicalcpu")

        var gpuPct: Int? = nil
        var iter: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == KERN_SUCCESS {
            defer { IOObjectRelease(iter) }
            var svc = IOIteratorNext(iter)
            while svc != 0 {
                defer { IOObjectRelease(svc) }
                if let cfProp = IORegistryEntryCreateCFProperty(svc, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
                    if let util = cfProp["Device Utilization %"] as? Int {
                        gpuPct = util
                        break
                    } else if let util = cfProp["GPU Activity(%)"] as? Int {
                        gpuPct = util
                        break
                    }
                }
                svc = IOIteratorNext(iter)
            }
        }
        return ComputeBreakdown(perfCores: pCores, effCores: eCores, gpuUtilPct: gpuPct)
    }

    // Matches macOS Finder / System Settings exact APFS available space (SI decimal GB, includes purgeable).
    // Cached for 60s because `volumeAvailableCapacityForImportantUsageKey` triggers a `cachedelete` XPC RPC.
    // Pure XNU statfs("/") (~0.013ms, 0 XPC) for instant Frame-0 startup before Finder important-usage XPC refines purgeable space.
    static func sampleFastDiskStatFS() -> DiskSample? {
        var st = statfs()
        guard statfs("/", &st) == 0, st.f_blocks > 0 else { return nil }
        let blockSize = Double(st.f_bsize)
        let totGB = Double(st.f_blocks) * blockSize / 1_000_000_000.0
        let avGB = Double(st.f_bavail) * blockSize / 1_000_000_000.0
        guard totGB > 0 else { return nil }
        let usedPct = max(0, min(100, (totGB - avGB) * 100.0 / totGB))
        return DiskSample(freeGB: avGB, totalGB: totGB, usedPct: usedPct)
    }

    func sampleFinderDisk(force: Bool = false) -> DiskSample? {
        if !force, let c = cachedDisk, Date().timeIntervalSince(lastDiskAt) < PulseBarPolicy.hostDiskCacheTTLSec {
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
        let sample = DiskSample(freeGB: avGB, totalGB: totGB, usedPct: usedPct)
        cachedDisk = sample
        lastDiskAt = Date()
        return sample
    }

    // Direct 64-bit kernel interface byte counters via `sysctl(NET_RT_IFLIST2)` (~0.015ms, zero 4GB UInt32 wraparound, zero subprocesses).
    private func readInterfaceBytes64() -> (rx: UInt64, tx: UInt64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len: size_t = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &len, nil, 0) == 0, len > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: len)
        guard sysctl(&mib, UInt32(mib.count), &buf, &len, nil, 0) == 0 else { return nil }

        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var offset = 0
        buf.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset + MemoryLayout<if_msghdr>.size <= len {
                let hdr = base.advanced(by: offset).assumingMemoryBound(to: if_msghdr.self).pointee
                let msgLen = Int(hdr.ifm_msglen)
                guard msgLen > 0, offset + msgLen <= len else { break }
                if Int32(hdr.ifm_type) == RTM_IFINFO2,
                   offset + MemoryLayout<if_msghdr2>.size <= len {
                    let hdr2 = base.advanced(by: offset).assumingMemoryBound(to: if_msghdr2.self).pointee
                    let flags = hdr2.ifm_flags
                    let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
                    let isLoopback = (flags & IFF_LOOPBACK) != 0
                    if isUp && !isLoopback {
                        var nameBuf = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                        if let cstr = if_indextoname(UInt32(hdr2.ifm_index), &nameBuf) {
                            let name = String(cString: cstr)
                            // Count physical Ethernet/Wi-Fi/Thunderbolt interfaces (en*), avoiding utun/lo double-counting.
                            if name.hasPrefix("en") {
                                rx &+= hdr2.ifm_data.ifi_ibytes
                                tx &+= hdr2.ifm_data.ifi_obytes
                            }
                        }
                    }
                }
                offset += msgLen
            }
        }
        return (rx, tx)
    }

    func sampleNetSpeedKBps() -> (rxKBps: Double, txKBps: Double) {
        let totals: (rx: UInt64, tx: UInt64)
        if let t64 = readInterfaceBytes64() {
            totals = t64
        } else {
            var ifaddr: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (0, 0) }
            defer { freeifaddrs(first) }
            var rx: UInt64 = 0
            var tx: UInt64 = 0
            var cur: UnsafeMutablePointer<ifaddrs>? = first
            while let p = cur {
                let entry = p.pointee
                if let addr = entry.ifa_addr,
                   Int32(addr.pointee.sa_family) == AF_LINK,
                   let dataPtr = entry.ifa_data {
                    let name = String(cString: entry.ifa_name)
                    if name.hasPrefix("en") {
                        let ifd = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                        rx &+= UInt64(ifd.ifi_ibytes)
                        tx &+= UInt64(ifd.ifi_obytes)
                    }
                }
                cur = entry.ifa_next
            }
            totals = (rx, tx)
        }

        let now = ProcessInfo.processInfo.systemUptime
        defer {
            prevNetRx = totals.rx
            prevNetTx = totals.tx
            prevNetUptime = now
        }
        guard prevNetUptime > 0 else { return (0, 0) }
        let dt = now - prevNetUptime
        guard dt >= 0.05, totals.rx >= prevNetRx, totals.tx >= prevNetTx else { return (0, 0) }
        let rxKBps = Double(totals.rx - prevNetRx) / 1024.0 / dt
        let txKBps = Double(totals.tx - prevNetTx) / 1024.0 / dt
        return (rxKBps, txKBps)
    }

    // Native IOPowerSources + AppleSmartBattery IORegistry reader (15s cached; retries missing battery every 5m in case of transient IOKit errors).
    func sampleBattery(force: Bool = false) -> BatterySample {
        let now = Date()
        if !force && batteryMissCount >= 2 && now.timeIntervalSince(lastBatteryMissAt) < PulseBarPolicy.batteryProbeRetryTTLSec {
            return BatterySample(pct: -1, charging: false, onAC: false, healthPct: -1, cycles: -1, watts: nil, adapterWatts: nil)
        }
        if !force, let c = cachedBattery, now.timeIntervalSince(lastBatteryAt) < PulseBarPolicy.hostBatteryCacheTTLSec {
            return c
        }

        var pct = -1
        var charging = false
        var onAC = false
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for ps in list {
                guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
                let type = desc[kIOPSTypeKey as String] as? String ?? ""
                if type == (kIOPSInternalBatteryType as String) {
                    let cur = desc[kIOPSCurrentCapacityKey as String] as? Int ?? 0
                    let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int ?? 100
                    pct = maxCap > 0 ? Int((Double(cur) * 100.0 / Double(maxCap)).rounded()) : cur
                    let state = desc[kIOPSPowerSourceStateKey as String] as? String ?? ""
                    charging = desc[kIOPSIsChargingKey as String] as? Bool ?? false
                    onAC = (state == (kIOPSACPowerValue as String))
                    break
                }
            }
        }

        if pct < 0 {
            batteryMissCount += 1
            lastBatteryMissAt = now
            let desktop = BatterySample(pct: -1, charging: false, onAC: false, healthPct: -1, cycles: -1, watts: nil, adapterWatts: nil)
            cachedBattery = desktop
            lastBatteryAt = now
            return desktop
        }
        batteryMissCount = 0

        var healthPct = -1
        var cycles = -1
        var liveWatts: Double?
        var adapterWatts: Int?
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if svc != 0 {
            defer { IOObjectRelease(svc) }
            var propsRef: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(svc, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dict = propsRef?.takeRetainedValue() as? [String: Any] {
                if let cy = dict["CycleCount"] as? Int { cycles = cy }
                let rawMax = (dict["AppleRawMaxCapacity"] as? Double) ?? (dict["NominalChargeCapacity"] as? Double) ?? 0
                let design = (dict["DesignCapacity"] as? Double) ?? 0
                if rawMax > 0 && design > 0 {
                    healthPct = min(100, Int((rawMax * 100.0 / design).rounded()))
                }
                if let voltMV = dict["Voltage"] as? Double, voltMV > 0,
                   let rawAmp = dict["InstantAmperage"] as? Int {
                    let signedAmp = Double(Int64(bitPattern: UInt64(bitPattern: Int64(rawAmp))))
                    let w = (voltMV * signedAmp) / 1_000_000.0
                    if abs(w) < 250 {
                        liveWatts = (w * 10.0).rounded() / 10.0
                    }
                }
                if let ad = dict["AdapterDetails"] as? [String: Any], let aw = ad["Watts"] as? Int, aw > 0 {
                    adapterWatts = aw
                }
            }
        }

        let sample = BatterySample(pct: pct, charging: charging, onAC: onAC, healthPct: healthPct, cycles: cycles, watts: liveWatts, adapterWatts: adapterWatts)
        cachedBattery = sample
        lastBatteryAt = Date()
        return sample
    }

    private struct IOHIDThermalSymbols {
        typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
        typealias CopySvcFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
        typealias CopyPropFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
        typealias CopyEvFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
        typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double

        let create: CreateFn
        let copySvc: CopySvcFn
        let copyProp: CopyPropFn
        let copyEv: CopyEvFn
        let getFloat: GetFloatFn
    }

    private static let iohidThermal: IOHIDThermalSymbols? = {
        guard let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let createSym = dlsym(h, "IOHIDEventSystemClientCreate"),
              let copySvcSym = dlsym(h, "IOHIDEventSystemClientCopyServices"),
              let copyPropSym = dlsym(h, "IOHIDServiceClientCopyProperty"),
              let copyEvSym = dlsym(h, "IOHIDServiceClientCopyEvent"),
              let getFloatSym = dlsym(h, "IOHIDEventGetFloatValue") else {
            return nil
        }
        return IOHIDThermalSymbols(
            create: unsafeBitCast(createSym, to: IOHIDThermalSymbols.CreateFn.self),
            copySvc: unsafeBitCast(copySvcSym, to: IOHIDThermalSymbols.CopySvcFn.self),
            copyProp: unsafeBitCast(copyPropSym, to: IOHIDThermalSymbols.CopyPropFn.self),
            copyEv: unsafeBitCast(copyEvSym, to: IOHIDThermalSymbols.CopyEvFn.self),
            getFloat: unsafeBitCast(getFloatSym, to: IOHIDThermalSymbols.GetFloatFn.self)
        )
    }()

    // Exact Apple Silicon SoC Die Temperature (°C) via IOHIDEventSystemClient (0 leaks, 6s cached, 5m backoff when no sensors match).
    func sampleSoCTemperature(force: Bool = false) -> Double? {
        let now = Date()
        let ttl = socTempMissCount >= 3 ? PulseBarPolicy.socTempEmptyBackoffSec : PulseBarPolicy.socTempCacheTTLSec
        if !force && now.timeIntervalSince(lastSoCTempAt) < ttl {
            return cachedSoCTempC
        }
        guard let sym = Self.iohidThermal else {
            lastSoCTempAt = now
            socTempMissCount = 3
            return cachedSoCTempC
        }

        var measured: Double?
        autoreleasepool {
            guard let client = sym.create(kCFAllocatorDefault)?.takeRetainedValue(),
                  let rawArr = sym.copySvc(client)?.takeRetainedValue() else { return }
            let arr = rawArr as [AnyObject]
            var dieTemps: [Double] = []
            for s in arr {
                if let prod = sym.copyProp(s, "Product" as CFString)?.takeRetainedValue() as? String,
                   (prod.contains("PMU tdie") || prod.contains("pACC MTR Temp") || prod.contains("eACC MTR Temp") || prod.contains("SOC MTR Temp")),
                   let ev = sym.copyEv(s, 15, 0, 0)?.takeRetainedValue() {
                    let t = sym.getFloat(ev, 15 << 16)
                    if t > 15 && t < 125 { dieTemps.append(t) }
                }
            }
            if !dieTemps.isEmpty {
                let avg = dieTemps.reduce(0, +) / Double(dieTemps.count)
                measured = (avg * 10.0).rounded() / 10.0
            }
        }
        lastSoCTempAt = now
        if let m = measured {
            cachedSoCTempC = m
            socTempMissCount = 0
        } else {
            socTempMissCount += 1
        }
        return measured ?? cachedSoCTempC
    }

    // Zero-subprocess Top CPU, Top Memory & Active AI Agent scanner via XNU `proc_listallpids` + `proc_pidinfo` + `proc_pid_rusage` (~0.2ms).
    func sampleProcesses(limit: Int = 3) -> ProcessScanSample {
        let countGuess = proc_listallpids(nil, 0)
        guard countGuess > 0 else {
            return ProcessScanSample(topCPU: [], topMem: [], activeAgents: [])
        }
        var pids = [Int32](repeating: 0, count: Int(countGuess) + 32)
        let byteSize = Int32(pids.count * MemoryLayout<Int32>.stride)
        let actualBytes = proc_listallpids(&pids, byteSize)
        guard actualBytes > 0 else {
            return ProcessScanSample(topCPU: [], topMem: [], activeAgents: [])
        }
        let pidCount = min(pids.count, Int(actualBytes) / MemoryLayout<Int32>.stride)

        let now = ProcessInfo.processInfo.systemUptime
        let dt = prevProcUptime > 0 ? (now - prevProcUptime) : 0
        var nextCPUNs = Dictionary<Int32, UInt64>(minimumCapacity: pidCount)
        var nextNames = Dictionary<Int32, String>(minimumCapacity: pidCount)
        var agentFound = [Bool](repeating: false, count: Self.knownAgents.count)
        var items: [ProcInfo] = []
        items.reserveCapacity(pidCount)

        let tbNumer = UInt64(Self.timebaseInfo.numer)
        let tbDenom = UInt64(Self.timebaseInfo.denom)
        let tiSize = Int32(MemoryLayout<proc_taskinfo>.stride)
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)

        let selfPID = getpid()
        for idx in 0..<pidCount {
            let pid = pids[idx]
            if pid <= 0 || pid == selfPID { continue }

            var ti = proc_taskinfo()
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, tiSize) == tiSize else { continue }

            let totalTicks = ti.pti_total_user &+ ti.pti_total_system
            let totalNs = (totalTicks / tbDenom) &* tbNumer &+ ((totalTicks % tbDenom) &* tbNumer) / tbDenom
            nextCPUNs[pid] = totalNs

            var cpuPct = 0.0
            if dt >= 0.08, let prevNs = prevProcCPUNs[pid], totalNs >= prevNs {
                cpuPct = Double(totalNs - prevNs) / (dt * 1_000_000_000.0) * 100.0
            }

            let name: String
            if let cached = pidNameCache[pid] {
                name = cached
            } else {
                let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
                if pathLen > 0 {
                    let full = String(cString: pathBuf)
                    name = (full as NSString).lastPathComponent
                } else {
                    var bsd = proc_bsdinfo()
                    let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
                    if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize {
                        let bName = withUnsafePointer(to: bsd.pbi_name) {
                            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { String(cString: $0) }
                        }
                        if !bName.isEmpty {
                            name = bName
                        } else {
                            name = withUnsafePointer(to: bsd.pbi_comm) {
                                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { String(cString: $0) }
                            }
                        }
                    } else {
                        continue
                    }
                }
            }
            if name.isEmpty { continue }
            nextNames[pid] = name

            let low = name.lowercased()
            for (i, ag) in Self.knownAgents.enumerated() where !agentFound[i] {
                if low.contains(ag.matchKey) {
                    agentFound[i] = true
                }
            }

            let memMB = Self.processFootprintMB(pid: pid) ?? (Double(ti.pti_resident_size) / (1024.0 * 1024.0))
            items.append(ProcInfo(pid: pid, name: name, cpuPct: cpuPct, memMB: memMB))
        }

        prevProcCPUNs = nextCPUNs
        pidNameCache = nextNames
        prevProcUptime = now

        var activeAgents: [String] = []
        for (i, ag) in Self.knownAgents.enumerated() where agentFound[i] {
            activeAgents.append(ag.displayName)
        }

        let topCPU = Array(
            items.sorted {
                if abs($0.cpuPct - $1.cpuPct) > 0.05 { return $0.cpuPct > $1.cpuPct }
                return $0.memMB > $1.memMB
            }.prefix(limit)
        )
        let topMem = Array(
            items.sorted {
                if abs($0.memMB - $1.memMB) > 0.1 { return $0.memMB > $1.memMB }
                return $0.cpuPct > $1.cpuPct
            }.prefix(limit)
        )

        return ProcessScanSample(topCPU: topCPU, topMem: topMem, activeAgents: activeAgents)
    }

    // Re-anchors per-PID CPU nanosecond counters after window creation completes so opening UI burst is excluded.
    func resetProcessCPUBaseline() {
        _ = sampleProcesses(limit: 1)
    }

    // Exact macOS Activity Monitor per-process "Memory" (ri_phys_footprint via proc_pid_rusage, ~0.002ms, zero subprocesses).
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

    // MARK: - Protected System Process Guard & Safe PID-Verified Stop

    private static let protectedProcessNames: Set<String> = [
        "kernel_task", "launchd", "windowserver", "loginwindow", "dock", "finder",
        "systemuiserver", "controlcenter", "pulsebar", "surge", "surge-Setapp",
        "coreaudiod", "bluetoothd", "mds_stores", "sysmond", "configd", "trustd",
        "securityd", "opendirectoryd", "powerd", "notifyd", "cfprefsd", "orca", "antigravity"
    ]

    static func isProtectedProcess(pid: Int32?, name: String) -> Bool {
        guard let p = pid, p > 1 else { return true }
        if p == getpid() { return true }
        if protectedProcessNames.contains(name.lowercased()) { return true }
        var bsd = proc_bsdinfo()
        let sz = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &bsd, sz) == sz else { return true }
        return bsd.pbi_uid != getuid()
    }

    static func processPath(pid: Int32?) -> String? {
        guard let p = pid, p > 0 else { return nil }
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(p, &pathBuf, UInt32(pathBuf.count)) > 0 else { return nil }
        return String(cString: pathBuf)
    }

    static func safeTerminateProcess(pid: Int32, expectedName: String) -> (ok: Bool, message: String) {
        if isProtectedProcess(pid: pid, name: expectedName) {
            return (false, "受保护进程，已拦截")
        }
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        var liveName = ""
        if proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 {
            liveName = (String(cString: pathBuf) as NSString).lastPathComponent
        }
        if !liveName.isEmpty && liveName != expectedName {
            return (false, "进程 PID 已变化，请刷新后再试")
        }
        if Darwin.kill(pid, SIGTERM) == 0 {
            return (true, "已停止 \(expectedName)")
        }
        return (false, errno == ESRCH ? "\(expectedName) 已退出" : "无法停止 \(expectedName)")
    }
}
