import Foundation
import AppKit
import CoreGraphics
import ApplicationServices

// MARK: - Multi-Tier Menu Bar Item Finder & Reorderer (macOS 14–27 Compatible, Zero Background Polling)
// Tier 1 (macOS 14–27 with Accessibility): Reads exact AXExtrasMenuBar coordinates, supports direct AXPress
//         (opens the app's menu bar popover even when crowded) and synthetic ⌘-drag reordering (move left/right/first/last).
// Tier 2 (macOS 14–15 without Accessibility): Reads CGWindowList layer-25 status items with notch detection.
// Tier 3 (macOS 26+ Tahoe without Accessibility): Lists running third-party menu-bar (.accessory) apps via
//         NSWorkspace so the finder is never empty even under Apple's new ControlCenter/MenuBarAgent isolation.

struct MenuBarItemInfo: Identifiable, Hashable {
    let id: String
    let pid: Int32
    let appName: String
    let windowTitle: String
    let x: CGFloat
    let y: CGFloat
    let width: CGFloat
    let isBehindNotch: Bool
    let isHiddenByBar: Bool
    let hasExactPosition: Bool
    let axIndex: Int?
}

enum MenuBarFinderService {
    private static let reorderStateLock = NSLock()
    private static var _isReorderingInProgress = false
    private static var _suppressOutsideDismissUntil: CFAbsoluteTime = 0

    static var isReorderingOrCoolingDown: Bool {
        reorderStateLock.lock()
        let active = _isReorderingInProgress || CFAbsoluteTimeGetCurrent() < _suppressOutsideDismissUntil
        reorderStateLock.unlock()
        return active
    }

    static var isTahoeOrLater: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
    }

    static var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    static func requestAccessibilityPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        openAccessibilitySettings()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openSystemMenuBarSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    static func listAllItems() -> [MenuBarItemInfo] {
        // Compute screen & notch bounds once
        let screen = NSScreen.main ?? NSScreen.screens.first
        let screenMinX = screen?.frame.minX ?? 0
        let screenMaxX = screen?.frame.maxX ?? 1920
        var notchMinX: CGFloat? = nil
        var notchMaxX: CGFloat? = nil
        if let s = screen, let left = s.auxiliaryTopLeftArea, let right = s.auxiliaryTopRightArea {
            if right.minX > left.maxX + 4 {
                notchMinX = left.maxX
                notchMaxX = right.minX
            }
        }

        // Tier 1: Exact Accessibility AXExtrasMenuBar items (works across macOS 14–27 when Accessibility is granted)
        if AXIsProcessTrusted() {
            let axItems = listViaAccessibility(screenMinX: screenMinX, screenMaxX: screenMaxX, notchMinX: notchMinX, notchMaxX: notchMaxX)
            if !axItems.isEmpty {
                return axItems
            }
        }

        // Tier 2: Legacy CGWindowList layer-25 (works on macOS 14–15 without Accessibility)
        let cgItems = listViaCGWindowList(screenMinX: screenMinX, screenMaxX: screenMaxX, notchMinX: notchMinX, notchMaxX: notchMaxX)
        if !cgItems.isEmpty {
            return cgItems
        }

        // Tier 3: Running third-party menu-bar (.accessory) apps fallback (works on macOS 26/27 Tahoe with zero permissions)
        return listRunningMenuBarApps()
    }

    private static let excludedSystemNames: Set<String> = [
        "ControlCenter", "SystemUIServer", "Window Server",
        "MenuBarAgent", "TextInputMenuAgent", "Siri", "Spotlight",
        "NotificationCenter", "WiFiAgent", "AirPlayUIAgent"
    ]

    private static func listViaAccessibility(
        screenMinX: CGFloat,
        screenMaxX: CGFloat,
        notchMinX: CGFloat?,
        notchMaxX: CGFloat?
    ) -> [MenuBarItemInfo] {
        var items: [MenuBarItemInfo] = []
        var seenKey = Set<String>()
        let selfPID = getpid()
        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            if pid == selfPID { continue }
            if let bid = app.bundleIdentifier, bid.hasPrefix("com.apple.") { continue }
            guard let name = app.localizedName, !name.isEmpty else { continue }
            if excludedSystemNames.contains(name) { continue }

            let axApp = AXUIElementCreateApplication(pid)
            var extrasRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasRef) == .success,
                  let extras = extrasRef else { continue }
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(extras as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement], !children.isEmpty else { continue }

            for (idx, el) in children.enumerated() {
                var posRef: CFTypeRef?
                var szRef: CFTypeRef?
                var titleRef: CFTypeRef?
                var descRef: CFTypeRef?
                AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef)
                AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &szRef)
                AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &titleRef)
                AXUIElementCopyAttributeValue(el, kAXDescriptionAttribute as CFString, &descRef)

                var pt = CGPoint.zero
                var sz = CGSize(width: 24, height: 24)
                if let p = posRef { AXValueGetValue(p as! AXValue, .cgPoint, &pt) }
                if let s = szRef { AXValueGetValue(s as! AXValue, .cgSize, &sz) }
                // Skip zero-sized / unmounted status items
                if sz.width <= 1 || sz.height <= 1 { continue }

                let rawTitle = (titleRef as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (descRef as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? ""
                // Avoid redundant subtitle when AXTitle/AXDescription repeats the app name
                let title = rawTitle.caseInsensitiveCompare(name) == .orderedSame ? "" : rawTitle

                // Deduplicate identical app items at overlapping x positions (e.g. multi-element status wrappers)
                let dedupKey = "\(pid)|\(Int(round(pt.x / 4.0)))|\(title.lowercased())"
                guard seenKey.insert(dedupKey).inserted else { continue }

                let hiddenByBar = (pt.x + sz.width) <= screenMinX + 2 || pt.y < -4
                let behind: Bool = {
                    if hiddenByBar || pt.x >= screenMaxX { return false }
                    if let nMin = notchMinX, let nMax = notchMaxX {
                        if (pt.x + sz.width) > nMin && pt.x < nMax { return true }
                        if pt.x < nMin { return true }
                    }
                    return false
                }()

                items.append(MenuBarItemInfo(
                    id: "ax|\(pid)|\(idx)",
                    pid: pid,
                    appName: name,
                    windowTitle: title,
                    x: pt.x,
                    y: pt.y,
                    width: max(sz.width, 16),
                    isBehindNotch: behind,
                    isHiddenByBar: hiddenByBar,
                    hasExactPosition: true,
                    axIndex: idx
                ))
            }
        }
        // Sort left-to-right matching exact visual order in the macOS menu bar
        return items.sorted {
            if abs($0.x - $1.x) >= 1 { return $0.x < $1.x }
            return $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending
        }
    }

    private static func listViaCGWindowList(
        screenMinX: CGFloat,
        screenMaxX: CGFloat,
        notchMinX: CGFloat?,
        notchMaxX: CGFloat?
    ) -> [MenuBarItemInfo] {
        let opts: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
            return []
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

            let key = "cg|\(pid)|\(owner)|\(title)|\(Int(rect.minX))"
            guard seen.insert(key).inserted else { continue }
            items.append(MenuBarItemInfo(
                id: key,
                pid: pid,
                appName: owner,
                windowTitle: title,
                x: rect.minX,
                y: rect.minY,
                width: rect.width,
                isBehindNotch: behind,
                isHiddenByBar: hiddenByBar,
                hasExactPosition: true,
                axIndex: nil
            ))
        }
        return items.sorted {
            if abs($0.x - $1.x) >= 1 { return $0.x < $1.x }
            return $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending
        }
    }

    private static func listRunningMenuBarApps() -> [MenuBarItemInfo] {
        let selfBID = Bundle.main.bundleIdentifier ?? "dev.gaecoli.pulsebar"
        var items: [MenuBarItemInfo] = []
        var seenBID = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .accessory else { continue }
            guard let bid = app.bundleIdentifier, !bid.isEmpty, !bid.hasPrefix("com.apple."), bid != selfBID else { continue }
            let lowBID = bid.lowercased()
            let name = app.localizedName ?? bid
            let lowName = name.lowercased()
            // Skip headless browser/daemon helpers that have no menu bar UI
            if lowBID.contains(".helper") || lowName.contains("helper") || lowName.contains("computer use") || lowName.contains("xpc") {
                continue
            }
            guard seenBID.insert(bid).inserted else { continue }
            items.append(MenuBarItemInfo(
                id: "app|\(app.processIdentifier)|\(bid)",
                pid: app.processIdentifier,
                appName: name,
                windowTitle: L("后台菜单栏应用", "Menu Bar App"),
                x: 0,
                y: 0,
                width: 24,
                isBehindNotch: false,
                isHiddenByBar: false,
                hasExactPosition: false,
                axIndex: nil
            ))
        }
        return items.sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }

    /// Triggers the app's menu bar icon directly via AXPress when Accessibility is granted, otherwise activates the app.
    static func triggerOrActivate(_ item: MenuBarItemInfo) {
        if AXIsProcessTrusted(), let axIndex = item.axIndex {
            let axApp = AXUIElementCreateApplication(item.pid)
            var extrasRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXExtrasMenuBarAttribute as CFString, &extrasRef) == .success,
               let extras = extrasRef {
                var childrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(extras as! AXUIElement, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                   let children = childrenRef as? [AXUIElement],
                   axIndex < children.count {
                    if AXUIElementPerformAction(children[axIndex], kAXPressAction as CFString) == .success {
                        return
                    }
                }
            }
        }
        activateApp(pid: item.pid)
    }

    /// Reorders a menu bar icon to a target x-position via smooth native macOS ⌘-drag (requires Accessibility).
    @discardableResult
    static func reorderItem(_ item: MenuBarItemInfo, toX targetX: CGFloat) -> Bool {
        guard AXIsProcessTrusted(), item.hasExactPosition, item.y >= 0 else { return false }
        let startX = item.x + max(6, item.width * 0.5)
        let barY = max(10, item.y + 11)
        let startPt = CGPoint(x: startX, y: barY)
        let endPt = CGPoint(x: targetX, y: barY)
        if abs(endPt.x - startPt.x) < 3 { return false }

        let savedCursor = CGEvent(source: nil)?.location
        guard let src = CGEventSource(stateID: .hidSystemState) else { return false }

        reorderStateLock.lock()
        _isReorderingInProgress = true
        reorderStateLock.unlock()
        defer {
            reorderStateLock.lock()
            _isReorderingInProgress = false
            _suppressOutsideDismissUntil = CFAbsoluteTimeGetCurrent() + 0.45
            reorderStateLock.unlock()
        }

        // 1. Move real pointer onto the menu bar icon first so WindowServer targets it
        CGWarpMouseCursorPosition(startPt)
        if let move = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: startPt, mouseButton: .left) {
            move.post(tap: .cghidEventTap)
        }
        usleep(40_000)

        // 2. Press & hold Command key (kVK_Command = 0x37) before mouseDown
        if let cmdDown = CGEvent(keyboardEventSource: src, virtualKey: 0x37, keyDown: true) {
            cmdDown.flags = .maskCommand
            cmdDown.post(tap: .cghidEventTap)
        }
        usleep(40_000)

        // 3. Left mouseDown with Command held
        guard let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: startPt, mouseButton: .left) else {
            if let cmdUp = CGEvent(keyboardEventSource: src, virtualKey: 0x37, keyDown: false) {
                cmdUp.flags = []
                cmdUp.post(tap: .cghidEventTap)
            }
            return false
        }
        down.flags = .maskCommand
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        down.post(tap: .cghidEventTap)
        usleep(65_000)

        // 4. Initial nudge past WindowServer's drag hysteresis threshold (~8px)
        let dir: CGFloat = endPt.x >= startPt.x ? 1.0 : -1.0
        let nudgePt = CGPoint(x: startPt.x + dir * min(8.0, abs(endPt.x - startPt.x)), y: barY)
        if let nudge = CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: nudgePt, mouseButton: .left) {
            nudge.flags = .maskCommand
            nudge.post(tap: .cghidEventTap)
        }
        usleep(50_000)

        // 5. Smooth multi-step drag across menu bar so macOS shifts neighboring status items
        let steps = max(8, min(18, Int(abs(endPt.x - startPt.x) / 28.0)))
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let pt = CGPoint(x: startPt.x + (endPt.x - startPt.x) * t, y: barY)
            if let drag = CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left) {
                drag.flags = .maskCommand
                drag.post(tap: .cghidEventTap)
            }
            usleep(16_000)
        }
        usleep(70_000)

        // 6. Release mouseUp, then Command keyUp, then restore cursor
        if let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: endPt, mouseButton: .left) {
            up.flags = .maskCommand
            up.post(tap: .cghidEventTap)
        }
        usleep(35_000)
        if let cmdUp = CGEvent(keyboardEventSource: src, virtualKey: 0x37, keyDown: false) {
            cmdUp.flags = []
            cmdUp.post(tap: .cghidEventTap)
        }
        if let saved = savedCursor {
            usleep(25_000)
            CGWarpMouseCursorPosition(saved)
        }
        return true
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
