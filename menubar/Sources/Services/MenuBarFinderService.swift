import Foundation
import AppKit
import CoreGraphics

// MARK: - Zero-Polling Global Menu Bar Item Finder (Notch Overflow Rescue)
// Reads macOS layer-25 status bar windows ONLY when invoked (0% idle CPU, 0 bytes idle RAM).
// Tags items positioned inside/left of the MacBook notch so hidden icons (e.g. Orca, Docker, etc.)
// are pinned right at the top for instant search & one-click app activation.

struct MenuBarItemInfo: Identifiable, Hashable {
    let id: String
    let pid: Int32
    let appName: String
    let windowTitle: String
    let x: CGFloat
    let width: CGFloat
    let isBehindNotch: Bool
    let isHiddenByBar: Bool
}

enum MenuBarFinderService {
    static func listAllItems() -> [MenuBarItemInfo] {
        let opts: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        // Compute notch horizontal safe band on the main/active screen
        let screen = NSScreen.main ?? NSScreen.screens.first
        let screenMinX = screen?.frame.minX ?? 0
        let screenMaxX = screen?.frame.maxX ?? 1920
        var notchMinX: CGFloat? = nil
        var notchMaxX: CGFloat? = nil
        if let s = screen, let left = s.auxiliaryTopLeftArea, let right = s.auxiliaryTopRightArea {
            let gapLeft = left.maxX
            let gapRight = right.minX
            if gapRight > gapLeft + 4 {
                notchMinX = gapLeft
                notchMaxX = gapRight
            }
        }

        var items: [MenuBarItemInfo] = []
        var seen = Set<String>()
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 25,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.height > 10 && rect.height <= 44,
                  rect.width >= 8 && rect.width <= 320 else { continue }

            let owner = (info[kCGWindowOwnerName as String] as? String) ?? "App \(pid)"
            if owner == "PulseBar" || owner == "Window Server" || owner == "ControlCenter" || owner == "SystemUIServer" || owner == "TextInputMenuAgent" || owner == "Spotlight" {
                continue
            }
            let title = (info[kCGWindowName as String] as? String) ?? ""
            let hiddenByBar = rect.maxX <= screenMinX + 2
            let behind: Bool = {
                if hiddenByBar || rect.minX >= screenMaxX { return false }
                if let nMin = notchMinX, let nMax = notchMaxX {
                    if rect.maxX > nMin && rect.minX < nMax { return true }
                    if rect.minX < nMin { return true }
                }
                return false
            }()

            let key = "\(pid)|\(owner)|\(title)|\(Int(rect.minX))"
            guard seen.insert(key).inserted else { continue }
            items.append(MenuBarItemInfo(
                id: key,
                pid: pid,
                appName: owner,
                windowTitle: title,
                x: rect.minX,
                width: rect.width,
                isBehindNotch: behind,
                isHiddenByBar: hiddenByBar
            ))
        }

        // Pin Hidden-Bar & notch-occluded items first, then alphabetical
        return items.sorted {
            let aHidden = $0.isHiddenByBar || $0.isBehindNotch
            let bHidden = $1.isHiddenByBar || $1.isBehindNotch
            if aHidden != bHidden { return aHidden && !bHidden }
            if $0.appName != $1.appName { return $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
            return $0.x < $1.x
        }
    }

    static func activateApp(pid: Int32) {
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.activate(options: [.activateAllWindows])
        }
    }

    static func revealApp(pid: Int32) {
        if let url = NSRunningApplication(processIdentifier: pid)?.bundleURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
