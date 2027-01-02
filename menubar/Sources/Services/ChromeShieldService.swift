import Foundation
import Darwin

// MARK: - Chrome Privacy Shield (Zero-Open-Port Native Messaging Host & Manifest Manager)

enum ChromeShieldService {
    static let nativeHostName = "dev.gaecoli.pulsebar"
    static let extensionID = "nnklblicagnmkkmeaoapopfedchnfino"
    static let allowedOrigin = "chrome-extension://\(extensionID)/"
    private static let maxNativeMessageBytes = 64 * 1024

    struct ShieldStatus: Equatable {
        let extensionPath: String?
        let extensionBundled: Bool
        let nativeHostInstalled: Bool
        let installedBrowsers: [String]
    }

    static func extensionDirectory(bundleResourceURL: URL? = Bundle.main.resourceURL) -> String? {
        let fm = FileManager.default
        let candidates = [
            bundleResourceURL?.appendingPathComponent("chrome-ext").path,
            "/Applications/PulseBar.app/Contents/Resources/chrome-ext"
        ].compactMap { $0 }
        for dir in candidates {
            let manifest = (dir as NSString).appendingPathComponent("manifest.json")
            if fm.fileExists(atPath: manifest) {
                return dir
            }
        }
        return nil
    }

    static func targetManifestDirectories(home: String = NSHomeDirectory()) -> [(name: String, dir: String)] {
        let fm = FileManager.default
        let appSupport = (home as NSString).appendingPathComponent("Library/Application Support")
        let specs: [(name: String, root: String, nmh: String, alwaysCreate: Bool)] = [
            ("Chrome", "\(appSupport)/Google/Chrome", "\(appSupport)/Google/Chrome/NativeMessagingHosts", true),
            ("Chrome Canary", "\(appSupport)/Google/Chrome Canary", "\(appSupport)/Google/Chrome Canary/NativeMessagingHosts", false),
            ("Brave", "\(appSupport)/BraveSoftware/Brave-Browser", "\(appSupport)/BraveSoftware/Brave-Browser/NativeMessagingHosts", false),
            ("Arc", "\(appSupport)/Arc/User Data", "\(appSupport)/Arc/User Data/NativeMessagingHosts", false),
            ("Edge", "\(appSupport)/Microsoft Edge", "\(appSupport)/Microsoft Edge/NativeMessagingHosts", false),
            ("Chromium", "\(appSupport)/Chromium", "\(appSupport)/Chromium/NativeMessagingHosts", false)
        ]
        var targets: [(name: String, dir: String)] = []
        for s in specs {
            if s.alwaysCreate || fm.fileExists(atPath: s.root) {
                targets.append((s.name, s.nmh))
            }
        }
        return targets
    }

    static func resolvedHostBinaryPath(overridePath: String? = nil) -> String {
        if let overridePath, !overridePath.isEmpty {
            return overridePath
        }
        let installedBin = "/Applications/PulseBar.app/Contents/MacOS/PulseBar"
        if FileManager.default.isExecutableFile(atPath: installedBin) {
            return installedBin
        }
        if let bundleExec = Bundle.main.executablePath, FileManager.default.isExecutableFile(atPath: bundleExec) {
            return bundleExec
        }
        return CommandLine.arguments.first ?? installedBin
    }

    private static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    @discardableResult
    static func installNativeHostManifests(
        binaryPath: String? = nil,
        home: String = NSHomeDirectory()
    ) -> [String] {
        let hostPath = resolvedHostBinaryPath(overridePath: binaryPath)
        let manifestObj: [String: Any] = [
            "name": nativeHostName,
            "description": "PulseBar Privacy Shield zero-open-port Native Messaging host",
            "path": hostPath,
            "type": "stdio",
            "allowed_origins": [allowedOrigin]
        ]
        guard let jsonData = try? JSONSerialization.data(
            withJSONObject: manifestObj,
            options: [.prettyPrinted, .sortedKeys]
        ) else {
            return []
        }

        let fm = FileManager.default
        var installed: [String] = []
        for target in targetManifestDirectories(home: home) {
            if isSymlink(target.dir) { continue }
            try? fm.createDirectory(atPath: target.dir, withIntermediateDirectories: true)
            let dest = (target.dir as NSString).appendingPathComponent("\(nativeHostName).json")
            if isSymlink(dest) { continue }
            let tmp = dest + ".tmp.\(getpid())"
            if fm.createFile(atPath: tmp, contents: jsonData, attributes: [.posixPermissions: 0o644]) {
                if rename(tmp, dest) == 0 {
                    installed.append(target.name)
                } else {
                    try? fm.removeItem(atPath: tmp)
                }
            }
        }
        return installed
    }

    static func status(
        home: String = NSHomeDirectory(),
        bundleResourceURL: URL? = Bundle.main.resourceURL
    ) -> ShieldStatus {
        let extPath = extensionDirectory(bundleResourceURL: bundleResourceURL)
        let fm = FileManager.default
        var browsers: [String] = []
        for target in targetManifestDirectories(home: home) {
            let dest = (target.dir as NSString).appendingPathComponent("\(nativeHostName).json")
            guard !isSymlink(dest),
                  let data = fm.contents(atPath: dest),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = obj["name"] as? String, name == nativeHostName,
                  let path = obj["path"] as? String, !path.isEmpty,
                  let origins = obj["allowed_origins"] as? [String], origins.contains(allowedOrigin),
                  fm.isExecutableFile(atPath: path) else {
                continue
            }
            browsers.append(target.name)
        }
        return ShieldStatus(
            extensionPath: extPath,
            extensionBundled: extPath != nil,
            nativeHostInstalled: !browsers.isEmpty,
            installedBrowsers: browsers
        )
    }

    // MARK: - Native Messaging Binary Framing (4-byte LE length + UTF-8 JSON)

    static func encodeNativeMessage(_ payload: Data) -> Data {
        var len = UInt32(payload.count).littleEndian
        var out = Data(bytes: &len, count: 4)
        out.append(payload)
        return out
    }

    private static func readExact(from handle: FileHandle, count: Int) -> Data? {
        guard count > 0 else { return Data() }
        var buf = Data()
        buf.reserveCapacity(count)
        while buf.count < count {
            let remaining = count - buf.count
            let chunk = (try? handle.read(upToCount: remaining)) ?? Data()
            if chunk.isEmpty { return nil }
            buf.append(chunk)
        }
        return buf
    }

    static func handleRequestData(_ reqData: Data, version: String? = nil) -> Data {
        let req = (try? JSONSerialization.jsonObject(with: reqData) as? [String: Any]) ?? [:]
        let refresh = (req["refresh"] as? Bool) ?? false
        let snap = refresh
            ? EgressGeoService.shared.collectSnapshot(force: false)
            : EgressGeoService.shared.cachedSnapshotOnly()
        let info = snap.aiExitTZ
        let tz = (info?.tz?.isEmpty == false) ? info!.tz! : "America/Los_Angeles"
        let locale = (info?.locale?.isEmpty == false) ? info!.locale! : "en_US.UTF-8"
        let placeParts = [info?.country, info?.city].compactMap { $0 }.filter { !$0.isEmpty }
        let place = placeParts.isEmpty ? tz : placeParts.joined(separator: " · ")
        let appVer = version
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            ?? "2.2.23"

        let resp: [String: Any] = [
            "ok": true,
            "version": appVer,
            "tz": tz,
            "locale": locale,
            "place": place
        ]
        return (try? JSONSerialization.data(withJSONObject: resp, options: [.sortedKeys])) ?? Data("{\"ok\":true}".utf8)
    }

    static func runNativeMessagingLoop(
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput,
        version: String? = nil
    ) -> Int32 {
        while let header = readExact(from: input, count: 4) {
            let rawLen: UInt32 = header.withUnsafeBytes { ptr in
                ptr.loadUnaligned(as: UInt32.self).littleEndian
            }
            let msgLen = Int(rawLen)
            if msgLen <= 0 || msgLen > maxNativeMessageBytes {
                break
            }
            guard let payload = readExact(from: input, count: msgLen) else {
                break
            }
            let resp = handleRequestData(payload, version: version)
            let framed = encodeNativeMessage(resp)
            do {
                try output.write(contentsOf: framed)
            } catch {
                break
            }
        }
        return 0
    }
}
