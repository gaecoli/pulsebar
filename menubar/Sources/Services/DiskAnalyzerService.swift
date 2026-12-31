import Foundation
import Darwin
import CryptoKit

// MARK: - Ultra-Fast Pure-POSIX Disk Space Analyzer (Mole `live_scan` Inspired, Zero TCC Popups, Zero Sensitive Data)
// - Phase 0 (<0.5ms): Instant shallow listing via POSIX opendir/readdir so UI switches with ZERO perceived latency.
// - Phase 1: Multi-core POSIX opendir/readdir + fstatat (zero Foundation String/FileManager allocations in hot loop)
//   using real allocated disk blocks (st_blocks * 512, matching `du` & Mole) with hardlink inode deduplication.
// - Never follows symlinks, skips macOS TCC-protected sensitive directories, Trash-first reversible cleanup.

enum PulseBarDiskAnalyzer {
    struct Entry: Identifiable, Hashable {
        let id: String      // standardized path
        let name: String
        let path: String
        let isDirectory: Bool
        let bytes: Int64
        let truncated: Bool
        let canTrash: Bool
        let isSizing: Bool
    }

    struct DirectoryReport {
        let rootPath: String
        let totalBytes: Int64
        let entries: [Entry]
        let elapsedMs: Int
        let isFinal: Bool
    }

    /// Silent, zero-popup Full Disk Access check (~0.05ms).
    /// Probes FDA-only paths that return EPERM silently without triggering a macOS modal dialog.
    static func hasFullDiskAccess(home: String = NSHomeDirectory()) -> Bool {
        let fd = Darwin.open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 {
            Darwin.close(fd)
            return true
        }
        for dirPath in ["\(home)/Library/Safari", "\(home)/Library/Mail"] {
            if let dir = Darwin.opendir(dirPath) {
                Darwin.closedir(dir)
                return true
            }
        }
        return false
    }

    // Strict privacy & TCC exclusion list: NEVER auto-scan macOS TCC-gated private / app-container directories!
    private static let tccSensitiveRelPaths: Set<String> = [
        "Library/Mail",
        "Library/Messages",
        "Library/Safari",
        "Library/Cookies",
        "Library/HomeKit",
        "Library/IdentityServices",
        "Library/Calendars",
        "Library/Contacts",
        "Library/Reminders",
        "Library/Suggestions",
        "Library/PersonalizationPortrait",
        "Library/CoreFollowUp",
        "Library/Metadata/CoreSpotlight",
        "Library/Accounts",
        "Library/Keychains",
        "Library/Containers",
        "Library/Group Containers",
        "Library/Daemon Containers",
        "Library/Mobile Documents",
        "Library/Photos",
        "Library/Application Support/AddressBook",
        "Library/Application Support/CallHistoryDB",
        "Library/Application Support/com.apple.TCC",
        "Library/Application Support/MobileSync",
        "Library/Biome",
        "Library/Trial",
        "Library/Assistant",
        "Library/VoiceTrigger",
        "Library/Sharing",
        "Library/StatusKit",
        "Library/Weather",
        "Library/Health",
        "Pictures/Photos Library.photoslibrary",
        ".Trash",
        ".ssh",
        ".gnupg",
        ".aws"
    ]

    // Top-level home folders guarded by macOS per-folder TCC prompts when Full Disk Access is off.
    // Skipped during automatic ~ sizing (still listed so explicit user click works), scanned freely once FDA is granted.
    private static let tccGatedHomeFolderNames: Set<String> = [
        "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"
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

    /// Phase 0 (<0.5ms): Instantly lists direct children via POSIX readdir + fstatat (zero deep traversal).
    /// Allows the UI to switch directories at 120fps immediately while sizes stream in.
    static func quickListDirectory(
        _ path: String,
        home: String = NSHomeDirectory(),
        limit: Int = 20
    ) -> DirectoryReport {
        let stdRoot = (path as NSString).standardizingPath
        let protected = protectedRoots(home: home)
        let (whitelist, _) = PulseBarHygiene.loadWhitelist(home: home)
        let sensitiveAbs = Set(tccSensitiveRelPaths.map { ("\(home)/\($0)" as NSString).standardizingPath })

        guard let dirp = Darwin.opendir(stdRoot) else {
            return DirectoryReport(rootPath: stdRoot, totalBytes: 0, entries: [], elapsedMs: 0, isFinal: true)
        }
        defer { Darwin.closedir(dirp) }
        let dfd = Darwin.dirfd(dirp)
        let fm = FileManager.default

        var entries: [Entry] = []
        entries.reserveCapacity(32)
        var total: Int64 = 0

        while let ent = Darwin.readdir(dirp) {
            let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || name == ".DS_Store" || name == ".localized" { continue }
            let dType = Int32(ent.pointee.d_type)
            if dType == DT_LNK { continue }

            let full = (stdRoot == "/" ? "/\(name)" : "\(stdRoot)/\(name)")
            let std = (full as NSString).standardizingPath
            if sensitiveAbs.contains(std) { continue }

            var st = stat()
            guard Darwin.fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let ftype = st.st_mode & S_IFMT
            if ftype == S_IFLNK { continue }

            let isDir = (ftype == S_IFDIR)
            let bytes: Int64
            if isDir {
                bytes = 0
            } else if ftype == S_IFREG {
                let blkBytes = Int64(st.st_blocks) * 512
                bytes = blkBytes > 0 ? blkBytes : Int64(st.st_size)
                if bytes < 16 * 1024 { continue }
                total += bytes
            } else {
                continue
            }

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
                truncated: false,
                canTrash: canTrash,
                isSizing: isDir
            ))
        }

        entries.sort {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        return DirectoryReport(
            rootPath: stdRoot,
            totalBytes: total,
            entries: Array(entries.prefix(limit)),
            elapsedMs: 0,
            isFinal: !entries.contains(where: { $0.isDirectory })
        )
    }

    /// Full bounded parallel POSIX scan with optional progressive callback (Mole live_scan style).
    static func scanDirectory(
        _ path: String,
        home: String = NSHomeDirectory(),
        limit: Int = 18,
        isCancelled: (@Sendable () -> Bool)? = nil,
        onProgress: (@Sendable (DirectoryReport) -> Void)? = nil
    ) -> DirectoryReport {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let overallDeadlineNs = t0 + 240_000_000 // Hard 240ms ceiling
        let stdRoot = (path as NSString).standardizingPath
        let protected = protectedRoots(home: home)
        let (whitelist, _) = PulseBarHygiene.loadWhitelist(home: home)
        let sensitiveAbs = Set(tccSensitiveRelPaths.map { ("\(home)/\($0)" as NSString).standardizingPath })
        let sensitiveCPaths = Set(sensitiveAbs)

        guard let dirp = Darwin.opendir(stdRoot) else {
            return DirectoryReport(rootPath: stdRoot, totalBytes: 0, entries: [], elapsedMs: 0, isFinal: true)
        }
        let dfd = Darwin.dirfd(dirp)

        struct RawChild {
            let name: String
            let path: String
            let isDir: Bool
            let fileBytes: Int64
            let canTrash: Bool
        }
        let fm = FileManager.default
        var children: [RawChild] = []
        children.reserveCapacity(64)

        while let ent = Darwin.readdir(dirp) {
            if isCancelled?() == true {
                Darwin.closedir(dirp)
                return DirectoryReport(rootPath: stdRoot, totalBytes: 0, entries: [], elapsedMs: 0, isFinal: false)
            }
            let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || name == ".DS_Store" || name == ".localized" { continue }
            let dType = Int32(ent.pointee.d_type)
            if dType == DT_LNK { continue }

            let full = (stdRoot == "/" ? "/\(name)" : "\(stdRoot)/\(name)")
            let std = (full as NSString).standardizingPath
            if sensitiveCPaths.contains(std) { continue }

            var st = stat()
            guard Darwin.fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let ftype = st.st_mode & S_IFMT
            if ftype == S_IFLNK { continue }

            let isProtected = protected.contains(std)
                || sensitiveCPaths.contains(std)
                || PulseBarHygiene.isPathWhitelisted(std, entries: whitelist)
                || std == "/Applications/PulseBar.app"
                || !std.hasPrefix(home)
            let canTrash = !isProtected && fm.isDeletableFile(atPath: std)

            if ftype == S_IFDIR {
                children.append(RawChild(name: name, path: std, isDir: true, fileBytes: 0, canTrash: canTrash))
            } else if ftype == S_IFREG {
                let blkBytes = Int64(st.st_blocks) * 512
                let sz = blkBytes > 0 ? blkBytes : Int64(st.st_size)
                if sz >= 16 * 1024 {
                    children.append(RawChild(name: name, path: std, isDir: false, fileBytes: sz, canTrash: canTrash))
                }
            }
        }
        Darwin.closedir(dirp)

        let isRealHome = (home as NSString).standardizingPath == (NSHomeDirectory() as NSString).standardizingPath
        let fdaGranted = !isRealHome || hasFullDiskAccess(home: home)
        let deferredTCCAbs: Set<String> = fdaGranted ? [] : Set(
            tccGatedHomeFolderNames.map { ("\(home)/\($0)" as NSString).standardizingPath }
        )

        // Phase 2: multi-core POSIX sizing with progressive UI flush every ~45ms
        var results = [Entry?](repeating: nil, count: children.count)
        let lock = NSLock()
        var lastEmitNs = t0
        let dirCount = children.reduce(0) { $0 + ($1.isDir ? 1 : 0) }
        let perDirSec: Double = dirCount > 20 ? 0.025 : 0.050

        results.withUnsafeMutableBufferPointer { buf in
            let basePtr = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: children.count) { idx in
                if isCancelled?() == true { return }
                let ch = children[idx]
                let bytes: Int64
                let truncated: Bool
                if ch.isDir {
                    if deferredTCCAbs.contains(ch.path) {
                        // Avoid unsolicited Desktop/Documents/Downloads TCC popup bursts when scanning ~ without FDA
                        bytes = 0
                        truncated = true
                    } else {
                        let now = DispatchTime.now().uptimeNanoseconds
                        let remainingSec = now < overallDeadlineNs ? Double(overallDeadlineNs - now) / 1_000_000_000.0 : 0.004
                        let budget = min(perDirSec, max(0.006, remainingSec))
                        (bytes, truncated) = directoryBytesPOSIX(
                            ch.path,
                            sensitiveAbs: sensitiveCPaths,
                            maxEntries: 20_000,
                            maxSeconds: budget,
                            isCancelled: isCancelled
                        )
                    }
                } else {
                    bytes = ch.fileBytes
                    truncated = false
                }
                let entry = Entry(
                    id: ch.path,
                    name: ch.name,
                    path: ch.path,
                    isDirectory: ch.isDir,
                    bytes: bytes,
                    truncated: truncated,
                    canTrash: ch.canTrash,
                    isSizing: false
                )

                var progressSnapshot: DirectoryReport?
                lock.lock()
                basePtr[idx] = entry
                if onProgress != nil {
                    let now = DispatchTime.now().uptimeNanoseconds
                    if now - lastEmitNs >= 45_000_000 {
                        lastEmitNs = now
                        var snapEntries: [Entry] = []
                        snapEntries.reserveCapacity(children.count)
                        var snapTotal: Int64 = 0
                        for i in 0..<children.count {
                            if let done = basePtr[i] {
                                snapEntries.append(done)
                                snapTotal += done.bytes
                            } else {
                                let raw = children[i]
                                snapEntries.append(Entry(
                                    id: raw.path,
                                    name: raw.name,
                                    path: raw.path,
                                    isDirectory: raw.isDir,
                                    bytes: raw.fileBytes,
                                    truncated: false,
                                    canTrash: raw.canTrash,
                                    isSizing: raw.isDir
                                ))
                            }
                        }
                        snapEntries.sort {
                            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
                            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                        }
                        progressSnapshot = DirectoryReport(
                            rootPath: stdRoot,
                            totalBytes: snapTotal,
                            entries: Array(snapEntries.prefix(limit)),
                            elapsedMs: Int((now - t0) / 1_000_000),
                            isFinal: false
                        )
                    }
                }
                lock.unlock()

                if let snap = progressSnapshot, isCancelled?() != true {
                    onProgress?(snap)
                }
            }
        }

        if isCancelled?() == true {
            return DirectoryReport(rootPath: stdRoot, totalBytes: 0, entries: [], elapsedMs: 0, isFinal: false)
        }

        var entries = results.compactMap { $0 }
        let total = entries.reduce(Int64(0)) { $0 + $1.bytes }

        entries.sort {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
        return DirectoryReport(
            rootPath: stdRoot,
            totalBytes: total,
            entries: Array(entries.prefix(limit)),
            elapsedMs: elapsedMs,
            isFinal: true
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

    /// Zero-Foundation hot loop using pure POSIX opendir/readdir + fstatat + hardlink inode deduplication.
    private static func directoryBytesPOSIX(
        _ root: String,
        sensitiveAbs: Set<String>,
        maxEntries: Int,
        maxSeconds: TimeInterval,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> (bytes: Int64, truncated: Bool) {
        var total: Int64 = 0
        var visited = 0
        let deadlineNs = DispatchTime.now().uptimeNanoseconds + UInt64(maxSeconds * 1_000_000_000)
        var stack: [String] = [root]
        stack.reserveCapacity(64)
        var seenInodes = Set<UInt64>()

        while let dir = stack.popLast() {
            if isCancelled?() == true || visited >= maxEntries || DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                return (total, true)
            }
            guard let dirp = Darwin.opendir(dir) else { continue }
            let dfd = Darwin.dirfd(dirp)

            while let ent = Darwin.readdir(dirp) {
                visited += 1
                if visited > maxEntries {
                    Darwin.closedir(dirp)
                    return (total, true)
                }
                if (visited & 0xFF) == 0 && (isCancelled?() == true || DispatchTime.now().uptimeNanoseconds >= deadlineNs) {
                    Darwin.closedir(dirp)
                    return (total, true)
                }

                // Skip "." and ".." without allocating a Swift String
                let c0 = ent.pointee.d_name.0
                if c0 == 0x2E { // '.'
                    let c1 = ent.pointee.d_name.1
                    if c1 == 0 || (c1 == 0x2E && ent.pointee.d_name.2 == 0) { continue }
                }

                let dType = Int32(ent.pointee.d_type)
                if dType == DT_LNK { continue } // Never follow symlinks

                var st = stat()
                let statOK: Bool = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { cname in
                        Darwin.fstatat(dfd, cname, &st, AT_SYMLINK_NOFOLLOW) == 0
                    }
                }
                guard statOK else { continue }

                let ftype = st.st_mode & S_IFMT
                if ftype == S_IFDIR {
                    let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                    }
                    let full = "\(dir)/\(name)"
                    if !sensitiveAbs.contains(full) {
                        stack.append(full)
                    }
                } else if ftype == S_IFREG {
                    // Hardlink deduplication (matches du & Mole)
                    if st.st_nlink > 1 {
                        let key = (UInt64(UInt32(bitPattern: st.st_dev)) << 32) ^ UInt64(st.st_ino)
                        if !seenInodes.insert(key).inserted { continue }
                    }
                    let blkBytes = Int64(st.st_blocks) * 512
                    total += blkBytes > 0 ? blkBytes : Int64(st.st_size)
                }
            }
            Darwin.closedir(dirp)
        }
        return (total, false)
    }

    /// Pure-POSIX bounded scan returning the largest files (never follows symlinks, skips TCC-sensitive dirs).
    static func scanTopLargeFiles(
        root: String = NSHomeDirectory(),
        home: String = NSHomeDirectory(),
        limit: Int = 20,
        minBytes: Int64 = 50 * 1024 * 1024,
        maxMs: Int = 450
    ) -> [Entry] {
        let stdRoot = (root as NSString).standardizingPath
        let stdHome = (home as NSString).standardizingPath
        var sensitiveAbs = Set(tccSensitiveRelPaths.map { ("\(home)/\($0)" as NSString).standardizingPath })
        if stdRoot == stdHome && stdHome == (NSHomeDirectory() as NSString).standardizingPath && !hasFullDiskAccess(home: home) {
            for f in tccGatedHomeFolderNames {
                sensitiveAbs.insert(("\(home)/\(f)" as NSString).standardizingPath)
            }
        }
        let (whitelist, _) = PulseBarHygiene.loadWhitelist(home: home)
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(maxMs) * 1_000_000

        var stack: [String] = [stdRoot]
        var top: [Entry] = []
        top.reserveCapacity(limit + 1)
        var threshold = minBytes
        var seenInodes = Set<UInt64>()
        var ticks = 0

        while let dir = stack.popLast() {
            ticks += 1
            if (ticks & 63) == 0 && DispatchTime.now().uptimeNanoseconds >= deadline { break }
            if sensitiveAbs.contains(dir) { continue }
            guard let dirp = Darwin.opendir(dir) else { continue }
            let dfd = Darwin.dirfd(dirp)

            while let ent = Darwin.readdir(dirp) {
                let c0 = ent.pointee.d_name.0
                if c0 == 0x2E {
                    let c1 = ent.pointee.d_name.1
                    if c1 == 0 || (c1 == 0x2E && ent.pointee.d_name.2 == 0) { continue }
                }
                if Int32(ent.pointee.d_type) == DT_LNK { continue }

                var st = stat()
                let ok: Bool = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { cname in
                        Darwin.fstatat(dfd, cname, &st, AT_SYMLINK_NOFOLLOW) == 0
                    }
                }
                guard ok else { continue }

                let ftype = st.st_mode & S_IFMT
                if ftype == S_IFDIR {
                    let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                    }
                    if name == ".Trash" || name == ".git" { continue }
                    let full = "\(dir)/\(name)"
                    if !sensitiveAbs.contains(full) { stack.append(full) }
                } else if ftype == S_IFREG {
                    let blkBytes = Int64(st.st_blocks) * 512
                    let size = blkBytes > 0 ? blkBytes : Int64(st.st_size)
                    guard size >= threshold else { continue }
                    if st.st_nlink > 1 {
                        let key = (UInt64(UInt32(bitPattern: st.st_dev)) << 32) ^ UInt64(st.st_ino)
                        if !seenInodes.insert(key).inserted { continue }
                    }
                    let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                    }
                    let full = ("\(dir)/\(name)" as NSString).standardizingPath
                    let canTrash = !PulseBarHygiene.isPathWhitelisted(full, entries: whitelist) && FileManager.default.isDeletableFile(atPath: full)
                    top.append(Entry(id: full, name: name, path: full, isDirectory: false, bytes: size, truncated: false, canTrash: canTrash, isSizing: false))
                    top.sort { $0.bytes > $1.bytes }
                    if top.count > limit {
                        top.removeLast()
                        threshold = top.last?.bytes ?? minBytes
                    }
                }
            }
            Darwin.closedir(dirp)
        }
        return top
    }

    struct DuplicateGroup: Identifiable, Hashable {
        let id: String       // SHA-256 hex
        let fileBytes: Int64
        let paths: [String]
        var reclaimableBytes: Int64 { fileBytes * Int64(max(0, paths.count - 1)) }
    }

    /// 3-stage funnel duplicate detector (size -> 4KB prefix SHA-256 -> full SHA-256).
    /// Strictly on-demand, skips symlinks & TCC-sensitive dirs, bounded deadline.
    static func scanDuplicateFiles(
        root: String = NSHomeDirectory(),
        home: String = NSHomeDirectory(),
        minBytes: Int64 = 10 * 1024 * 1024,
        maxMs: Int = 600
    ) -> [DuplicateGroup] {
        let stdRoot = (root as NSString).standardizingPath
        let stdHome = (home as NSString).standardizingPath
        var sensitiveAbs = Set(tccSensitiveRelPaths.map { ("\(home)/\($0)" as NSString).standardizingPath })
        if stdRoot == stdHome && stdHome == (NSHomeDirectory() as NSString).standardizingPath && !hasFullDiskAccess(home: home) {
            for f in tccGatedHomeFolderNames {
                sensitiveAbs.insert(("\(home)/\(f)" as NSString).standardizingPath)
            }
        }
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(maxMs) * 1_000_000

        // Stage 1: Group regular files >= minBytes by exact byte size
        var bySize: [Int64: [String]] = [:]
        var stack: [String] = [stdRoot]
        var seenInodes = Set<UInt64>()
        var ticks = 0
        while let dir = stack.popLast() {
            ticks += 1
            if (ticks & 63) == 0 && DispatchTime.now().uptimeNanoseconds >= deadline { break }
            if sensitiveAbs.contains(dir) { continue }
            guard let dirp = Darwin.opendir(dir) else { continue }
            let dfd = Darwin.dirfd(dirp)
            while let ent = Darwin.readdir(dirp) {
                let c0 = ent.pointee.d_name.0
                if c0 == 0x2E {
                    let c1 = ent.pointee.d_name.1
                    if c1 == 0 || (c1 == 0x2E && ent.pointee.d_name.2 == 0) { continue }
                }
                if Int32(ent.pointee.d_type) == DT_LNK { continue }
                var st = stat()
                let ok: Bool = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { cname in
                        Darwin.fstatat(dfd, cname, &st, AT_SYMLINK_NOFOLLOW) == 0
                    }
                }
                guard ok else { continue }
                let ftype = st.st_mode & S_IFMT
                if ftype == S_IFDIR {
                    let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                    }
                    if name == ".Trash" || name == ".git" { continue }
                    let full = "\(dir)/\(name)"
                    if !sensitiveAbs.contains(full) { stack.append(full) }
                } else if ftype == S_IFREG {
                    let sz = Int64(st.st_size)
                    guard sz >= minBytes else { continue }
                    if st.st_nlink > 1 {
                        let key = (UInt64(UInt32(bitPattern: st.st_dev)) << 32) ^ UInt64(st.st_ino)
                        if !seenInodes.insert(key).inserted { continue }
                    }
                    let name = withUnsafePointer(to: &ent.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
                    }
                    bySize[sz, default: []].append("\(dir)/\(name)")
                }
            }
            Darwin.closedir(dirp)
        }

        // Stage 2: 4KB prefix fingerprint only for size collisions
        func prefixHash(_ path: String) -> String? {
            let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { return nil }
            defer { Darwin.close(fd) }
            var buf = [UInt8](repeating: 0, count: 4096)
            let n = Darwin.pread(fd, &buf, 4096, 0)
            guard n > 0 else { return nil }
            return SHA256.hash(data: Data(buf[0..<n])).prefix(8).map { String(format: "%02x", $0) }.joined()
        }

        func fullHash(_ path: String) -> String? {
            guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? fh.close() }
            var hasher = SHA256()
            while true {
                let chunk = fh.readData(ofLength: 256 * 1024)
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }

        var groups: [DuplicateGroup] = []
        for (sz, paths) in bySize where paths.count >= 2 {
            if DispatchTime.now().uptimeNanoseconds >= deadline { break }
            var byPrefix: [String: [String]] = [:]
            for p in paths {
                if let ph = prefixHash(p) {
                    byPrefix[ph, default: []].append(p)
                }
            }
            // Stage 3: Full SHA-256 only for prefix collisions
            for (_, pPaths) in byPrefix where pPaths.count >= 2 {
                if DispatchTime.now().uptimeNanoseconds >= deadline { break }
                var byFull: [String: [String]] = [:]
                for p in pPaths {
                    if let fh = fullHash(p) {
                        byFull[fh, default: []].append(p)
                    }
                }
                for (hash, dupPaths) in byFull where dupPaths.count >= 2 {
                    groups.append(DuplicateGroup(id: hash, fileBytes: sz, paths: dupPaths.sorted()))
                }
            }
        }
        return groups.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }
}
