import Foundation
import AppKit
import CoreGraphics
import CoreAudio
import IOKit
import Darwin

// MARK: - On-Demand Hardware Controller (Zero Background Polling: 0% CPU when panel is closed)
// Handles:
// 1. Built-in & External Display brightness (DisplayServices + Apple Silicon IOAVService DDC/CI + software Gamma fallback)
// 2. CoreAudio default output device switching
// 3. IOKit HID Bluetooth peripheral battery levels
// 4. ProcessInfo thermal pressure state

final class HardwareController: ObservableObject {
    static let shared = HardwareController()

    enum BrightnessMode: String {
        case appleNative = "原生"
        case ddcHardware = "硬件 DDC"
        case softwareGamma = "软件调光"
    }

    struct DisplayItem: Identifiable, Equatable {
        let id: CGDirectDisplayID
        let name: String
        let isBuiltIn: Bool
        var brightness: Double // 0.0 ... 1.0
        var mode: BrightnessMode
    }

    struct AudioOutputItem: Identifiable, Equatable {
        let id: AudioDeviceID
        let name: String
        let isDefault: Bool
    }

    struct BTPeripheralItem: Identifiable, Equatable {
        let id: String
        let name: String
        let kind: String // "keyboard", "mouse", "headphones", "speaker", "other"
        let percent: Int?
        let detail: String? // e.g. "L 90% · R 85%" for AirPods
    }

    @Published var displays: [DisplayItem] = []
    @Published var audioOutputs: [AudioOutputItem] = []
    @Published var btBatteries: [BTPeripheralItem] = []
    @Published var thermalState: ProcessInfo.ThermalState = .nominal

    var hasExternalDisplay: Bool {
        displays.contains { !$0.isBuiltIn }
    }

    private let hwQueue = DispatchQueue(label: "dev.gaecoli.pulsebar.hw", qos: .userInitiated)
    private var ddcServices: [CGDirectDisplayID: UnsafeMutableRawPointer] = [:]
    private var ddcWorkItems: [CGDirectDisplayID: DispatchWorkItem] = [:]
    private var softwareGammaValues: [CGDirectDisplayID: Double] = [:]

    // Dynamically resolved Apple private symbols (zero private header dependency)
    private typealias DSGetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias DSSetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias IOAVCreateFn = @convention(c) (CFAllocator?, io_service_t) -> UnsafeMutableRawPointer?
    private typealias IOAVWriteI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    private typealias IOAVReadI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

    private let dsGetBrightness: DSGetBrightnessFn?
    private let dsSetBrightness: DSSetBrightnessFn?
    private let ioavCreate: IOAVCreateFn?
    private let ioavWriteI2C: IOAVWriteI2CFn?
    private let ioavReadI2C: IOAVReadI2CFn?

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
        } else {
            ioavCreate = nil
            ioavWriteI2C = nil
            ioavReadI2C = nil
        }
    }

    // Called ONLY when popover opens or user taps refresh — never on a background timer.
    func refreshOnOpen() {
        let thermal = ProcessInfo.processInfo.thermalState
        let screenNames = Self.collectScreenNamesOnMain()
        hwQueue.async { [weak self] in
            guard let self else { return }
            let disps = self.probeDisplays(screenNames: screenNames)
            let audios = self.probeAudioOutputs()
            let bts = self.probeBluetoothBatteries()
            DispatchQueue.main.async {
                self.thermalState = thermal
                self.displays = disps
                self.audioOutputs = audios
                self.btBatteries = bts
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

            // 2. External display: try Apple Silicon IOAVService DDC/CI (VCP 0x10 Luminance)
            if !builtIn, extIndex < externalAVServices.count {
                let svc = externalAVServices[extIndex]
                extIndex += 1
                if let (cur, maxVal) = readDDCBrightness(service: svc), maxVal > 0 {
                    newDDCMap[did] = svc
                    let pct = min(max(Double(cur) / Double(maxVal), 0), 1)
                    result.append(DisplayItem(id: did, name: name, isBuiltIn: false, brightness: pct, mode: .ddcHardware))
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
                self.writeDDCBrightness(service: svc, value: target)
            }
            ddcWorkItems[displayID] = item
            hwQueue.asyncAfter(deadline: .now() + 0.035, execute: item)
        case .softwareGamma:
            softwareGammaValues[displayID] = clamped
            applySoftwareGamma(displayID: displayID, brightness: clamped)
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

    private func readDDCBrightness(service: UnsafeMutableRawPointer) -> (UInt16, UInt16)? {
        guard let writeFn = ioavWriteI2C, let readFn = ioavReadI2C else { return nil }
        // DDC/CI Get VCP Feature 0x10 (Luminance): [0x82, 0x01, 0x10, checksum]
        // Checksum = (0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10)
        var sendBuf: [UInt8] = [0x82, 0x01, 0x10, 0x00]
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
            if rd == kIOReturnSuccess, reply[2] == 0x02, reply[3] == 0x00, reply[4] == 0x10 {
                let maxVal = (UInt16(reply[6]) << 8) | UInt16(reply[7])
                let curVal = (UInt16(reply[8]) << 8) | UInt16(reply[9])
                return (curVal, maxVal == 0 ? 100 : maxVal)
            }
            usleep(20_000)
        }
        return nil
    }

    private func writeDDCBrightness(service: UnsafeMutableRawPointer, value: UInt16) {
        guard let writeFn = ioavWriteI2C else { return }
        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        // DDC/CI Set VCP Feature 0x10: [0x84, 0x03, 0x10, hi, lo, checksum]
        var sendBuf: [UInt8] = [0x84, 0x03, 0x10, hi, lo, 0x00]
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

    // MARK: - CoreAudio Output Switcher

    private func probeAudioOutputs() -> [AudioOutputItem] {
        var defaultID = AudioDeviceID(0)
        var defaultSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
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

        var outputs: [AudioOutputItem] = []
        for id in deviceIDs {
            // Check output stream count
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streamAddr, 0, nil, &streamSize) == noErr, streamSize > 0 else { continue }
            let rawPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(streamSize), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { rawPtr.deallocate() }
            guard AudioObjectGetPropertyData(id, &streamAddr, 0, nil, &streamSize, rawPtr) == noErr else { continue }
            let bufList = rawPtr.assumingMemoryBound(to: AudioBufferList.self)
            var outChannels: UInt32 = 0
            let buffers = UnsafeMutableAudioBufferListPointer(bufList)
            for b in buffers { outChannels += b.mNumberChannels }
            if outChannels == 0 { continue }

            // Fetch device name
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
            outputs.append(AudioOutputItem(id: id, name: name, isDefault: id == defaultID))
        }
        return outputs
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
                AudioOutputItem(id: $0.id, name: $0.name, isDefault: $0.id == deviceID)
            }
        }
    }

    // MARK: - Bluetooth Connected Devices & Batteries (IOKit HID + SPBluetoothDataType, zero TCC prompts)

    private func probeBluetoothBatteries() -> [BTPeripheralItem] {
        var batteryByName: [String: Int] = [:]
        var hidDevices: [(name: String, kind: String, pct: Int?)] = []

        // 1. Fast in-process IOKit scan for AppleDeviceManagementHIDEventService + Bluetooth IOHIDDevice
        for className in ["AppleDeviceManagementHIDEventService", "IOHIDDevice"] {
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
                let pctNum = IORegistryEntryCreateCFProperty(obj, "BatteryPercent" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
                let isBT = transport.lowercased().contains("bluetooth")
                if !isBT && pctNum == nil { continue }

                guard let prod = IORegistryEntryCreateCFProperty(obj, "Product" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String,
                      !prod.isEmpty else { continue }
                let usage = (IORegistryEntryCreateCFProperty(obj, "PrimaryUsage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
                let kind = Self.inferBTKind(name: prod, minorType: "", usage: usage)
                let pct: Int? = (pctNum != nil && pctNum!.intValue >= 0 && pctNum!.intValue <= 100) ? pctNum!.intValue : nil
                if let p = pct { batteryByName[prod.lowercased()] = p }
                hidDevices.append((prod, kind, pct))
            }
        }

        // 2. SPBluetoothDataType -json for complete connected Bluetooth list (BLE keyboards, mice, AirPods, speakers)
        var byKey: [String: BTPeripheralItem] = [:]
        if let json = Self.runSPBluetoothJSON() {
            for entry in json {
                guard let connected = entry["device_connected"] as? [[String: Any]] else { continue }
                for devDict in connected {
                    for (name, rawInfo) in devDict {
                        guard let info = rawInfo as? [String: Any] else { continue }
                        let minor = (info["device_minorType"] as? String) ?? ""
                        let kind = Self.inferBTKind(name: name, minorType: minor, usage: 0)
                        let mainPct = Self.parsePct(info["device_batteryLevelMain"] as? String)
                            ?? batteryByName[name.lowercased()]
                        let leftPct = Self.parsePct(info["device_batteryLevelLeft"] as? String)
                        let rightPct = Self.parsePct(info["device_batteryLevelRight"] as? String)
                        let casePct = Self.parsePct(info["device_batteryLevelCase"] as? String)
                        var parts: [String] = []
                        if let l = leftPct { parts.append("L \(l)%") }
                        if let r = rightPct { parts.append("R \(r)%") }
                        if let c = casePct { parts.append("盒 \(c)%") }
                        let detail = parts.isEmpty ? nil : parts.joined(separator: " · ")
                        let effectivePct = mainPct ?? ([leftPct, rightPct].compactMap { $0 }.min())
                        let key = name.lowercased()
                        byKey[key] = BTPeripheralItem(id: name, name: name, kind: kind, percent: effectivePct, detail: detail)
                    }
                }
            }
        }

        // 3. Merge any Bluetooth HID devices discovered in IOKit that weren't in SPBluetoothDataType
        for h in hidDevices {
            let key = h.name.lowercased()
            if byKey[key] == nil {
                byKey[key] = BTPeripheralItem(id: h.name, name: h.name, kind: h.kind, percent: h.pct ?? batteryByName[key], detail: nil)
            }
        }

        return byKey.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func parsePct(_ raw: String?) -> Int? {
        guard let s = raw else { return nil }
        let digits = s.filter { $0.isNumber }
        guard let v = Int(digits), v >= 0, v <= 100 else { return nil }
        return v
    }

    private static func inferBTKind(name: String, minorType: String, usage: Int) -> String {
        let lower = (name + " " + minorType).lowercased()
        if lower.contains("keyboard") || usage == 6 { return "keyboard" }
        if lower.contains("mouse") || lower.contains("trackpad") || usage == 2 { return "mouse" }
        if lower.contains("airpod") || lower.contains("headphone") || lower.contains("earbud") || lower.contains("buds") { return "headphones" }
        if lower.contains("speaker") || lower.contains("audio") { return "speaker" }
        return "other"
    }

    private static func runSPBluetoothJSON() -> [[String: Any]]? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        proc.arguments = ["SPBluetoothDataType", "-json"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        defer { try? pipe.fileHandleForReading.close() }
        guard (try? proc.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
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

// Lightweight borderless full-screen window cycling pure R/G/B/White/Black/Gray/Grid on a target display.
final class DeadPixelTestController {
    static let shared = DeadPixelTestController()

    fileprivate struct TestPattern {
        let name: String
        let hint: String
        let color: NSColor
        let isGrid: Bool
    }

    fileprivate static let patterns: [TestPattern] = [
        TestPattern(name: "纯黑", hint: "检测亮点 / 漏光", color: .black, isGrid: false),
        TestPattern(name: "纯白", hint: "检测暗点 / 坏点 / 偏色", color: .white, isGrid: false),
        TestPattern(name: "纯红", hint: "检测红色子像素", color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), isGrid: false),
        TestPattern(name: "纯绿", hint: "检测绿色子像素", color: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), isGrid: false),
        TestPattern(name: "纯蓝", hint: "检测蓝色子像素", color: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), isGrid: false),
        TestPattern(name: "50% 灰阶", hint: "检测均匀度 / 残影", color: NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1), isGrid: false),
        TestPattern(name: "校准网格", hint: "检测边缘与清晰度", color: .black, isGrid: true),
    ]

    private var window: DeadPixelWindow?

    func start(on displayID: CGDirectDisplayID) {
        stop()
        let screen = NSScreen.screens.first { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        } ?? NSScreen.main ?? NSScreen.screens.first
        guard let targetScreen = screen else { return }

        let win = DeadPixelWindow(
            contentRect: targetScreen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: targetScreen
        )
        win.level = .screenSaver
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.isOpaque = true
        win.hasShadow = false
        win.backgroundColor = .black

        let view = DeadPixelCanvasView(frame: NSRect(origin: .zero, size: targetScreen.frame.size))
        view.onClose = { [weak self] in self?.stop() }
        win.contentView = view
        win.setFrame(targetScreen.frame, display: true)
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }

    func stop() {
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
    }
}

private final class DeadPixelWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class DeadPixelCanvasView: NSView {
    var onClose: (() -> Void)?
    private var idx = 0
    private var showHUD = true
    private var hudWorkItem: DispatchWorkItem?

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scheduleHUDFade()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func scheduleHUDFade() {
        hudWorkItem?.cancel()
        showHUD = true
        needsDisplay = true
        let item = DispatchWorkItem { [weak self] in
            self?.showHUD = false
            self?.needsDisplay = true
        }
        hudWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: item)
    }

    private func step(_ delta: Int) {
        let count = DeadPixelTestController.patterns.count
        idx = (idx + delta + count) % count
        scheduleHUDFade()
    }

    override func mouseDown(with event: NSEvent) {
        step(1)
    }

    override func rightMouseDown(with event: NSEvent) {
        onClose?()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // ESC
            onClose?()
        case 123: // Left arrow
            step(-1)
        case 49, 124, 36: // Space, Right arrow, Return
            step(1)
        default:
            break
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = DeadPixelTestController.patterns[idx]
        p.color.setFill()
        bounds.fill()

        if p.isGrid {
            NSColor.white.withAlphaComponent(0.35).setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1
            let stepPx: CGFloat = 64
            var x: CGFloat = 0
            while x <= bounds.width {
                path.move(to: NSPoint(x: x, y: 0))
                path.line(to: NSPoint(x: x, y: bounds.height))
                x += stepPx
            }
            var y: CGFloat = 0
            while y <= bounds.height {
                path.move(to: NSPoint(x: 0, y: y))
                path.line(to: NSPoint(x: bounds.width, y: y))
                y += stepPx
            }
            path.stroke()
            NSColor.white.withAlphaComponent(0.8).setStroke()
            NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1)).stroke()
        }

        if showHUD {
            let text = "\(idx + 1)/\(DeadPixelTestController.patterns.count)  \(p.name)（\(p.hint)）  ·  左键/空格切换  ·  右键/ESC 退出"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let attrStr = NSAttributedString(string: text, attributes: attrs)
            let sz = attrStr.size()
            let pillW = sz.width + 28
            let pillH = sz.height + 14
            let rect = NSRect(x: (bounds.width - pillW) / 2, y: 48, width: pillW, height: pillH)
            NSColor.black.withAlphaComponent(0.72).setFill()
            NSBezierPath(roundedRect: rect, xRadius: pillH / 2, yRadius: pillH / 2).fill()
            attrStr.draw(at: NSPoint(x: rect.minX + 14, y: rect.minY + 7))
        }
    }
}
