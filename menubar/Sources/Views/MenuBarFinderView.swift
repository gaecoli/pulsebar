import SwiftUI
import AppKit

// MARK: - Visual Menu Bar Layout & Icon Manager (macOS 14–27 Compatible)

struct MenuBarFinderView: View {
    var onClose: () -> Void
    @Bindable var prefs = MenuBarPreferences.shared
    @State private var query: String = ""
    @State private var items: [MenuBarItemInfo] = []
    @State private var selectedIndex: Int = 0
    @State private var axGranted: Bool = MenuBarFinderService.isAccessibilityGranted
    @State private var isMoving: Bool = false
    @State private var dropTargetID: String? = nil
    @State private var statusBanner: String? = nil
    @State private var axPollTimer: Timer? = nil
    @FocusState private var searchFocused: Bool

    private var filtered: [MenuBarItemInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return items }
        return items.filter {
            $0.appName.lowercased().contains(q) || $0.windowTitle.lowercased().contains(q)
        }
    }

    private var hiddenCount: Int {
        items.filter { $0.isHiddenByBar || $0.isBehindNotch }.count
    }

    private var canReorder: Bool {
        axGranted && items.count >= 2 && items.allSatisfy(\.hasExactPosition)
    }

    var body: some View {
        let _ = prefs.language
        ZStack {
            VisualEffectBackdrop(material: .popover, blending: .behindWindow)
                .ignoresSafeArea()
            DS.Palette.windowScrim
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 9) {
                // Header
                HStack(spacing: 6) {
                    Image(systemName: "menubar.rectangle")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                    Text(L("菜单栏图标管理", "Menu Bar Manager"))
                        .font(DS.Typography.sectionTitle)
                    if isMoving {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text(L("正在调整顺序…", "Reordering…"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(DS.Palette.accent)
                        }
                    } else if hiddenCount > 0 {
                        Text(L("\(hiddenCount) 隐藏", "\(hiddenCount) hidden"))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(DS.Palette.warning)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(DS.Palette.warning.opacity(0.14), in: Capsule())
                    }
                    Spacer()
                    Text("\(filtered.count)")
                        .font(DS.Typography.code)
                        .foregroundStyle(.secondary)
                    Button {
                        refreshItems()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L("刷新菜单栏图标", "Refresh menu bar items"))
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .background(WindowDragArea())

                // Visual horizontal Menu Bar mirror strip (drag icons directly left ↔ right!)
                if canReorder {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Text(L("菜单栏实时排列（左右拖拽图标即可同步顶部菜单栏）", "Live Menu Bar Order (drag icons left ↔ right)"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                MenuBarFinderService.openSystemMenuBarSettings()
                            } label: {
                                Text(L("系统菜单栏", "System"))
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2)
                                    .background(DS.Palette.surfaceSubtle, in: Capsule())
                                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                Text(L("左", "L"))
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                                    .padding(.trailing, 2)
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    let isDrop = dropTargetID == item.id
                                    HStack(spacing: 4) {
                                        if let icon = NSRunningApplication(processIdentifier: item.pid)?.icon {
                                            Image(nsImage: icon)
                                                .resizable()
                                                .interpolation(.high)
                                                .frame(width: 15, height: 15)
                                        } else {
                                            Image(systemName: "app.dashed")
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 15, height: 15)
                                        }
                                        Text(item.appName)
                                            .font(.system(size: 9.5, weight: .medium))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(
                                        isDrop ? DS.Palette.accent.opacity(0.22) : DS.Palette.cardFill,
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(isDrop ? DS.Palette.accent : DS.Palette.cardBorder, lineWidth: isDrop ? 1.2 : 0.6)
                                    )
                                    .draggable(item.id) {
                                        Text(item.appName)
                                            .font(.system(size: 10, weight: .semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(DS.Palette.cardFill, in: Capsule())
                                    }
                                    .dropDestination(for: String.self) { droppedIDs, _ in
                                        handleDrop(droppedIDs: droppedIDs, targetItem: item)
                                    } isTargeted: { targeted in
                                        dropTargetID = targeted ? item.id : (dropTargetID == item.id ? nil : dropTargetID)
                                    }
                                    .help(L("拖拽调整「\(item.appName)」在顶部菜单栏的位置（当前第 \(idx + 1) 位）", "Drag to reorder \(item.appName) in the top menu bar (#\(idx + 1))"))
                                }
                                Text(L("右", "R"))
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                                    .padding(.leading, 2)
                            }
                            .padding(.vertical, 2)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.6))
                    }
                } else if !axGranted {
                    // Clear actionable Accessibility banner (auto-activates live once granted, no restart needed!)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "hand.raised.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(DS.Palette.warning)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("需要「辅助功能」权限才能读取并移动顶部菜单栏图标", "Accessibility permission required to reorder menu bar icons"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(L("若设置里已有 PulseBar 但仍无效，请先选中点「-」移除再重新勾选（清除旧签名缓存），授权后自动生效", "If PulseBar is already listed, select it, click '-' to remove stale cache, then re-add"))
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        HStack(spacing: 6) {
                            Button {
                                MenuBarFinderService.requestAccessibilityPermission()
                            } label: {
                                Label(L("打开辅助功能设置", "Open Accessibility"), systemImage: "lock.open.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(DS.Palette.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                MenuBarFinderService.openSystemMenuBarSettings()
                            } label: {
                                Text(L("系统菜单栏设置", "System Menu Bar"))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(DS.Palette.cardFill, in: Capsule())
                                    .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.6))
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button {
                                refreshItems()
                            } label: {
                                Text(L("重新检测", "Re-check"))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(DS.Palette.accent)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(9)
                    .background(DS.Palette.warning.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(DS.Palette.warning.opacity(0.28), lineWidth: 0.7))
                } else if !MenuBarFinderService.isTahoeOrLater {
                    HStack(spacing: 6) {
                        Image(systemName: prefs.hiddenBarEnabled ? (prefs.hiddenBarCollapsed ? "eye.slash" : "eye") : "menubar.arrow.up.rectangle")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(prefs.hiddenBarEnabled ? DS.Palette.accent : .secondary)
                        Text(prefs.hiddenBarEnabled ? (prefs.hiddenBarCollapsed ? L("菜单栏已收纳", "Hidden Bar Collapsed") : L("菜单栏已展开", "Hidden Bar Expanded")) : L("菜单栏收纳 (Hidden Bar)", "Menu Bar Collapse (Hidden Bar)"))
                            .font(.system(size: 10, weight: .medium))
                        Spacer(minLength: 4)
                        Button {
                            if prefs.hiddenBarEnabled {
                                prefs.toggleHiddenBar()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { refreshItems() }
                            } else {
                                prefs.hiddenBarEnabled = true
                            }
                        } label: {
                            Text(prefs.hiddenBarEnabled ? (prefs.hiddenBarCollapsed ? L("展开", "Expand") : L("收起", "Collapse")) : L("开启", "Enable"))
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(DS.Palette.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                }

                if let msg = statusBanner {
                    Text(msg)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(DS.Palette.accent)
                }

                TextField(L("搜索菜单栏应用（如 Surge / Orca）… ↑↓ 选，⏎ 打开", "Search menu bar app… ↑↓ select, ⏎ open"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .focused($searchFocused)
                    .onSubmit {
                        activateSelected()
                    }
                    .onChange(of: query) { _, _ in
                        selectedIndex = 0
                    }

                ScrollView(.vertical, showsIndicators: false) {
                    if filtered.isEmpty {
                        Text(L("未找到匹配的菜单栏应用", "No matching menu bar apps"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                            .background(ZeroScrollbarHelper())
                    } else {
                        VStack(spacing: 4) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                                let isSel = idx == min(selectedIndex, max(0, filtered.count - 1))
                                let realIdx = items.firstIndex(where: { $0.id == item.id })
                                let isDrop = dropTargetID == item.id
                                HStack(spacing: 8) {
                                    if canReorder {
                                        Image(systemName: "line.3.horizontal")
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(.tertiary)
                                            .frame(width: 12)
                                    }

                                    Button {
                                        MenuBarFinderService.triggerOrActivate(item)
                                    } label: {
                                        HStack(spacing: 8) {
                                            if let icon = NSRunningApplication(processIdentifier: item.pid)?.icon {
                                                Image(nsImage: icon)
                                                    .resizable()
                                                    .interpolation(.high)
                                                    .frame(width: 18, height: 18)
                                            } else {
                                                Image(systemName: "app.dashed")
                                                    .font(.system(size: 14))
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 18, height: 18)
                                            }
                                            VStack(alignment: .leading, spacing: 1) {
                                                HStack(spacing: 5) {
                                                    Text(item.appName)
                                                        .font(.system(size: 11, weight: .medium))
                                                        .lineLimit(1)
                                                    if canReorder, let rIdx = realIdx {
                                                        Text("#\(rIdx + 1)")
                                                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                                                            .foregroundStyle(.tertiary)
                                                    }
                                                }
                                                if !item.windowTitle.isEmpty {
                                                    Text(item.windowTitle)
                                                        .font(.system(size: 9))
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if item.isHiddenByBar {
                                        Text(L("已收纳", "Hidden"))
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundStyle(DS.Palette.accent)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(DS.Palette.accent.opacity(0.14), in: Capsule())
                                    } else if item.isBehindNotch {
                                        Text(L("刘海遮挡", "Notch"))
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundStyle(DS.Palette.warning)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(DS.Palette.warning.opacity(0.14), in: Capsule())
                                    }

                                    // One-click reorder controls (leftmost / left / right / rightmost)
                                    if canReorder, let rIdx = realIdx {
                                        let canLeft = rIdx > 0 && !isMoving
                                        let canRight = rIdx < items.count - 1 && !isMoving
                                        HStack(spacing: 2.5) {
                                            Button {
                                                moveItem(at: rIdx, toIndex: 0)
                                            } label: {
                                                Image(systemName: "arrow.left.to.line")
                                                    .font(.system(size: 8.8, weight: .semibold))
                                                    .foregroundStyle(canLeft ? Color.secondary : Color.secondary.opacity(0.25))
                                                    .frame(width: 20, height: 20)
                                                    .background(DS.Palette.surfaceSubtle, in: Circle())
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(!canLeft)
                                            .help(L("移到菜单栏最左侧", "Move to leftmost"))

                                            Button {
                                                moveItem(at: rIdx, toIndex: rIdx - 1)
                                            } label: {
                                                Image(systemName: "chevron.left")
                                                    .font(.system(size: 8.8, weight: .bold))
                                                    .foregroundStyle(canLeft ? Color.primary : Color.secondary.opacity(0.25))
                                                    .frame(width: 20, height: 20)
                                                    .background(DS.Palette.surfaceSubtle, in: Circle())
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(!canLeft)
                                            .help(L("左移一位", "Move left"))

                                            Button {
                                                moveItem(at: rIdx, toIndex: rIdx + 1)
                                            } label: {
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 8.8, weight: .bold))
                                                    .foregroundStyle(canRight ? Color.primary : Color.secondary.opacity(0.25))
                                                    .frame(width: 20, height: 20)
                                                    .background(DS.Palette.surfaceSubtle, in: Circle())
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(!canRight)
                                            .help(L("右移一位", "Move right"))

                                            Button {
                                                moveItem(at: rIdx, toIndex: items.count - 1)
                                            } label: {
                                                Image(systemName: "arrow.right.to.line")
                                                    .font(.system(size: 8.8, weight: .semibold))
                                                    .foregroundStyle(canRight ? Color.secondary : Color.secondary.opacity(0.25))
                                                    .frame(width: 20, height: 20)
                                                    .background(DS.Palette.surfaceSubtle, in: Circle())
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(!canRight)
                                            .help(L("移到菜单栏最右侧", "Move to rightmost"))
                                        }
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    (isDrop ? DS.Palette.accent.opacity(0.20) : (isSel ? DS.Palette.accent.opacity(0.11) : DS.Palette.cardFill)),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(isDrop ? DS.Palette.accent : (isSel ? DS.Palette.accent.opacity(0.35) : DS.Palette.cardBorder), lineWidth: isDrop ? 1.2 : 0.6)
                                )
                                .draggable(item.id) {
                                    Text(item.appName)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(DS.Palette.cardFill, in: Capsule())
                                }
                                .dropDestination(for: String.self) { droppedIDs, _ in
                                    handleDrop(droppedIDs: droppedIDs, targetItem: item)
                                } isTargeted: { targeted in
                                    dropTargetID = targeted ? item.id : (dropTargetID == item.id ? nil : dropTargetID)
                                }
                                .contextMenu {
                                    Button(L("打开 / 激活 \(item.appName)", "Open / Activate \(item.appName)")) {
                                        MenuBarFinderService.triggerOrActivate(item)
                                        onClose()
                                    }
                                    if canReorder, let rIdx = realIdx {
                                        if rIdx > 0 {
                                            Button(L("左移一位", "Move Left")) {
                                                moveItem(at: rIdx, toIndex: rIdx - 1)
                                            }
                                            Button(L("移到菜单栏最左侧", "Move to Leftmost")) {
                                                moveItem(at: rIdx, toIndex: 0)
                                            }
                                        }
                                        if rIdx < items.count - 1 {
                                            Button(L("右移一位", "Move Right")) {
                                                moveItem(at: rIdx, toIndex: rIdx + 1)
                                            }
                                            Button(L("移到菜单栏最右侧", "Move to Rightmost")) {
                                                moveItem(at: rIdx, toIndex: items.count - 1)
                                            }
                                        }
                                    }
                                    Button(L("在 Finder 中显示", "Reveal in Finder")) {
                                        MenuBarFinderService.revealApp(pid: item.pid)
                                    }
                                    Divider()
                                    Button(L("退出 \(item.appName)", "Quit \(item.appName)"), role: .destructive) {
                                        guard MonitorStore.shared.confirmAction(
                                            L("退出 \(item.appName)？", "Quit \(item.appName)?"),
                                            detail: L("未保存的工作可能丢失。", "Unsaved changes may be lost.")
                                        ) else { return }
                                        NSRunningApplication(processIdentifier: item.pid)?.terminate()
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { refreshItems() }
                                    }
                                }
                            }
                        }
                        .background(ZeroScrollbarHelper())
                    }
                }
                .scrollIndicators(.hidden)
                .frame(maxHeight: 330)
            }
            .padding(12)
        }
        .frame(width: 440, height: 500)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(DS.Palette.cardBorder, lineWidth: 0.6)
        )
        .background(
            Group {
                Button("") { moveSelection(-1) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("") { moveSelection(1) }.keyboardShortcut(.downArrow, modifiers: [])
                Button("") {
                    if !query.isEmpty {
                        query = ""
                    } else {
                        onClose()
                    }
                }.keyboardShortcut(.escape, modifiers: [])
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .onAppear {
            prefs.syncHiddenBarFromHost()
            refreshItems()
            selectedIndex = 0
            startAXPollIfNeeded()
            DispatchQueue.main.async { searchFocused = true }
        }
        .onDisappear {
            stopAXPoll()
        }
    }

    private func startAXPollIfNeeded() {
        stopAXPoll()
        guard !axGranted else { return }
        axPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            if MenuBarFinderService.isAccessibilityGranted {
                refreshItems()
                stopAXPoll()
            }
        }
    }

    private func stopAXPoll() {
        axPollTimer?.invalidate()
        axPollTimer = nil
    }

    private func refreshItems() {
        axGranted = MenuBarFinderService.isAccessibilityGranted
        items = MenuBarFinderService.listAllItems()
        if axGranted { stopAXPoll() }
    }

    private func handleDrop(droppedIDs: [String], targetItem: MenuBarItemInfo) -> Bool {
        dropTargetID = nil
        guard canReorder, !isMoving,
              let srcID = droppedIDs.first,
              let srcIdx = items.firstIndex(where: { $0.id == srcID }),
              let dstIdx = items.firstIndex(where: { $0.id == targetItem.id }),
              srcIdx != dstIdx else { return false }
        moveItem(at: srcIdx, toIndex: dstIdx)
        return true
    }

    private func moveItem(at srcIdx: Int, toIndex dstIdx: Int) {
        guard !isMoving, srcIdx != dstIdx,
              srcIdx >= 0, srcIdx < items.count,
              dstIdx >= 0, dstIdx < items.count else { return }
        let moving = items[srcIdx]
        let anchor = items[dstIdx]
        let targetX: CGFloat = (dstIdx < srcIdx)
            ? max(4, anchor.x + 2)
            : (anchor.x + max(12, anchor.width) - 2)
        // Optimistic instant visual reorder in UI while real macOS menu bar smoothly moves
        var next = items
        let elem = next.remove(at: srcIdx)
        next.insert(elem, at: dstIdx)
        items = next
        isMoving = true
        statusBanner = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = MenuBarFinderService.reorderItem(moving, toX: targetX)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                refreshItems()
                isMoving = false
                if !ok {
                    statusBanner = L("移动未生效：请确认辅助功能已授予且目标图标未被系统固定", "Move skipped: verify Accessibility permission")
                }
            }
        }
    }

    private func moveSelection(_ delta: Int) {
        let count = filtered.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    private func activateSelected() {
        guard !filtered.isEmpty else { return }
        let idx = min(max(0, selectedIndex), filtered.count - 1)
        MenuBarFinderService.triggerOrActivate(filtered[idx])
        onClose()
    }
}
