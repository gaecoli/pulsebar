import Foundation
import Observation
import Network
import CryptoKit
import AppKit

// MARK: - Native Bonjour Multi-Mac Federation & Bi-Directional Display Soft-KVM
// - Off by default (zero sockets, 0% CPU until user enables Federation).
// - Discovery: Apple native NWBrowser + NWListener (_pulsebar._tcp), zero subprocesses.
// - Security: 6-digit one-time pairing code (60s TTL) -> 256-bit shared secret (0600) -> HMAC-SHA256 + +-30s replay window.
// - Strict Whitelist ONLY: status, display/input (DDC/CI VCP 0x60), keepawake. Never executes arbitrary commands.

@Observable
final class FederationService {
    static let shared = FederationService()

    struct DiscoveredPeer: Identifiable, Equatable {
        let id: String // Bonjour service name
        let name: String
        let host: String
        let port: UInt16
    }

    struct PairedPeer: Codable, Identifiable, Equatable {
        let id: String
        var name: String
        var host: String
        var port: UInt16
        let secretHex: String
        var myInputOnMonitor: UInt16? // Optional: VCP 0x60 input code of THIS Mac on the shared monitor (for "Pull Back")
        var peerInputOnMonitor: UInt16? // Optional: VCP 0x60 input code of PEER Mac on the shared monitor
    }

    struct PeerDisplayInput: Codable, Identifiable, Equatable {
        let code: UInt16
        let label: String
        var id: UInt16 { code }
    }

    struct PeerStatus: Codable, Equatable {
        let deviceName: String
        let cpuPct: Double
        let memPct: Double
        let diskFreeGB: Double
        let aiExitLabel: String
        let todayTokens: Int64
        let keepAwake: Bool
        let externalDisplayName: String?
        let displayInputs: [PeerDisplayInput]
        let currentInput: UInt16?
    }

    var isEnabled: Bool = UserDefaults.standard.bool(forKey: "PulseBarFederationEnabled") {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "PulseBarFederationEnabled")
            if isEnabled { startServices() } else { stopServices() }
        }
    }
    var discovered: [DiscoveredPeer] = []
    var pairedPeers: [PairedPeer] = []
    var peerStatuses: [String: PeerStatus] = [:]
    var activePairingCode: String?
    var pairingExpiresAt: Date?

    @ObservationIgnored private let queue = DispatchQueue(label: "dev.gaecoli.pulsebar.federation", qos: .utility)
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var listenPort: UInt16 = 0
    @ObservationIgnored private let peersFileURL: URL
    @ObservationIgnored private let localDeviceID: String

    private init() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/pulsebar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        peersFileURL = dir.appendingPathComponent("peers.json")

        if let savedID = UserDefaults.standard.string(forKey: "PulseBarLocalDeviceID"), !savedID.isEmpty {
            localDeviceID = savedID
        } else {
            let newID = UUID().uuidString.prefix(8).lowercased()
            UserDefaults.standard.set(String(newID), forKey: "PulseBarLocalDeviceID")
            localDeviceID = String(newID)
        }
        loadPeers()
        if isEnabled {
            startServices()
        }
    }

    // MARK: - Lifecycle (Zero Sockets When Disabled)

    func startServices() {
        stopServices()
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let l = try NWListener(using: params)
            let svcName = "\(Host.current().localizedName ?? "Mac")-\(localDeviceID)"
            l.service = NWListener.Service(name: svcName, type: "_pulsebar._tcp")
            l.stateUpdateHandler = { [weak self] state in
                if case .ready = state, let port = l.port?.rawValue {
                    self?.listenPort = port
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.handleIncoming(conn)
            }
            l.start(queue: queue)
            self.listener = l
        } catch {}

        let bParams = NWParameters()
        bParams.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: "_pulsebar._tcp", domain: "local."), using: bParams)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            self?.handleBrowseResults(results)
        }
        b.start(queue: queue)
        self.browser = b
    }

    func stopServices() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        listenPort = 0
        DispatchQueue.main.async {
            self.discovered = []
            self.activePairingCode = nil
            self.pairingExpiresAt = nil
        }
    }

    // MARK: - 6-Digit One-Time Pairing (60s TTL)

    func generatePairingCode() {
        let code = String(format: "%06d", Int.random(in: 100_000...999_999))
        let exp = Date().addingTimeInterval(60)
        DispatchQueue.main.async {
            self.activePairingCode = code
            self.pairingExpiresAt = exp
        }
        queue.asyncAfter(deadline: .now() + 61) { [weak self] in
            DispatchQueue.main.async {
                if self?.activePairingCode == code {
                    self?.activePairingCode = nil
                    self?.pairingExpiresAt = nil
                }
            }
        }
    }

    func pairWith(peer: DiscoveredPeer, code: String, completion: @escaping (Bool, String) -> Void) {
        let body: [String: Any] = [
            "code": code.trimmingCharacters(in: .whitespacesAndNewlines),
            "peer_id": localDeviceID,
            "peer_name": Host.current().localizedName ?? "Mac",
            "peer_port": Int(listenPort)
        ]
        sendRawRequest(host: peer.host, port: peer.port, method: "POST", path: "/peer/v1/pair", body: body, secretHex: nil) { [weak self] status, data in
            guard let self else { return }
            guard status == 200, let d = data,
                  let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let secret = json["secret"] as? String, !secret.isEmpty,
                  let remoteID = json["peer_id"] as? String else {
                DispatchQueue.main.async { completion(false, "配对码错误或已过期") }
                return
            }
            let remoteName = (json["peer_name"] as? String) ?? peer.name
            let entry = PairedPeer(id: remoteID, name: remoteName, host: peer.host, port: peer.port, secretHex: secret, myInputOnMonitor: nil, peerInputOnMonitor: nil)
            DispatchQueue.main.async {
                self.pairedPeers.removeAll { $0.id == remoteID }
                self.pairedPeers.append(entry)
                self.savePeers()
                self.refreshPairedStatuses()
                completion(true, "已与 \(remoteName) 完成加密配对")
            }
        }
    }

    func removePairedPeer(_ id: String) {
        pairedPeers.removeAll { $0.id == id }
        peerStatuses.removeValue(forKey: id)
        savePeers()
    }

    func setPeerInputMapping(peerID: String, myInput: UInt16?, peerInput: UInt16?) {
        if let idx = pairedPeers.firstIndex(where: { $0.id == peerID }) {
            if let m = myInput { pairedPeers[idx].myInputOnMonitor = m }
            if let p = peerInput { pairedPeers[idx].peerInputOnMonitor = p }
            savePeers()
        }
    }

    // MARK: - On-Demand Peer Status & Bi-Directional Soft-KVM Commands (Zero Background Polling)

    func refreshPairedStatuses() {
        guard isEnabled, !pairedPeers.isEmpty else { return }
        for peer in pairedPeers {
            sendRawRequest(host: peer.host, port: peer.port, method: "GET", path: "/peer/v1/status", body: nil, secretHex: peer.secretHex) { [weak self] code, data in
                guard let self, code == 200, let d = data,
                      let st = try? JSONDecoder().decode(PeerStatus.self, from: d) else { return }
                DispatchQueue.main.async {
                    self.peerStatuses[peer.id] = st
                }
            }
        }
    }

    // Pull monitor display BACK to this Mac by asking the paired Mac (which currently owns the active DDC port) to switch VCP 0x60!
    func requestPeerSwitchDisplayInput(peer: PairedPeer, inputCode: UInt16, completion: @escaping (Bool) -> Void) {
        let body: [String: Any] = ["input_code": Int(inputCode)]
        sendRawRequest(host: peer.host, port: peer.port, method: "POST", path: "/peer/v1/display/input", body: body, secretHex: peer.secretHex) { code, _ in
            DispatchQueue.main.async { completion(code == 200) }
        }
    }

    func requestPeerToggleKeepAwake(peer: PairedPeer, enable: Bool, completion: @escaping (Bool) -> Void) {
        let body: [String: Any] = ["enable": enable]
        sendRawRequest(host: peer.host, port: peer.port, method: "POST", path: "/peer/v1/keepawake", body: body, secretHex: peer.secretHex) { [weak self] code, _ in
            DispatchQueue.main.async {
                if code == 200 { self?.refreshPairedStatuses() }
                completion(code == 200)
            }
        }
    }

    func openScreenSharing(peer: PairedPeer) {
        if let url = URL(string: "vnc://\(peer.host)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Bonjour Resolution

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        var found: [DiscoveredPeer] = []
        let group = DispatchGroup()
        let syncQ = DispatchQueue(label: "dev.gaecoli.pulsebar.fed.resolve")

        for res in results {
            guard case let .service(name, _, _, _) = res.endpoint else { continue }
            if name.hasSuffix("-\(localDeviceID)") { continue }
            group.enter()
            let conn = NWConnection(to: res.endpoint, using: .tcp)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let ep = conn.currentPath?.remoteEndpoint,
                       case let .hostPort(host, port) = ep {
                        let hostStr = Self.cleanHost("\(host)")
                        let displayName = name.components(separatedBy: "-").dropLast().joined(separator: "-")
                        let dp = DiscoveredPeer(id: name, name: displayName.isEmpty ? name : displayName, host: hostStr, port: port.rawValue)
                        syncQ.async { found.append(dp) }
                    }
                    conn.cancel()
                    group.leave()
                case .failed, .cancelled:
                    group.leave()
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2.0) {
                if conn.state != .cancelled { conn.cancel() }
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            var dedup: [String: DiscoveredPeer] = [:]
            for f in found { dedup[f.id] = f }
            self.discovered = Array(dedup.values).sorted { $0.name < $1.name }
            // Auto-update paired peer host/port if Bonjour resolved a fresh LAN IP/port
            var changed = false
            for idx in self.pairedPeers.indices {
                if let match = self.discovered.first(where: { $0.name == self.pairedPeers[idx].name }) {
                    if self.pairedPeers[idx].host != match.host || self.pairedPeers[idx].port != match.port {
                        self.pairedPeers[idx].host = match.host
                        self.pairedPeers[idx].port = match.port
                        changed = true
                    }
                }
            }
            if changed { self.savePeers() }
        }
    }

    private static func cleanHost(_ raw: String) -> String {
        if let pct = raw.firstIndex(of: "%") {
            return String(raw[..<pct])
        }
        return raw
    }

    // MARK: - Minimal Whitelisted HTTP/1.1 Server Over NWConnection (HMAC-SHA256 Protected)

    private func handleIncoming(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, err in
            guard let self, err == nil, let raw = data, let text = String(data: raw, encoding: .utf8) else {
                conn.cancel()
                return
            }
            let parts = text.components(separatedBy: "\r\n\r\n")
            let headerLines = parts.first?.components(separatedBy: "\r\n") ?? []
            let bodyStr = parts.count > 1 ? parts[1] : ""
            guard let reqLine = headerLines.first else { conn.cancel(); return }
            let tokens = reqLine.split(separator: " ")
            guard tokens.count >= 2 else { conn.cancel(); return }
            let method = String(tokens[0])
            let path = String(tokens[1])

            var headers: [String: String] = [:]
            for line in headerLines.dropFirst() {
                if let idx = line.firstIndex(of: ":") {
                    let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                    headers[k] = v
                }
            }

            // 1. Pairing endpoint (only open while 6-digit code is active)
            if method == "POST" && path == "/peer/v1/pair" {
                self.handlePairRequest(conn: conn, bodyStr: bodyStr)
                return
            }

            // 2. All other endpoints require valid HMAC-SHA256 signature + +-30s timestamp
            guard self.verifyHMAC(method: method, path: path, body: bodyStr, headers: headers) else {
                self.sendHTTPResponse(conn: conn, status: 401, json: ["error": "unauthorized"])
                return
            }

            switch (method, path) {
            case ("GET", "/peer/v1/status"):
                let snap = self.buildLocalPeerStatus()
                if let b = try? JSONEncoder().encode(snap) {
                    self.sendHTTPBytes(conn: conn, status: 200, body: b)
                } else {
                    self.sendHTTPResponse(conn: conn, status: 500, json: ["error": "encode"])
                }
            case ("POST", "/peer/v1/display/input"):
                if let d = bodyStr.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let code = obj["input_code"] as? Int {
                    DispatchQueue.main.async {
                        if let ext = HardwareController.shared.displays.first(where: { !$0.isBuiltIn }) {
                            HardwareController.shared.setInputSource(displayID: ext.id, code: UInt16(code))
                            MonitorStore.shared.showToast("已响应多机切屏指令 (0x\(String(format: "%02X", code)))")
                        }
                    }
                    self.sendHTTPResponse(conn: conn, status: 200, json: ["ok": true])
                } else {
                    self.sendHTTPResponse(conn: conn, status: 400, json: ["error": "bad_request"])
                }
            case ("POST", "/peer/v1/keepawake"):
                if let d = bodyStr.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let enable = obj["enable"] as? Bool {
                    DispatchQueue.main.async {
                        if enable {
                            MonitorStore.shared.startKeepAwake(seconds: nil, label: "远程常亮")
                        } else {
                            MonitorStore.shared.stopKeepAwake()
                        }
                    }
                    self.sendHTTPResponse(conn: conn, status: 200, json: ["ok": true])
                } else {
                    self.sendHTTPResponse(conn: conn, status: 400, json: ["error": "bad_request"])
                }
            default:
                self.sendHTTPResponse(conn: conn, status: 404, json: ["error": "not_found"])
            }
        }
    }

    private func handlePairRequest(conn: NWConnection, bodyStr: String) {
        guard let code = activePairingCode, let exp = pairingExpiresAt, Date() < exp,
              let d = bodyStr.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let reqCode = obj["code"] as? String, reqCode == code,
              let remoteID = obj["peer_id"] as? String, !remoteID.isEmpty else {
            sendHTTPResponse(conn: conn, status: 403, json: ["error": "invalid_code"])
            return
        }
        let remoteName = (obj["peer_name"] as? String) ?? "Mac"
        let remotePort = UInt16((obj["peer_port"] as? Int) ?? 0)
        var remoteHost = "127.0.0.1"
        if let ep = conn.currentPath?.remoteEndpoint, case let .hostPort(h, _) = ep {
            remoteHost = Self.cleanHost("\(h)")
        }

        // Generate 256-bit cryptographically random shared secret
        var rawSecret = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, rawSecret.count, &rawSecret)
        let secretHex = rawSecret.map { String(format: "%02x", $0) }.joined()

        let entry = PairedPeer(id: remoteID, name: remoteName, host: remoteHost, port: remotePort, secretHex: secretHex, myInputOnMonitor: nil, peerInputOnMonitor: nil)
        DispatchQueue.main.async {
            self.pairedPeers.removeAll { $0.id == remoteID }
            self.pairedPeers.append(entry)
            self.savePeers()
            self.activePairingCode = nil
            self.pairingExpiresAt = nil
            MonitorStore.shared.showToast("已与 \(remoteName) 完成局域网配对")
        }
        sendHTTPResponse(conn: conn, status: 200, json: [
            "ok": true,
            "peer_id": localDeviceID,
            "peer_name": Host.current().localizedName ?? "Mac",
            "secret": secretHex
        ])
    }

    private func buildLocalPeerStatus() -> PeerStatus {
        let store = MonitorStore.shared
        let hw = HardwareController.shared
        let cpu = store.nativeCPUUsedPct ?? 0
        let mem = store.nativeMemUsedPct ?? 0
        let disk = store.finderDiskFreeGB ?? 0
        let ext = hw.displays.first(where: { !$0.isBuiltIn })
        let inputs = (ext?.inputSources ?? []).map { PeerDisplayInput(code: $0.code, label: $0.label) }
        return PeerStatus(
            deviceName: store.hostDeviceLabel,
            cpuPct: cpu,
            memPct: mem,
            diskFreeGB: disk,
            aiExitLabel: store.currentAITZ.label,
            todayTokens: store.summary?.today.total.total ?? 0,
            keepAwake: store.keepAwake,
            externalDisplayName: ext?.name,
            displayInputs: inputs,
            currentInput: ext?.currentInput
        )
    }

    // MARK: - HMAC-SHA256 Signing & Verification

    private func signHMAC(method: String, path: String, ts: String, body: String, secretHex: String) -> String {
        let key = SymmetricKey(data: Data(secretHex.utf8))
        let msg = "\(method)\n\(path)\n\(ts)\n\(body)"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(msg.utf8), using: key)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    private func verifyHMAC(method: String, path: String, body: String, headers: [String: String]) -> Bool {
        guard let tsStr = headers["x-pb-ts"], let sig = headers["x-pb-sig"],
              let ts = TimeInterval(tsStr), abs(Date().timeIntervalSince1970 - ts) <= 30 else {
            return false
        }
        for peer in pairedPeers {
            let expected = signHMAC(method: method, path: path, ts: tsStr, body: body, secretHex: peer.secretHex)
            if expected == sig { return true }
        }
        return false
    }

    // Zero-CFNetwork LAN peer client over Network.framework NWConnection (eliminates CFNetwork.framework from PulseBar!)
    private func sendRawRequest(host: String, port: UInt16, method: String, path: String, body: [String: Any]?, secretHex: String?, completion: @escaping (Int, Data?) -> Void) {
        guard port > 0, let nwPort = NWEndpoint.Port(rawValue: port) else {
            completion(0, nil)
            return
        }
        var bodyData = Data()
        var bodyStr = ""
        if let b = body, let d = try? JSONSerialization.data(withJSONObject: b) {
            bodyData = d
            bodyStr = String(data: d, encoding: .utf8) ?? ""
        }
        var headers = "\(method) \(path) HTTP/1.0\r\nHost: \(host):\(port)\r\nConnection: close\r\n"
        if !bodyData.isEmpty {
            headers += "Content-Type: application/json\r\nContent-Length: \(bodyData.count)\r\n"
        }
        if let sec = secretHex {
            let ts = String(Int(Date().timeIntervalSince1970))
            let sig = signHMAC(method: method, path: path, ts: ts, body: bodyStr, secretHex: sec)
            headers += "X-PB-TS: \(ts)\r\nX-PB-SIG: \(sig)\r\n"
        }
        headers += "\r\n"
        var reqPayload = Data(headers.utf8)
        reqPayload.append(bodyData)

        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        var finished = false
        var acc = Data()
        let finishOnce: (Int, Data?) -> Void = { code, data in
            guard !finished else { return }
            finished = true
            conn.cancel()
            completion(code, data)
        }
        queue.asyncAfter(deadline: .now() + 3.5) { finishOnce(0, nil) }

        func readChunk() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 32768) { chunk, _, isComplete, err in
                if let c = chunk, !c.isEmpty { acc.append(c) }
                if isComplete || err != nil {
                    let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
                    if let r = acc.range(of: sep),
                       let head = String(data: acc[..<r.lowerBound], encoding: .utf8) {
                        let parts = head.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
                        let code = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
                        finishOnce(code, acc.subdata(in: r.upperBound..<acc.endIndex))
                    } else {
                        finishOnce(0, nil)
                    }
                } else {
                    readChunk()
                }
            }
        }

        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                conn.send(content: reqPayload, completion: .contentProcessed { err in
                    if err != nil { finishOnce(0, nil) } else { readChunk() }
                })
            case .failed, .cancelled:
                finishOnce(0, nil)
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func sendHTTPResponse(conn: NWConnection, status: Int, json: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        sendHTTPBytes(conn: conn, status: status, body: body)
    }

    private func sendHTTPBytes(conn: NWConnection, status: Int, body: Data) {
        let head = "HTTP/1.1 \(status) OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(head.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }

    // MARK: - Persistence (0600 permissions)

    private func loadPeers() {
        guard let d = try? Data(contentsOf: peersFileURL),
              let arr = try? JSONDecoder().decode([PairedPeer].self, from: d) else { return }
        pairedPeers = arr
    }

    private func savePeers() {
        guard let d = try? JSONEncoder().encode(pairedPeers) else { return }
        try? d.write(to: peersFileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: peersFileURL.path)
    }
}
