import Foundation
import CoreAudio
import Darwin

// MARK: - Zero-Polling Camera & Microphone Privacy Monitor
// - Microphone: CoreAudio `AudioObjectAddPropertyListenerBlock` on `kAudioDevicePropertyDeviceIsRunningSomewhere`
// - Camera: On-demand `dlopen` `CoreMediaIO` `CMIOObjectGetPropertyData` (zero linked startup dylibs!)

final class PrivacyMonitorService {
    static let shared = PrivacyMonitorService()

    private let queue = DispatchQueue(label: "dev.gaecoli.pulsebar.privacy", qos: .utility)
    private var listenersInstalled = false
    private var deviceListBlock: AudioObjectPropertyListenerBlock?
    private var watchedAudioBlocks: [AudioDeviceID: AudioObjectPropertyListenerBlock] = [:]
    var onStateChanged: ((_ cameraActive: Bool, _ micActive: Bool) -> Void)?

    private init() {}

    func startEventMonitoring() {
        queue.async { [weak self] in
            guard let self else { return }
            if !self.listenersInstalled {
                self.listenersInstalled = true
                self.installAudioHardwareListeners()
            }
            self.refreshNow()
        }
    }

    func stopEventMonitoring() {
        queue.async { [weak self] in
            guard let self, self.listenersInstalled else { return }
            self.listenersInstalled = false
            if let blk = self.deviceListBlock {
                var devListAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwarePropertyDevices,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devListAddr, self.queue, blk)
                self.deviceListBlock = nil
            }
            for (devID, blk) in self.watchedAudioBlocks {
                var runAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(devID, &runAddr, self.queue, blk)
            }
            self.watchedAudioBlocks.removeAll()
        }
    }

    func refreshNow() {
        queue.async { [weak self] in
            guard let self else { return }
            let mic = Self.isAnyMicrophoneRunning()
            let cam = Self.isAnyCameraRunning()
            self.onStateChanged?(cam, mic)
        }
    }

    private func installAudioHardwareListeners() {
        var devListAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.attachMicRunningListeners()
            self?.refreshNow()
        }
        deviceListBlock = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devListAddr, queue, block)
        attachMicRunningListeners()
    }

    private func attachMicRunningListeners() {
        let currentSet = Set(Self.allInputAudioDeviceIDs())
        // Explicitly unregister CoreAudio listener blocks for disconnected audio devices (zero callback leak)
        let removedIDs = watchedAudioBlocks.keys.filter { !currentSet.contains($0) }
        for devID in removedIDs {
            if let blk = watchedAudioBlocks.removeValue(forKey: devID) {
                var runAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(devID, &runAddr, queue, blk)
            }
        }
        for devID in currentSet where watchedAudioBlocks[devID] == nil {
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let blk: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.refreshNow()
            }
            if AudioObjectAddPropertyListenerBlock(devID, &runAddr, queue, blk) == noErr {
                watchedAudioBlocks[devID] = blk
            }
        }
    }

    private static func allInputAudioDeviceIDs() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var byteSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &byteSize) == noErr,
              byteSize >= UInt32(MemoryLayout<AudioDeviceID>.size) else { return [] }
        let count = Int(byteSize) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &byteSize, &ids) == noErr else { return [] }

        return ids.filter { id in
            var inAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var inSize: UInt32 = 0
            return AudioObjectGetPropertyDataSize(id, &inAddr, 0, nil, &inSize) == noErr && inSize > 0
        }
    }

    static func isAnyMicrophoneRunning() -> Bool {
        var runAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        for id in allInputAudioDeviceIDs() {
            var running: UInt32 = 0
            var sz = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(id, &runAddr, 0, nil, &sz, &running) == noErr, running != 0 {
                return true
            }
        }
        return false
    }

    private struct CMIOSymbols {
        typealias SizeFn = @convention(c) (UInt32, UnsafeRawPointer, UInt32, UnsafeRawPointer?, UnsafeMutablePointer<UInt32>) -> Int32
        typealias DataFn = @convention(c) (UInt32, UnsafeRawPointer, UInt32, UnsafeRawPointer?, UInt32, UnsafeMutablePointer<UInt32>, UnsafeMutableRawPointer) -> Int32
        let getSize: SizeFn
        let getData: DataFn
    }

    private static let cmio: CMIOSymbols? = {
        guard let h = dlopen("/System/Library/Frameworks/CoreMediaIO.framework/CoreMediaIO", RTLD_LAZY),
              let sizeSym = dlsym(h, "CMIOObjectGetPropertyDataSize"),
              let dataSym = dlsym(h, "CMIOObjectGetPropertyData") else {
            return nil
        }
        return CMIOSymbols(
            getSize: unsafeBitCast(sizeSym, to: CMIOSymbols.SizeFn.self),
            getData: unsafeBitCast(dataSym, to: CMIOSymbols.DataFn.self)
        )
    }()

    static func isAnyCameraRunning() -> Bool {
        guard let sym = Self.cmio else { return false }
        let getSize = sym.getSize
        let getData = sym.getData

        // kCMIOHardwarePropertyDevices = 'dev#' (0x64657623), Global = 'glob' (0x676c6f62), SystemObject = 1
        var devAddr = AudioObjectPropertyAddress(mSelector: 0x64657623, mScope: 0x676c6f62, mElement: 0)
        var byteSize: UInt32 = 0
        guard getSize(1, &devAddr, 0, nil, &byteSize) == 0, byteSize >= 4 else { return false }
        let count = Int(byteSize) / 4
        var devs = [UInt32](repeating: 0, count: count)
        var used: UInt32 = 0
        guard getData(1, &devAddr, 0, nil, byteSize, &used, &devs) == 0 else { return false }

        // kCMIODevicePropertyDeviceIsRunningSomewhere = 'gone' (0x676f6e65)
        var runAddr = AudioObjectPropertyAddress(mSelector: 0x676f6e65, mScope: 0x676c6f62, mElement: 0)
        for d in devs where d != 0 {
            var r: UInt32 = 0
            var u: UInt32 = 0
            if getData(d, &runAddr, 0, nil, 4, &u, &r) == 0, r != 0 {
                return true
            }
        }
        return false
    }
}
