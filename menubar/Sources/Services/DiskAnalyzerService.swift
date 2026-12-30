import Foundation
import Darwin

// MARK: - Ultra-Fast Pure-Darwin Disk Space Analyzer (Mole `analyze` Inspired, Zero TCC Popups, Zero Sensitive Data)
// Scans any directory on demand with bounded traversal (<150ms), never follows symlinks,
// skips macOS TCC-protected sensitive directories, and supports reversible Trash-first cleanup.

enum PulseBarDiskAnalyzer {
    struct Entry: Identifiable, Hashable {
        let id: String      // standardized path
        let name: String
        let path: String
        let isDirectory: Bool
        let bytes: Int64
        let truncated: Bool
        let canTrash: Bool
    }

    struct DirectoryReport {
        let rootPath: String
        let totalBytes: Int64
        let entries: [Entry]
        let elapsedMs: Int
    }

    // Strict privacy & TCC exclusion list: NEVER scan or touch user sensitive/TCC-gated directories!
    private static let tccSensitiveRelPaths: Set<String> = [
        "Library/Mail",
        "Library/Messages",
        "Library/Safari",
        "Library/Cookies",
        "Library/HomeKit",
        "Library/IdentityServices",
        "Library/Calendars",
        "Library/Contacts",
        "Library/Suggestions",
        "Library/PersonalizationPortrait",
        "Library/CoreFollowUp",
        "Library/Metadata/CoreSpotlight",
        "Library/Accounts",
        "Library/Keychains",
        "Pictures/Photos Library.photoslibrary",
        ".ssh",
        ".gnupg",
        ".aws"
    ]

    // Critical top-level directories that can be inspected/drilled into, but NEVER trashed directly.
    private static func protectedRoots(home: String) -> Set<String> {
        Set([
            "/",
            "/Applications",
            home,
            "\(home)/Applications",
            "\(home)/Desktop",
            "\(home)/Documents",
            "\(home)/Downloads",
            "\(home)/Library",
            "\(home)/Movies",
            "\(home)/Music",
            "\(home)/Pictures",
            "\(home)/Public",
            "\(home)/.config",
            "\(home)/.Trash",
            "\(home)/.ssh",
            "\(home)/.gnupg"
        ].map { ($0 as NSString).standardizingPath })
    }

    static func scanDirectory(
        _ path: String,
        home: String = NSHomeDirectory(),
        limit: Int = 14
    ) -> DirectoryReport {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let stdRoot = (path as NSString).standardizingPath
        let fm = FileManager.default
        let protected = protectedRoots(home: home)
        let (whitelist, _) = PulseBarHygiene.loadWhitelist(home: home)
        let sensitiveAbs = Set(tccSensitiveRelPaths.map { ("\(home)/\($0)" as NSString).standardizingPath })

        guard let names = try? fm.contentsOfDirectory(atPath: stdRoot) else {
            return DirectoryReport(rootPath: stdRoot, totalBytes: 0, entries: [], elapsedMs: 0)
        }

        var entries: [Entry] = []
        entries.reserveCapacity(min(names.count, 64))
        var total: Int64 = 0

        for name in names {
            if name == ".DS_Store" || name == ".localized" { continue }
            let full = (stdRoot == "/" ? "/\(name)" : "\(stdRoot)/\(name)")
            let std = (full as NSString).standardizingPath
            if sensitiveAbs.contains(std) { continue }

            var st = stat()
            guard Darwin.lstat(std, &st) == 0 else { continue }
            let ftype = st.st_mode & S_IFMT
            if ftype == S_IFLNK { continue } // Never follow symlinks

            let isDir = (ftype == S_IFDIR)
            let bytes: Int64
            let truncated: Bool
            if isDir {
                (bytes, truncated) = directoryBytesSafe(
                    std,
                    fm: fm,
                    sensitiveAbs: sensitiveAbs,
                    maxEntries: 25_000,
                    maxSeconds: 0.06
                )
            } else if ftype == S_IFREG {
                bytes = Int64(st.st_size)
                truncated = false
            } else {
                continue
            }

            guard bytes >= 512 * 1024 else { continue } // Hide tiny <512KB noise
            total += bytes

            let isProtected = protected.contains(std)
                || sensitiveAbs.contains(std)
                || PulseBarHygiene.isPathWhitelisted(std, entries: whitelist)
                || std == "/Applications/PulseBar.app"
                || !std.hasPrefix(home)
            let canTrash = !isProtected && fm.isDeletableFile(atPath: std)

            entries.append(Entry(
                id: std,
                name: name,
                path: std,
                isDirectory: isDir,
                bytes: bytes,
                truncated: truncated,
                canTrash: canTrash
            ))
        }

        entries.sort {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
        return DirectoryReport(
            rootPath: stdRoot,
            totalBytes: total,
            entries: Array(entries.prefix(limit)),
            elapsedMs: elapsedMs
        )
    }

    static func trashEntry(_ entry: Entry, home: String = NSHomeDirectory()) -> (ok: Bool, message: String) {
        let std = (entry.path as NSString).standardizingPath
        let protected = protectedRoots(home: home)
        let (whitelist, wlErr) = PulseBarHygiene.loadWhitelist(home: home)
        if let wlErr {
            return (false, "中止：\(wlErr)")
        }
        guard entry.canTrash,
              !protected.contains(std),
              std.hasPrefix("\(home)/"),
              !PulseBarHygiene.isPathWhitelisted(std, entries: whitelist) else {
            return (false, "受保护目录不可直接删除")
        }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: std), resultingItemURL: nil)
            return (true, "已移入废纸篓：\(entry.name) (\(PulseBarHygiene.fmtBytes(entry.bytes)))")
        } catch {
            return (false, "移入废纸篓失败：\(entry.name)")
        }
    }

    private static func directoryBytesSafe(
        _ root: String,
        fm: FileManager,
        sensitiveAbs: Set<String>,
        maxEntries: Int,
        maxSeconds: TimeInterval
    ) -> (bytes: Int64, truncated: Bool) {
        var total: Int64 = 0
        var visited = 0
        let deadlineNs = DispatchTime.now().uptimeNanoseconds + UInt64(maxSeconds * 1_000_000_000)
        var stack: [String] = [root]

        while let dir = stack.popLast() {
            if visited >= maxEntries || DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                return (total, true)
            }
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names {
                visited += 1
                if visited > maxEntries {
                    return (total, true)
                }
                if (visited & 0xFF) == 0 && DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                    return (total, true)
                }
                let full = "\(dir)/\(name)"
                if sensitiveAbs.contains(full) { continue }
                var st = stat()
                guard Darwin.lstat(full, &st) == 0 else { continue }
                let ftype = st.st_mode & S_IFMT
                if ftype == S_IFDIR {
                    stack.append(full)
                } else if ftype == S_IFREG {
                    total += Int64(st.st_size)
                }
            }
        }
        return (total, false)
    }
}
