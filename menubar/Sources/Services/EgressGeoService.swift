import Foundation
import Darwin

// MARK: - Universal Read-Only Egress TimeZone Resolver (Surge cf-ray IATA PoP + Ephemeral ipwho.is Fallback)

final class EgressGeoService {
    static let shared = EgressGeoService()

    private static let surgeCLIPath = "/Applications/Surge.app/Contents/Applications/surge-cli"

    private static let countryLocaleTable: [String: String] = [
        "US": "en_US.UTF-8", "GB": "en_GB.UTF-8", "CA": "en_CA.UTF-8", "AU": "en_AU.UTF-8",
        "SG": "en_SG.UTF-8", "JP": "ja_JP.UTF-8", "KR": "ko_KR.UTF-8", "TW": "zh_TW.UTF-8",
        "HK": "zh_HK.UTF-8", "DE": "de_DE.UTF-8", "FR": "fr_FR.UTF-8", "NL": "en_US.UTF-8"
    ]

    private static let iataPopTable: [String: (country: String, city: String, tz: String)] = [
        "LAX": ("US", "Los Angeles", "America/Los_Angeles"),
        "SJC": ("US", "San Jose", "America/Los_Angeles"),
        "SFO": ("US", "San Francisco", "America/Los_Angeles"),
        "SEA": ("US", "Seattle", "America/Los_Angeles"),
        "PDX": ("US", "Portland", "America/Los_Angeles"),
        "LAS": ("US", "Las Vegas", "America/Los_Angeles"),
        "PHX": ("US", "Phoenix", "America/Phoenix"),
        "DFW": ("US", "Dallas", "America/Chicago"),
        "IAH": ("US", "Houston", "America/Chicago"),
        "ORD": ("US", "Chicago", "America/Chicago"),
        "DEN": ("US", "Denver", "America/Denver"),
        "EWR": ("US", "Newark", "America/New_York"),
        "JFK": ("US", "New York", "America/New_York"),
        "IAD": ("US", "Ashburn", "America/New_York"),
        "ATL": ("US", "Atlanta", "America/New_York"),
        "MIA": ("US", "Miami", "America/New_York"),
        "BOS": ("US", "Boston", "America/New_York"),
        "NRT": ("JP", "Tokyo", "Asia/Tokyo"),
        "HND": ("JP", "Tokyo", "Asia/Tokyo"),
        "KIX": ("JP", "Osaka", "Asia/Tokyo"),
        "SIN": ("SG", "Singapore", "Asia/Singapore"),
        "TPE": ("TW", "Taipei", "Asia/Taipei"),
        "KHH": ("TW", "Kaohsiung", "Asia/Taipei"),
        "HKG": ("HK", "Hong Kong", "Asia/Hong_Kong"),
        "ICN": ("KR", "Seoul", "Asia/Seoul"),
        "SYD": ("AU", "Sydney", "Australia/Sydney"),
        "MEL": ("AU", "Melbourne", "Australia/Melbourne"),
        "LHR": ("GB", "London", "Europe/London"),
        "FRA": ("DE", "Frankfurt", "Europe/Berlin"),
        "AMS": ("NL", "Amsterdam", "Europe/Amsterdam"),
        "CDG": ("FR", "Paris", "Europe/Paris"),
        "YYZ": ("CA", "Toronto", "America/Toronto"),
        "YVR": ("CA", "Vancouver", "America/Vancouver")
    ]

    private let lock = NSLock()
    private var cached: EgressTZInfo?
    private var cachedAt: Date = .distantPast

    func collectSnapshot(force: Bool = false) -> NetSnapshot {
        let hasSurge = FileManager.default.isExecutableFile(atPath: Self.surgeCLIPath)
        let info = resolveEgressTZ(hasSurge: hasSurge, force: force)
        let iso = ISO8601DateFormatter().string(from: Date())
        return NetSnapshot(
            surgeRunning: hasSurge && (info?.node?.isEmpty == false),
            aiExitTZ: info,
            checkedAt: iso
        )
    }

    private func resolveEgressTZ(hasSurge: Bool, force: Bool) -> EgressTZInfo? {
        lock.lock()
        if !force, let c = cached, Date().timeIntervalSince(cachedAt) < 300 {
            lock.unlock()
            return c
        }
        lock.unlock()

        var resolved: EgressTZInfo?
        if hasSurge, let (policy, iata) = probeSurgePoP(), let pop = Self.iataPopTable[iata] {
            let loc = Self.countryLocaleTable[pop.country] ?? "en_US.UTF-8"
            resolved = EgressTZInfo(node: policy, country: pop.country, city: pop.city, tz: pop.tz, locale: loc)
        }

        if resolved == nil {
            resolved = probeIPWhoIs()
        }

        if let r = resolved {
            lock.lock()
            cached = r
            cachedAt = Date()
            lock.unlock()
        }
        return resolved ?? cached
    }

    private func probeSurgePoP() -> (policy: String, iata: String)? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: Self.surgeCLIPath)
        proc.arguments = ["http", "probe", "https://api.anthropic.com"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        defer { try? pipe.fileHandleForReading.close() }
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0, let out = String(data: data, encoding: .utf8) else { return nil }
            var policy = ""
            var iata = ""
            for raw in out.components(separatedBy: "\n") {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let low = t.lowercased()
                if low.hasPrefix("policy:") {
                    policy = String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                } else if low.hasPrefix("cf-ray:") {
                    let val = String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                    if let dash = val.lastIndex(of: "-") {
                        iata = String(val[val.index(after: dash)...]).trimmingCharacters(in: .whitespaces).uppercased()
                    }
                }
            }
            return iata.isEmpty ? nil : (policy, iata)
        } catch {
            return nil
        }
    }

    private func probeIPWhoIs() -> EgressTZInfo? {
        guard let url = URL(string: "https://ipwho.is/") else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.timeoutIntervalForRequest = 3
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 3)
        req.setValue("PulseBar/2.0", forHTTPHeaderField: "User-Agent")

        let sem = DispatchSemaphore(value: 0)
        var result: EgressTZInfo?

        struct GeoDTO: Decodable {
            struct TZ: Decodable { let id: String? }
            let success: Bool?
            let country_code: String?
            let city: String?
            let timezone: TZ?
        }

        session.dataTask(with: req) { data, _, _ in
            defer { sem.signal() }
            guard let data,
                  let dto = try? JSONDecoder().decode(GeoDTO.self, from: data),
                  dto.success == true,
                  let tz = dto.timezone?.id, !tz.isEmpty else { return }
            let cc = (dto.country_code ?? "US").uppercased()
            let loc = Self.countryLocaleTable[cc] ?? "en_US.UTF-8"
            result = EgressTZInfo(node: nil, country: cc, city: dto.city, tz: tz, locale: loc)
        }.resume()

        _ = sem.wait(timeout: .now() + 3.2)
        return result
    }
}
