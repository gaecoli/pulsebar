import Foundation
import Observation
import AppKit
import CoreGraphics
import CoreAudio
import IOKit
import IOKit.ps
import Darwin

// MARK: - On-Demand Hardware Controller (Zero Background Polling: 0% CPU when panel is closed)
// Handles:
// 1. Built-in & External Display brightness (DisplayServices + Apple Silicon IOAVService DDC/CI + software Gamma fallback)
// 2. CoreAudio default output device switching
// 3. IOKit HID Bluetooth peripheral battery levels
// 4. ProcessInfo thermal pressure state

@Observable
final class HardwareController {
    static let shared = HardwareController()

    enum BrightnessMode: String {
        case appleNative = "原生"
        case ddcHardware = "硬件 DDC"
        case softwareGamma = "软件调光"
    }

    struct VCPChoice: Identifiable, Equatable {
        let code: UInt16
        let label: String
        var id: UInt16 { code }
    }

    struct DisplayItem: Identifiable, Equatable {
        let id: CGDirectDisplayID
        let name: String
        let isBuiltIn: Bool
        var brightness: Double // 0.0 ... 1.0
        var mode: BrightnessMode
        var inputSources: [VCPChoice] = []
        var currentInput: UInt16? = nil
        var displayModes: [VCPChoice] = []
        var displayModeVCP: UInt8 = 0xDC
        var currentDisplayMode: UInt16? = nil
    }

    struct AudioOutputItem: Identifiable, Equatable {
        let id: AudioDeviceID
        let name: String
        let isDefault: Bool
        var volume: Double = 0.5
        var isMuted: Bool = false
        var canControlVolume: Bool = false
    }

    struct BTPeripheralItem: Identifiable, Equatable {
        let id: String
        let name: String
        let kind: String // "keyboard", "mouse", "trackpad", "headphones", "speaker", "gamepad", "other"
        let percent: Int?
        let detail: String? // e.g. "L 90% · R 85% · 盒 70%" for AirPods
        var isCharging: Bool = false
    }

    var displays: [DisplayItem] = []
    var audioOutputs: [AudioOutputItem] = []
    var audioInputs: [AudioOutputItem] = []
    var lockedInputName: String? = UserDefaults.standard.string(forKey: "PulseBarLockedAudioInputName")
    var btBatteries: [BTPeripheralItem] = []
    var thermalState: ProcessInfo.ThermalState = .nominal

    @ObservationIgnored private var audioInputListenerInstalled = false

    var hasExternalDisplay: Bool {
        displays.contains { !$0.isBuiltIn }
    }

    private struct CachedDDCCaps {
        let inputs: [VCPChoice]
        let modes: [VCPChoice]
        let modeVCP: UInt8
    }

    @ObservationIgnored private let hwQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.hw", qos: .userInitiated)
    @ObservationIgnored private var ddcServices: [CGDirectDisplayID: UnsafeMutableRawPointer] = [:]
    @ObservationIgnored private var ddcCapsCache: [CGDirectDisplayID: CachedDDCCaps] = [:]
    @ObservationIgnored private var ddcWorkItems: [CGDirectDisplayID: DispatchWorkItem] = [:]
    @ObservationIgnored private var softwareGammaValues: [CGDirectDisplayID: Double] = [:]

    // Dynamically resolved Apple private symbols (zero private header dependency)
    private typealias DSGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DSSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias IOAVCreateFn = @convention(c) (CFAllocator?, io_service_t) -> UnsafeMutableRawPointer?
    private typealias IOAVWriteI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias IOAVReadI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias IOPSCopyByTypeFn = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?

    @ObservationIgnored private let dsGetBrightness: DSGetBrightnessFn?
    @ObservationIgnored private let dsSetBrightness: DSSetBrightnessFn?
    @ObservationIgnored private let ioavCreate: IOAVCreateFn?
    @ObservationIgnored private let ioavWriteI2C: IOAVWriteI2CFn?
    @ObservationIgnored private let ioavReadI2C: IOAVReadI2CFn?
    @ObservationIgnored private let iopsCopyByType: IOPSCopyByTypeFn?

    private init() {
        if let dsHandle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY) {
            dsGetBrightness = dlsym(dsHandle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: DSGetBrightnessFn.self) }
            dsSetBrightness = dlsym(dsHandle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: DSSetBrightnessFn.self) }
        } else {
            dsGetBrightness = nil
            dsSetBrightness = nil
        }
        if let ioHandle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) {
            ioavCreate = dlsym(ioHandle, "IOAVServiceCreateWithService").map { unsafeBitCast($0, to: IOAVCreateFn.self) }
            ioavWriteI2C = dlsym(ioHandle, "IOAVServiceWriteI2C").map { unsafeBitCast($0, to: IOAVWriteI2CFn.self) }
            ioavReadI2C = dlsym(ioHandle, "IOAVServiceReadI2C").map { unsafeBitCast($0, to: IOAVReadI2CFn.self) }
            iopsCopyByType = dlsym(ioHandle, "IOPSCopyPowerSourcesByType").map { unsafeBitCast($0, to: IOPSCopyByTypeFn.self) }
        } else {
            ioavCreate = nil
            ioavWriteI2C = nil
            ioavReadI2C = nil
            iopsCopyByType = nil
        }
    }

    // Ultra-fast (<1ms, 0 subprocess, 0 TCC popup) Bluetooth accessory battery refresh for Overview tab.
    func refreshBluetoothBatteriesFast() {
        hwQueue.async { [weak self] in
            guard let self else { return }
            let fast = self.probeAccessoryPowerSources()
            DispatchQueue.main.async {
                if !fast.isEmpty || self.btBatteries.isEmpty {
                    self.btBatteries = fast
                }
            }
        }
    }

    // Called ONLY when popover opens or user taps refresh — never on a background timer.
    func refreshOnOpen(forceCapabilities: Bool = false) {
        let thermal = ProcessInfo.processInfo.thermalState
        let screenNames = Self.collectScreenNamesOnMain()
        hwQueue.async { [weak self] in
            guard let self else { return }
            if forceCapabilities {
                self.ddcCapsCache.removeAll()
            }
            let disps = self.probeDisplays(screenNames: screenNames)
            let audios = self.probeAudioDevices(scope: kAudioDevicePropertyScopeOutput)
            let inputs = self.probeAudioDevices(scope: kAudioDevicePropertyScopeInput)
            let bts = self.probeBluetoothBatteries()
            DispatchQueue.main.async {
                self.thermalState = thermal
                self.displays = disps
                self.audioOutputs = audios
                self.audioInputs = inputs
                self.btBatteries = bts
                if self.lockedInputName != nil {
                    self.installAudioInputLockIfNeeded()
                }
            }
        }
    }

    private static func collectScreenNamesOnMain() -> [CGDirectDisplayID: String] {
        var map: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                map[CGDirectDisplayID(num.uint32Value)] = screen.localizedName
            }
        }
        return map
    }

    // MARK: - Displays (Built-in + External DDC/CI + Software Gamma Fallback)

    private func probeDisplays(screenNames: [CGDirectDisplayID: String]) -> [DisplayItem] {
        var displayIDs = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &displayIDs, &count) == .success else { return [] }

        let activeIDs = Array(displayIDs.prefix(Int(count)))
        let externalAVServices = discoverExternalAVServices()
        var extIndex = 0
        var newDDCMap: [CGDirectDisplayID: UnsafeMutableRawPointer] = [:]
        var result: [DisplayItem] = []

        for did in activeIDs {
            let builtIn = CGDisplayIsBuiltin(did) != 0
            let rawName = screenNames[did] ?? (builtIn ? "内置显示器" : "外接显示器")
            let name = rawName.isEmpty ? (builtIn ? "内置显示器" : "外接显示器") : rawName

            // 1. Try native Apple DisplayServices first (works for Built-in + Studio Display + Pro Display XDR)
            var nativeVal: Float = 0.5
            if let getFn = dsGetBrightness, getFn(did, &nativeVal) == 0, nativeVal >= 0, nativeVal <= 1 {
                result.append(DisplayItem(id: did, name: name, isBuiltIn: builtIn, brightness: Double(nativeVal), mode: .appleNative))
                continue
            }

            // 2. External display: try Apple Silicon IOAVService DDC/CI (VCP 0x10 Luminance + dynamic 0xF3 Capabilities)
            if !builtIn, extIndex < externalAVServices.count {
                let svc = externalAVServices[extIndex]
                extIndex += 1
                if let (cur, maxVal) = readDDCVCP(service: svc, vcp: 0x10), maxVal > 0 {
                    newDDCMap[did] = svc
                    let pct = min(max(Double(cur) / Double(maxVal), 0), 1)
                    // Dynamically query monitor's own VESA DDC/CI Capabilities (0xF3) once per monitor (never hardcoded!)
                    let caps: CachedDDCCaps
                    if let cached = ddcCapsCache[did] {
                        caps = cached
                    } else {
                        caps = probeDDCCapabilities(service: svc)
                        ddcCapsCache[did] = caps
                    }
                    let curInput: UInt16? = caps.inputs.isEmpty ? nil : readDDCVCP(service: svc, vcp: 0x60)?.0
                    let curMode: UInt16? = caps.modes.isEmpty ? nil : readDDCVCP(service: svc, vcp: caps.modeVCP)?.0
                    result.append(DisplayItem(
                        id: did,
                        name: name,
                        isBuiltIn: false,
                        brightness: pct,
                        mode: .ddcHardware,
                        inputSources: caps.inputs,
                        currentInput: curInput,
                        displayModes: caps.modes,
                        displayModeVCP: caps.modeVCP,
                        currentDisplayMode: curMode
                    ))
                    continue
                }
            }

            // 3. Fallback: software Gamma dimming (works universally on any monitor/HDMI adapter)
            let soft = softwareGammaValues[did] ?? 1.0
            result.append(DisplayItem(id: did, name: name, isBuiltIn: builtIn, brightness: soft, mode: .softwareGamma))
        }

        // Release old retained CFTypeRefs that are no longer needed
        for (_, ptr) in ddcServices {
            Unmanaged<AnyObject>.fromOpaque(ptr).release()
        }
        ddcServices = newDDCMap
        // Retain kept services, release unused ones
        for svc in externalAVServices {
            let kept = newDDCMap.values.contains { $0 == svc }
            if !kept {
                Unmanaged<AnyObject>.fromOpaque(svc).release()
            }
        }

        // Sort: external displays first so they are immediately reachable, then built-in
        return result.sorted { (!$0.isBuiltIn && $1.isBuiltIn) }
    }

    func setBrightness(displayID: CGDirectDisplayID, value: Double) {
        let clamped = min(max(value, 0.05), 1.0)
        if let idx = displays.firstIndex(where: { $0.id == displayID }) {
            displays[idx].brightness = clamped
        }
        let mode = displays.first(where: { $0.id == displayID })?.mode ?? .softwareGamma

        switch mode {
        case .appleNative:
            if let setFn = dsSetBrightness {
                _ = setFn(displayID, Float(clamped))
            }
        case .ddcHardware:
            // Debounce I2C writes slightly (35ms) while dragging slider for smooth, reliable DDC/CI
            ddcWorkItems[displayID]?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self, let svc = self.ddcServices[displayID] else { return }
                let target = UInt16(round(clamped * 100.0))
                self.writeDDCVCP(service: svc, vcp: 0x10, value: target)
            }
            ddcWorkItems[displayID] = item
            hwQueue.asyncAfter(deadline: .now() + 0.035, execute: item)
        case .softwareGamma:
            softwareGammaValues[displayID] = clamped
            applySoftwareGamma(displayID: displayID, brightness: clamped)
        }
    }

    func setInputSource(displayID: CGDirectDisplayID, code: UInt16) {
        if let idx = displays.firstIndex(where: { $0.id == displayID }) {
            displays[idx].currentInput = code
        }
        hwQueue.async { [weak self] in
            guard let self, let svc = self.ddcServices[displayID] else { return }
            self.writeDDCVCP(service: svc, vcp: 0x60, value: code)
        }
    }

    func setDisplayMode(displayID: CGDirectDisplayID, vcp: UInt8, code: UInt16) {
        if let idx = displays.firstIndex(where: { $0.id == displayID }) {
            displays[idx].currentDisplayMode = code
        }
        hwQueue.async { [weak self] in
            guard let self, let svc = self.ddcServices[displayID] else { return }
            self.writeDDCVCP(service: svc, vcp: vcp, value: code)
        }
    }

    func syncAllDisplays(to value: Double) {
        for d in displays {
            setBrightness(displayID: d.id, value: value)
        }
    }

    private func applySoftwareGamma(displayID: CGDirectDisplayID, brightness: Double) {
        if brightness >= 0.995 {
            CGDisplayRestoreColorSyncSettings()
            return
        }
        let gain = CGGammaValue(max(0.22, min(1.0, brightness)))
        CGSetDisplayTransferByFormula(displayID, 0, gain, 1.0, 0, gain, 1.0, 0, gain, 1.0)
    }

    // MARK: - Apple Silicon IOAVService DDC/CI (VCP 0x10)

    private func discoverExternalAVServices() -> [UnsafeMutableRawPointer] {
        guard let createFn = ioavCreate else { return [] }
        var services: [UnsafeMutableRawPointer] = []
        guard let matching = IOServiceMatching("DCPAVServiceProxy") else { return [] }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }

        var obj = IOIteratorNext(iter)
        while obj != 0 {
            defer {
                IOObjectRelease(obj)
                obj = IOIteratorNext(iter)
            }
            // Skip built-in panel ("Embedded" location)
            if let locProp = IORegistryEntryCreateCFProperty(obj, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
               locProp.lowercased() == "embedded" {
                continue
            }
            if let av = createFn(kCFAllocatorDefault, obj) {
                services.append(av)
            }
        }
        return services
    }

    private func readDDCVCP(service: UnsafeMutableRawPointer, vcp: UInt8) -> (UInt16, UInt16)? {
        guard let writeFn = ioavWriteI2C, let readFn = ioavReadI2C else { return nil }
        // DDC/CI Get VCP Feature: [0x82, 0x01, vcp, checksum]
        var sendBuf: [UInt8] = [0x82, 0x01, vcp, 0x00]
        sendBuf[3] = 0x6E ^ 0x51 ^ sendBuf[0] ^ sendBuf[1] ^ sendBuf[2]

        for _ in 0..<2 {
            let wr = sendBuf.withUnsafeMutableBytes { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnError }
                return writeFn(service, 0x37, 0x51, base, UInt32(ptr.count))
            }
            if wr != kIOReturnSuccess {
                usleep(20_000)
                continue
            }
            usleep(40_000)
            var reply = [UInt8](repeating: 0, count: 12)
            let rd = reply.withUnsafeMutableBytes { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnError }
                return readFn(service, 0x37, 0x00, base, UInt32(ptr.count))
            }
            if rd == kIOReturnSuccess, reply[2] == 0x02, reply[3] == 0x00, reply[4] == vcp {
                let maxVal = (UInt16(reply[6]) << 8) | UInt16(reply[7])
                let curVal = (UInt16(reply[8]) << 8) | UInt16(reply[9])
                return (curVal, maxVal == 0 ? 100 : maxVal)
            }
            usleep(20_000)
        }
        return nil
    }

    private func writeDDCVCP(service: UnsafeMutableRawPointer, vcp: UInt8, value: UInt16) {
        guard let writeFn = ioavWriteI2C else { return }
        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        // DDC/CI Set VCP Feature: [0x84, 0x03, vcp, hi, lo, checksum]
        var sendBuf: [UInt8] = [0x84, 0x03, vcp, hi, lo, 0x00]
        sendBuf[5] = 0x6E ^ 0x51 ^ sendBuf[0] ^ sendBuf[1] ^ sendBuf[2] ^ sendBuf[3] ^ sendBuf[4]

        for _ in 0..<2 {
            let wr = sendBuf.withUnsafeMutableBytes { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnError }
                return writeFn(service, 0x37, 0x51, base, UInt32(ptr.count))
            }
            if wr == kIOReturnSuccess { break }
            usleep(15_000)
        }
    }

    // Dynamic VESA DDC/CI Capabilities Request (0xF3): reads exact VCP 0x60 (inputs) & 0xDC/0x14 (display modes) supported by the monitor.
    private func probeDDCCapabilities(service: UnsafeMutableRawPointer) -> CachedDDCCaps {
        guard let capStr = readDDCCapabilitiesString(service: service), !capStr.isEmpty else {
            return CachedDDCCaps(inputs: [], modes: [], modeVCP: 0xDC)
        }
        let vcpMap = Self.parseVCPCapabilities(capStr)

        let inputs: [VCPChoice] = (vcpMap[0x60] ?? []).map { code in
            VCPChoice(code: code, label: Self.inputSourceLabel(code))
        }
        if let dcCodes = vcpMap[0xDC], !dcCodes.isEmpty {
            let modes = dcCodes.map { VCPChoice(code: $0, label: Self.displayModeLabel($0)) }
            return CachedDDCCaps(inputs: inputs, modes: modes, modeVCP: 0xDC)
        }
        if let colorCodes = vcpMap[0x14], !colorCodes.isEmpty {
            let modes = colorCodes.map { VCPChoice(code: $0, label: Self.colorPresetLabel($0)) }
            return CachedDDCCaps(inputs: inputs, modes: modes, modeVCP: 0x14)
        }
        return CachedDDCCaps(inputs: inputs, modes: [], modeVCP: 0xDC)
    }

    private func readDDCCapabilitiesString(service: UnsafeMutableRawPointer) -> String? {
        guard let writeFn = ioavWriteI2C, let readFn = ioavReadI2C else { return nil }
        var bytes: [UInt8] = []
        var offset: UInt16 = 0

        for _ in 0..<24 {
            let hi = UInt8((offset >> 8) & 0xFF)
            let lo = UInt8(offset & 0xFF)
            // DDC/CI Capabilities Request: [0x83, 0xF3, offset_hi, offset_lo, checksum]
            var req: [UInt8] = [0x83, 0xF3, hi, lo, 0x00]
            req[4] = 0x6E ^ 0x51 ^ req[0] ^ req[1] ^ req[2] ^ req[3]

            let wr = req.withUnsafeMutableBytes { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnError }
                return writeFn(service, 0x37, 0x51, base, UInt32(ptr.count))
            }
            if wr != kIOReturnSuccess { break }
            usleep(40_000)

            var reply = [UInt8](repeating: 0, count: 38)
            let rd = reply.withUnsafeMutableBytes { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnError }
                return readFn(service, 0x37, 0x00, base, UInt32(ptr.count))
            }
            if rd != kIOReturnSuccess { break }
            // Reply format: [0x6E, 0x80|len, 0xE3, off_hi, off_lo, payload..., checksum]
            guard reply[2] == 0xE3 else { break }
            let totalLen = Int(reply[1] & 0x7F)
            let payloadLen = totalLen - 3
            if payloadLen <= 0 || 5 + payloadLen > reply.count { break }
            bytes.append(contentsOf: reply[5..<(5 + payloadLen)])
            offset &+= UInt16(payloadLen)
            if payloadLen < 32 { break }
        }
        guard !bytes.isEmpty else { return nil }
        return String(bytes: bytes, encoding: .ascii)
    }

    // Parses "vcp(10 12 14(05 06 08) 60(0F 11 12 1B) DC(00 02 03 05))" into [VCPCode: [ValueCodes]]
    private static func parseVCPCapabilities(_ cap: String) -> [UInt8: [UInt16]] {
        let lower = cap.lowercased()
        guard let vcpRange = lower.range(of: "vcp(") else { return [:] }
        var depth = 1
        var idx = vcpRange.upperBound
        var body = ""
        while idx < cap.endIndex && depth > 0 {
            let ch = cap[idx]
            if ch == "(" { depth += 1 }
            else if ch == ")" {
                depth -= 1
                if depth == 0 { break }
            }
            body.append(ch)
            idx = cap.index(after: idx)
        }

        var map: [UInt8: [UInt16]] = [:]
        var i = body.startIndex
        while i < body.endIndex {
            while i < body.endIndex && body[i].isWhitespace { i = body.index(after: i) }
            guard i < body.endIndex else { break }
            var tok = ""
            while i < body.endIndex && !body[i].isWhitespace && body[i] != "(" && body[i] != ")" {
                tok.append(body[i])
                i = body.index(after: i)
            }
            guard let vcpCode = UInt8(tok, radix: 16) else { continue }
            while i < body.endIndex && body[i].isWhitespace { i = body.index(after: i) }
            if i < body.endIndex && body[i] == "(" {
                i = body.index(after: i)
                var valsStr = ""
                var d = 1
                while i < body.endIndex && d > 0 {
                    let ch = body[i]
                    if ch == "(" { d += 1 }
                    else if ch == ")" {
                        d -= 1
                        if d == 0 { i = body.index(after: i); break }
                    }
                    valsStr.append(ch)
                    i = body.index(after: i)
                }
                let vals = valsStr.split(whereSeparator: { $0.isWhitespace }).compactMap { UInt16($0, radix: 16) }
                if !vals.isEmpty { map[vcpCode] = vals }
            }
        }
        return map
    }

    private static func inputSourceLabel(_ code: UInt16) -> String {
        switch code {
        case 0x01: return "VGA 1"
        case 0x02: return "VGA 2"
        case 0x03: return "DVI 1"
        case 0x04: return "DVI 2"
        case 0x0F: return "DP 1"
        case 0x10: return "DP 2"
        case 0x11: return "HDMI 1"
        case 0x12: return "HDMI 2"
        case 0x13: return "HDMI 3"
        case 0x14: return "HDMI 4"
        case 0x1A: return "USB-C 2"
        case 0x1B: return "USB-C"
        default: return String(format: "信号 0x%02X", code)
        }
    }

    private static func displayModeLabel(_ code: UInt16) -> String {
        switch code {
        case 0x00: return "标准"
        case 0x01: return "办公"
        case 0x02: return "混合"
        case 0x03: return "电影"
        case 0x04: return "自定义"
        case 0x05: return "游戏"
        case 0x06: return "运动"
        case 0x07: return "专业"
        case 0x08: return "风景"
        case 0x09: return "夜间"
        case 0x0A: return "节能"
        case 0x0B: return "护眼"
        default: return String(format: "模式 0x%02X", code)
        }
    }

    private static func colorPresetLabel(_ code: UInt16) -> String {
        switch code {
        case 0x01: return "sRGB"
        case 0x02: return "原生"
        case 0x04: return "5000K 暖色"
        case 0x05: return "6500K 标准"
        case 0x06: return "7500K"
        case 0x08: return "9300K 冷色"
        case 0x0B: return "自定义"
        default: return String(format: "色温 0x%02X", code)
        }
    }

    // MARK: - CoreAudio Output Switcher & Anti-HFP Input Lock (Event-Driven, Zero Polling)

    private func probeAudioDevices(scope: AudioObjectPropertyScope) -> [AudioOutputItem] {
        let defaultSel: AudioObjectPropertySelector = (scope == kAudioDevicePropertyScopeOutput)
            ? kAudioHardwarePropertyDefaultOutputDevice
            : kAudioHardwarePropertyDefaultInputDevice
        var defaultID = AudioDeviceID(0)
        var defaultSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: defaultSel,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultAddr, 0, nil, &defaultSize, &defaultID)

        var propAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &dataSize, &deviceIDs) == noErr else {
            return []
        }

        var items: [AudioOutputItem] = []
        for id in deviceIDs {
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streamAddr, 0, nil, &streamSize) == noErr, streamSize > 0 else { continue }
            let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(streamSize), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { rawPtr.deallocate() }
            guard AudioObjectGetPropertyData(id, &streamAddr, 0, nil, &streamSize, rawPtr) == noErr else { continue }
            let bufList = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
            var channels: UInt32 = 0
            for b in UnsafeMutableAudioBufferListPointer(bufList) { channels += b.mNumberChannels }
            if channels == 0 { continue }

            var nameAddr = AudioObjectPropertyAddress(
                mSelector: kAudioObjectPropertyName,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfName: CFString = "" as CFString
            var nameSize = UInt32(MemoryLayout<CFString>.size)
            let ok = withUnsafeMutablePointer(to: &cfName) { ptr in
                AudioObjectGetPropertyData(id, &nameAddr, 0, nil, &nameSize, ptr) == noErr
            }
            let name = ok ? (cfName as String) : "Audio #\(id)"
            let (vol, muted, canVol) = Self.readAudioVolume(deviceID: id, scope: scope)
            items.append(AudioOutputItem(id: id, name: name, isDefault: id == defaultID, volume: vol, isMuted: muted, canControlVolume: canVol))
        }
        return items
    }

    private static func readAudioVolume(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> (volume: Double, muted: Bool, canControl: Bool) {
        var vol: Float32 = 0.5
        var volSize = UInt32(MemoryLayout<Float32>.size)
        var canControl = false

        var mainAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &mainAddr),
           AudioObjectGetPropertyData(deviceID, &mainAddr, 0, nil, &volSize, &vol) == noErr {
            var settable: DarwinBoolean = false
            AudioObjectIsPropertySettable(deviceID, &mainAddr, &settable)
            canControl = settable.boolValue
        } else {
            // Stereo fallback (e.g. built-in speakers / AirPods expose L=1, R=2 rather than element 0)
            var ch1Addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: scope,
                mElement: 1
            )
            if AudioObjectHasProperty(deviceID, &ch1Addr),
               AudioObjectGetPropertyData(deviceID, &ch1Addr, 0, nil, &volSize, &vol) == noErr {
                var settable: DarwinBoolean = false
                AudioObjectIsPropertySettable(deviceID, &ch1Addr, &settable)
                canControl = settable.boolValue
            }
        }

        var muteVal: UInt32 = 0
        var muteSize = UInt32(MemoryLayout<UInt32>.size)
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &muteSize, &muteVal)
        }
        return (Double(min(max(vol, 0), 1)), muteVal != 0, canControl)
    }

    func setAudioOutputVolume(_ deviceID: AudioDeviceID, volume: Double) {
        let clamped = Float32(min(max(volume, 0.0), 1.0))
        if let idx = audioOutputs.firstIndex(where: { $0.id == deviceID }) {
            audioOutputs[idx].volume = Double(clamped)
            if clamped > 0.01 && audioOutputs[idx].isMuted {
                audioOutputs[idx].isMuted = false
            }
        }
        var v = clamped
        let sz = UInt32(MemoryLayout<Float32>.size)
        var mainAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var wrote = false
        var settable: DarwinBoolean = false
        if AudioObjectHasProperty(deviceID, &mainAddr),
           AudioObjectIsPropertySettable(deviceID, &mainAddr, &settable) == noErr, settable.boolValue {
            wrote = (AudioObjectSetPropertyData(deviceID, &mainAddr, 0, nil, sz, &v) == noErr)
        }
        if !wrote {
            for ch: UInt32 in [1, 2] {
                var chAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: ch
                )
                var chSettable: DarwinBoolean = false
                if AudioObjectHasProperty(deviceID, &chAddr),
                   AudioObjectIsPropertySettable(deviceID, &chAddr, &chSettable) == noErr, chSettable.boolValue {
                    _ = AudioObjectSetPropertyData(deviceID, &chAddr, 0, nil, sz, &v)
                }
            }
        }
        if clamped > 0.01 {
            setAudioOutputMute(deviceID, muted: false, updateLocal: false)
        }
    }

    func setAudioOutputMute(_ deviceID: AudioDeviceID, muted: Bool, updateLocal: Bool = true) {
        if updateLocal, let idx = audioOutputs.firstIndex(where: { $0.id == deviceID }) {
            audioOutputs[idx].isMuted = muted
        }
        var m: UInt32 = muted ? 1 : 0
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &addr) {
            _ = AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
        }
    }

    func setLockedAudioInput(_ dev: AudioOutputItem?) {
        if let d = dev {
            lockedInputName = d.name
            UserDefaults.standard.set(d.name, forKey: "PulseBarLockedAudioInputName")
            setDefaultAudioInput(d.id)
            installAudioInputLockIfNeeded()
        } else {
            lockedInputName = nil
            UserDefaults.standard.removeObject(forKey: "PulseBarLockedAudioInputName")
        }
    }

    private func setDefaultAudioInput(_ deviceID: AudioDeviceID) {
        var dev = deviceID
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &dev) == noErr {
            DispatchQueue.main.async {
                self.audioInputs = self.audioInputs.map {
                    AudioOutputItem(id: $0.id, name: $0.name, isDefault: $0.id == deviceID, volume: $0.volume, isMuted: $0.isMuted, canControlVolume: $0.canControlVolume)
                }
            }
        }
    }

    // Kernel-driven CoreAudio listener: zero CPU when idle; immediately restores locked mic if Bluetooth HFP hijacks input.
    private func installAudioInputLockIfNeeded() {
        guard !audioInputListenerInstalled else { return }
        audioInputListenerInstalled = true
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, hwQueue) { [weak self] _, _ in
            guard let self, let targetName = self.lockedInputName else { return }
            let inputs = self.probeAudioDevices(scope: kAudioDevicePropertyScopeInput)
            if let cur = inputs.first(where: { $0.isDefault }), cur.name == targetName { return }
            if let locked = inputs.first(where: { $0.name == targetName }) {
                self.setDefaultAudioInput(locked.id)
            }
        }
    }

    func setDefaultAudioOutput(_ deviceID: AudioDeviceID) {
        var dev = deviceID
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &dev
        )
        if status == noErr {
            audioOutputs = audioOutputs.map {
                AudioOutputItem(id: $0.id, name: $0.name, isDefault: $0.id == deviceID, volume: $0.volume, isMuted: $0.isMuted, canControlVolume: $0.canControlVolume)
            }
        }
    }

    // MARK: - Bluetooth Connected Devices & Batteries (IOPSCopyPowerSourcesByType(Accessories) + IOKit HID + SPBluetoothDataType)

    // Native macOS Battery Widget data source: IOPSCopyPowerSourcesByType(4 = Accessories).
    // Reads BLE mice (Logitech M240/MX), AirPods (L/R/Case), Magic peripherals, gamepads in <0.5ms with 0 TCC popups.
    func probeAccessoryPowerSources() -> [BTPeripheralItem] {
        guard let fn = iopsCopyByType,
              let blob = fn(4)?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return []
        }

        struct GroupAcc {
            var name: String
            var kind: String
            var mainPct: Int?
            var leftPct: Int?
            var rightPct: Int?
            var casePct: Int?
            var isCharging: Bool
        }

        var groups: [String: GroupAcc] = [:]
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any] else { continue }
            let psType = (d[kIOPSTypeKey as String] as? String) ?? ""
            if psType == (kIOPSInternalBatteryType as String) { continue }
            guard let rawName = d[kIOPSNameKey as String] as? String, !rawName.isEmpty else { continue }
            let cap = d[kIOPSCurrentCapacityKey as String] as? Int
            let validCap: Int? = (cap != nil && cap! >= 0 && cap! <= 100) ? cap : nil
            let category = (d["Accessory Category"] as? String) ?? psType
            let part = ((d["Part Identifier"] as? String) ?? "").lowercased()
            let charging = (d[kIOPSIsChargingKey as String] as? Bool) ?? false
            let accID = (d["Accessory Identifier"] as? String) ?? ""

            // Group multi-part AirPods/Beats by Accessory Identifier when present, else by normalized name
            let groupKey = (!part.isEmpty && !accID.isEmpty) ? accID.lowercased() : Self.normBTKey(rawName)
            let kind = Self.inferBTKind(name: rawName, minorType: category, usage: 0)

            var g = groups[groupKey] ?? GroupAcc(name: rawName, kind: kind, mainPct: nil, leftPct: nil, rightPct: nil, casePct: nil, isCharging: false)
            if charging { g.isCharging = true }
            if part == "left" {
                g.leftPct = validCap
                if g.kind == "other" { g.kind = "headphones" }
            } else if part == "right" {
                g.rightPct = validCap
                if g.kind == "other" { g.kind = "headphones" }
            } else if part == "case" {
                g.casePct = validCap
                if g.kind == "other" { g.kind = "headphones" }
            } else {
                if let c = validCap { g.mainPct = c }
            }
            groups[groupKey] = g
        }

        return groups.values.map { g in
            var parts: [String] = []
            if let l = g.leftPct { parts.append("L \(l)%") }
            if let r = g.rightPct { parts.append("R \(r)%") }
            if let c = g.casePct { parts.append("盒 \(c)%") }
            let detail = parts.isEmpty ? nil : parts.joined(separator: " · ")
            let pct = g.mainPct ?? ([g.leftPct, g.rightPct].compactMap { $0 }.min()) ?? g.casePct
            return BTPeripheralItem(id: g.name, name: g.name, kind: g.kind, percent: pct, detail: detail, isCharging: g.isCharging)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func probeBluetoothBatteries() -> [BTPeripheralItem] {
        var batteryByName: [String: Int] = [:]
        var byKey: [String: BTPeripheralItem] = [:]
        var hidDevices: [(name: String, kind: String, pct: Int?)] = []

        // 0. Native macOS Accessory PowerSources (IOPSCopyPowerSourcesByType(4)) — catches BLE mice, AirPods L/R/Case, Magic peripherals, gamepads!
        for acc in probeAccessoryPowerSources() {
            let norm = Self.normBTKey(acc.name)
            byKey[norm] = acc
            if let p = acc.percent { batteryByName[norm] = p }
        }

        // 0b. Opt-in legacy IOBluetoothDevice scan only (0 TCC popups by default)
        if UserDefaults.standard.bool(forKey: "PulseBarEnableLegacyIOBluetooth") {
            _ = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY)
            if let cls = NSClassFromString("IOBluetoothDevice") as? NSObject.Type,
               cls.responds(to: NSSelectorFromString("pairedDevices")),
               let paired = cls.perform(NSSelectorFromString("pairedDevices"))?.takeUnretainedValue() as? [NSObject] {
                for dev in paired where Self.readIOBTBool(dev, "isConnected") {
                    guard let name = (dev.value(forKey: "name") as? String), !name.isEmpty else { continue }
                    let norm = Self.normBTKey(name)
                    let single = Self.readIOBTByte(dev, "batteryPercentSingle")
                    let combined = Self.readIOBTByte(dev, "batteryPercentCombined")
                    let left = Self.readIOBTByte(dev, "batteryPercentLeft")
                    let right = Self.readIOBTByte(dev, "batteryPercentRight")
                    let pct = single ?? combined ?? ([left, right].compactMap { $0 }.min())
                    if let p = pct {
                        batteryByName[norm] = p
                    }
                    hidDevices.append((name, Self.inferBTKind(name: name, minorType: "", usage: 0), pct))
                }
            }
        }

        // 1. Fast in-process IOKit scan for AppleDeviceManagementHIDEventService + AppleHSBluetoothDevice + IOHIDDevice + IOBluetoothHIDDriver
        let batteryKeys = ["BatteryPercent", "BatteryPercentSingle", "BatteryPercentCombined"]
        for className in ["AppleDeviceManagementHIDEventService", "AppleHSBluetoothDevice", "IOHIDDevice", "IOBluetoothHIDDriver"] {
            guard let matching = IOServiceMatching(className) else { continue }
            var iter: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iter) }

            var obj = IOIteratorNext(iter)
            while obj != 0 {
                defer {
                    IOObjectRelease(obj)
                    obj = IOIteratorNext(iter)
                }
                let transport = (IORegistryEntryCreateCFProperty(obj, "Transport" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String) ?? ""
                var foundPct: Int?
                for bk in batteryKeys {
                    if let n = IORegistryEntrySearchCFProperty(obj, kIOServicePlane, bk as CFString, kCFAllocatorDefault, IOOptionBits(kIORegistryIterateRecursively)) as? NSNumber {
                        let v = n.intValue
                        if v >= 0 && v <= 100 { foundPct = v; break }
                    }
                }
                let isBT = transport.lowercased().contains("bluetooth")
                if !isBT && foundPct == nil { continue }

                guard let prod = IORegistryEntryCreateCFProperty(obj, "Product" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                      !prod.isEmpty else { continue }
                let usage = (IORegistryEntryCreateCFProperty(obj, "PrimaryUsage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
                let kind = Self.inferBTKind(name: prod, minorType: "", usage: usage)
                if let p = foundPct { batteryByName[Self.normBTKey(prod)] = p }
                hidDevices.append((prod, kind, foundPct))
            }
        }

        // 2. SPBluetoothDataType -json for complete connected Bluetooth list (BLE keyboards, mice, AirPods, speakers)
        if let json = Self.runSPBluetoothJSON() {
            for entry in json {
                guard let connected = entry["device_connected"] as? [[String: Any]] else { continue }
                for devDict in connected {
                    for (name, rawInfo) in devDict {
                        guard let info = rawInfo as? [String: Any] else { continue }
                        let minor = (info["device_minorType"] as? String) ?? ""
                        let kind = Self.inferBTKind(name: name, minorType: minor, usage: 0)
                        let norm = Self.normBTKey(name)
                        let prev = byKey[norm]
                        var spMain = Self.parsePct(info["device_batteryLevelMain"] as? String)
                            ?? Self.parsePct(info["device_batteryLevelSingle"] as? String)
                        if spMain == nil {
                            for (k, v) in info where k.lowercased().contains("battery") && !k.lowercased().contains("left") && !k.lowercased().contains("right") && !k.lowercased().contains("case") {
                                if let p = Self.parsePct(v as? String) { spMain = p; break }
                            }
                        }
                        let mainPct = spMain ?? prev?.percent ?? batteryByName[norm] ?? batteryByName.first(where: { $0.key.contains(norm) || norm.contains($0.key) })?.value
                        let leftPct = Self.parsePct(info["device_batteryLevelLeft"] as? String)
                        let rightPct = Self.parsePct(info["device_batteryLevelRight"] as? String)
                        let casePct = Self.parsePct(info["device_batteryLevelCase"] as? String)
                        var parts: [String] = []
                        if let l = leftPct { parts.append("L \(l)%") }
                        if let r = rightPct { parts.append("R \(r)%") }
                        if let c = casePct { parts.append("盒 \(c)%") }
                        let detail = parts.isEmpty ? prev?.detail : parts.joined(separator: " · ")
                        let effectivePct = mainPct ?? ([leftPct, rightPct].compactMap { $0 }.min())
                        byKey[norm] = BTPeripheralItem(
                            id: name,
                            name: name,
                            kind: kind == "other" ? (prev?.kind ?? "other") : kind,
                            percent: effectivePct,
                            detail: detail,
                            isCharging: prev?.isCharging ?? false
                        )
                    }
                }
            }
        }

        // 3. Merge any Bluetooth HID / PowerSource devices discovered in IOKit that weren't in SPBluetoothDataType
        for h in hidDevices {
            let norm = Self.normBTKey(h.name)
            if let existing = byKey[norm] {
                if existing.percent == nil, let p = h.pct ?? batteryByName[norm] {
                    byKey[norm] = BTPeripheralItem(id: existing.id, name: existing.name, kind: existing.kind, percent: p, detail: existing.detail, isCharging: existing.isCharging)
                }
            } else {
                byKey[norm] = BTPeripheralItem(id: h.name, name: h.name, kind: h.kind, percent: h.pct ?? batteryByName[norm], detail: nil, isCharging: false)
            }
        }

        return byKey.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func normBTKey(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func readIOBTBool(_ dev: NSObject, _ selectorName: String) -> Bool {
        let sel = NSSelectorFromString(selectorName)
        guard dev.responds(to: sel) else { return false }
        let imp = dev.method(for: sel)
        typealias Fn = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(imp, to: Fn.self)(dev, sel)
    }

    private static func readIOBTByte(_ dev: NSObject, _ selectorName: String) -> Int? {
        let sel = NSSelectorFromString(selectorName)
        guard dev.responds(to: sel) else { return nil }
        let imp = dev.method(for: sel)
        typealias Fn = @convention(c) (AnyObject, Selector) -> UInt8
        let val = Int(unsafeBitCast(imp, to: Fn.self)(dev, sel))
        return (val >= 1 && val <= 100) ? val : nil
    }

    private static func parsePct(_ raw: String?) -> Int? {
        guard let s = raw else { return nil }
        let digits = s.filter { $0.isNumber }
        guard let v = Int(digits), v >= 0, v <= 100 else { return nil }
        return v
    }

    private static func inferBTKind(name: String, minorType: String, usage: Int) -> String {
        let lower = (name + " " + minorType).lowercased()
        if lower.contains("trackpad") { return "trackpad" }
        if lower.contains("keyboard") || usage == 6 { return "keyboard" }
        if lower.contains("mouse") || usage == 2 { return "mouse" }
        if lower.contains("airpod") || lower.contains("headphone") || lower.contains("earbud") || lower.contains("buds") || lower.contains("beats") || lower.contains("audio battery case") { return "headphones" }
        if lower.contains("controller") || lower.contains("gamepad") || lower.contains("xbox") || lower.contains("dualsense") { return "gamepad" }
        if lower.contains("speaker") || lower.contains("audio") { return "speaker" }
        return "other"
    }

    private static func runSPBluetoothJSON() -> [[String: Any]]? {
        let (code, text) = PulseBarSystemOps.runProcess(
            path: "/usr/sbin/system_profiler",
            args: ["SPBluetoothDataType", "-json"],
            mergeStderr: false
        )
        guard code == 0,
              let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["SPBluetoothDataType"] as? [[String: Any]] else {
            return nil
        }
        return arr
    }

    // MARK: - Full-Screen Dead Pixel & Uniformity Tester (Zero Overhead When Idle)

    func startDeadPixelTest(displayID: CGDirectDisplayID) {
        DispatchQueue.main.async {
            DeadPixelTestController.shared.start(on: displayID)
        }
    }
}
