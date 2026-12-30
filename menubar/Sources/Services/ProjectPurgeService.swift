import Foundation
import Darwin

// MARK: - Faster-Than-Mole Project Artifact Purge (Pure Darwin lstat + Pruning, Trash-First)
// Finds rebuildable heavy build artifacts (node_modules, target, dist, .next, .build, .venv, __pycache__)
// across common developer project roots with strict context checks so user data is never misidentified.

enum PulseBarPurge {
    struct Artifact: Identifiable, Hashable {
        let id: String          // standardized path
        let path: String
        let projectName: String
        let kind: String        // "node_modules", "target", ".build", "dist", ".venv", etc.
        let bytes: Int64
        let truncated: Bool
    }

    struct PurgeReport {
        let dryRun: Bool
        let trashedCount: Int
        let reclaimedBytes: Int64
        let failedPaths: [String]
        let skippedByWhitelist: [String]
        let whitelistError: String?
        let message: String
    }

    private static let defaultRelRoots = [
        "orca/projects",
        "Projects",
        "Developer",
        "Code",
        "Workspace",
        "workspace",
        "Work",
        "src"
    ]

    // Candidate directory name -> optional required sibling file(s) proving it's a rebuildable build artifact
    private static let artifactRules: [String: [String]] = [
        "node_modules": ["package.json"],
        ".next": ["package.json"],
        ".nuxt": ["package.json"],
        "dist": ["package.json", "Makefile", "pyproject.toml"],
        "target": ["Cargo.toml", "pom.xml"],
        ".build": ["Package.swift"],
        ".venv": [],
        "venv": ["pyproject.toml", "requirements.txt", "setup.py"],
        "__pycache__": [],
        ".gradle": ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]
    ]

    private static let skipDirNames: Set<String> = [
        ".git", ".hg", ".svn", ".Trash", "Library", "Applications", "Movies", "Music", "Pictures"
    ]

    static func scan(
        home: String = NSHomeDirectory(),
        customRoots: [String]? = nil,
        maxDepth: Int = 4,
        maxTotalSeconds: TimeInterval = 0.45
    ) -> [Artifact] {
        let fm = FileManager.default
        let (whitelist, wlErr) = PulseBarHygiene.loadWhitelist(home: home)
        if wlErr != nil { return [] }

        var roots: [String] = []
        if let customRoots, !customRoots.isEmpty {
            roots = customRoots
        } else {
            let cfgPath = "\(home)/.config/pulsebar/purge_paths"
            if let text = try? String(contentsOfFile: cfgPath, encoding: .utf8) {
                for raw in text.split(separator: "\n") {
                    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty || t.hasPrefix("#") { continue }
                    let exp = t.hasPrefix("~/") ? "\(home)/\(t.dropFirst(2))" : t
                    roots.append((exp as NSString).standardizingPath)
                }
            }
            if roots.isEmpty {
                for rel in defaultRelRoots {
                    let p = "\(home)/\(rel)"
                    var st = stat()
                    if Darwin.lstat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR {
                        roots.append(p)
                    }
                }
            }
        }

        let deadlineNs = DispatchTime.now().uptimeNanoseconds + UInt64(maxTotalSeconds * 1_000_000_000)
        var results: [Artifact] = []
        var seen = Set<String>()

        func walk(dir: String, depth: Int) {
            if depth > maxDepth || DispatchTime.now().uptimeNanoseconds >= deadlineNs { return }
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            let entrySet = Set(entries)

            for name in entries {
                if DispatchTime.now().uptimeNanoseconds >= deadlineNs { return }
                if skipDirNames.contains(name) { continue }
                let full = "\(dir)/\(name)"
                var st = stat()
                guard Darwin.lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }

                if let reqSiblings = artifactRules[name] {
                    let contextOK = reqSiblings.isEmpty || reqSiblings.contains(where: { entrySet.contains($0) })
                    if contextOK {
                        let std = (full as NSString).standardizingPath
                        if seen.insert(std).inserted && !PulseBarHygiene.isPathWhitelisted(std, entries: whitelist) {
                            let (bytes, trunc) = PulseBarHygiene.directoryBytesBounded(
                                std, fm: fm, maxEntries: 15_000, maxSeconds: 0.08
                            )
                            if bytes >= 512 * 1024 { // Hide trivial <512KB folders
                                let proj = (dir as NSString).lastPathComponent
                                results.append(Artifact(
                                    id: std,
                                    path: std,
                                    projectName: proj,
                                    kind: name,
                                    bytes: bytes,
                                    truncated: trunc
                                ))
                            }
                        }
                        continue // Prune: never descend inside a matched artifact!
                    }
                }

                if !name.hasPrefix(".") && !name.hasSuffix(".app") {
                    walk(dir: full, depth: depth + 1)
                }
            }
        }

        for r in roots {
            walk(dir: r, depth: 0)
        }

        results.sort { $0.bytes > $1.bytes }
        return results
    }

    static func purge(
        artifacts: [Artifact],
        dryRun: Bool = false,
        home: String = NSHomeDirectory()
    ) -> PurgeReport {
        let (whitelist, wlErr) = PulseBarHygiene.loadWhitelist(home: home)
        if let wlErr {
            return PurgeReport(dryRun: dryRun, trashedCount: 0, reclaimedBytes: 0, failedPaths: [], skippedByWhitelist: [], whitelistError: wlErr, message: "中止：\(wlErr)")
        }

        var skippedWL: [String] = []
        var active: [Artifact] = []
        for a in artifacts {
            if PulseBarHygiene.isPathWhitelisted(a.path, entries: whitelist) {
                skippedWL.append(a.path)
            } else {
                active.append(a)
            }
        }

        if dryRun {
            let total = active.reduce(Int64(0)) { $0 + $1.bytes }
            return PurgeReport(
                dryRun: true,
                trashedCount: active.count,
                reclaimedBytes: total,
                failedPaths: [],
                skippedByWhitelist: skippedWL,
                whitelistError: nil,
                message: "预览：将移入废纸篓 \(active.count) 项（\(PulseBarHygiene.fmtBytes(total))）"
            )
        }

        let fm = FileManager.default
        var trashed = 0
        var reclaimed: Int64 = 0
        var failed: [String] = []
        for a in active {
            do {
                try fm.trashItem(at: URL(fileURLWithPath: a.path), resultingItemURL: nil)
                trashed += 1
                reclaimed += a.bytes
            } catch {
                failed.append(a.path)
            }
        }

        let msg = trashed > 0
            ? "已移入废纸篓 \(trashed) 项项目产物（\(PulseBarHygiene.fmtBytes(reclaimed))）"
            : (failed.isEmpty ? "没有可清理的项目产物" : "清理失败（\(failed.count) 项）")
        return PurgeReport(
            dryRun: false,
            trashedCount: trashed,
            reclaimedBytes: reclaimed,
            failedPaths: failed,
            skippedByWhitelist: skippedWL,
            whitelistError: nil,
            message: msg
        )
    }
}
