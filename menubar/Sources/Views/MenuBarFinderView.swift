import SwiftUI
import AppKit

// MARK: - Searchable Menu Bar Item Finder & Reorder Manager (macOS 14–27 Compatible)

struct MenuBarFinderView: View {
    var onClose: () -> Void
    @Bindable var prefs = MenuBarPreferences.shared
    @State private var query: String = ""
    @State private var items: [MenuBarItemInfo] = []
    @State private var selectedIndex: Int = 0
    @State private var axGranted: Bool = MenuBarFinderService.isAccessibilityGranted
    @State private var isMoving: Bool = false
    @State private var draggingItemID: String? = nil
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

            VStack(alignment: .leading, spacing: 8) {
                // Header
                HStack(spacing: 6) {
                    Image(systemName: "menubar.rectangle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                    Text(L("菜单栏图标管理", "Menu Bar Manager"))
                        .font(DS.Typography.sectionTitle)
                    if hiddenCount > 0 {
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

                // Controls strip: macOS 26+ native Menu Bar settings + Accessibility exact reorder; macOS 14–15 Hidden Bar
                if MenuBarFinderService.isTahoeOrLater {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: axGranted ? "arrow.left.arrow.right.circle.fill" : "hand.raised.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(axGranted ? DS.Palette.success : DS.Palette.accent)
                            Text(axGranted
                                 ? L("已按菜单栏从左→右排序 · 支持拖拽或点箭头调序", "Live left→right order · Drag rows or click arrows")
                                 : L("「辅助功能」未生效：若已开启请先关再开 PulseBar 并点「重启生效」", "Accessibility inactive: toggle PulseBar OFF→ON in Settings and Relaunch"))
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            if !axGranted {
                                Button {
                                    MenuBarFinderService.openAccessibilitySettings()
                                } label: {
                                    Text(L("去授权", "Grant"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(DS.Palette.accent, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    MonitorStore.shared.relaunchForPermissions()
                                } label: {
                                    Text(L("重启生效", "Relaunch"))
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 7.5)
                                        .padding(.vertical, 3)
                                        .background(DS.Palette.surfaceSubtle, in: Capsule())
                                        .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                            } else {
                                Button {
                                    MenuBarFinderService.openSystemMenuBarSettings()
                                } label: {
                                    Text(L("系统菜单栏", "System"))
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .padding(.horizontal, 7.5)
                                        .padding(.vertical, 3)
                                        .background(DS.Palette.surfaceSubtle, in: Capsule())
                                        .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                                .help(L("打开 macOS 系统设置 → 菜单栏，直接控制允许显示的图标", "Open System Settings → Menu Bar to hide/show icons natively"))
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: prefs.hiddenBarEnabled ? (prefs.hiddenBarCollapsed ? "eye.slash" : "eye") : "menubar.arrow.up.rectangle")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(prefs.hiddenBarEnabled ? DS.Palette.accent : .secondary)
                        if prefs.hiddenBarEnabled {
                            Text(prefs.hiddenBarCollapsed ? L("菜单栏已收纳", "Hidden Bar Collapsed") : L("菜单栏已展开", "Hidden Bar Expanded"))
                                .font(.system(size: 10, weight: .medium))
                            Spacer(minLength: 4)
                            Button {
                                prefs.toggleHiddenBar()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { refreshItems() }
                            } label: {
                                Text(prefs.hiddenBarCollapsed ? L("展开", "Expand") : L("收起", "Collapse"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(DS.Palette.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(L("菜单栏收纳 (Hidden Bar)", "Menu Bar Collapse (Hidden Bar)"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Button {
                                prefs.hiddenBarEnabled = true
                            } label: {
                                Text(L("开启", "Enable"))
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(DS.Palette.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(DS.Palette.accent.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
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
                                HStack(spacing: 8) {
                                    Button {
                                        MenuBarFinderService.triggerOrActivate(item)
                                        onClose()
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
                                                Text(item.appName)
                                                    .font(.system(size: 11, weight: .medium))
                                                    .lineLimit(1)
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

                                    // Drag handle + Full reorder controls (leftmost / left / right / rightmost)
                                    if canReorder, let realIdx = items.firstIndex(where: { $0.id == item.id }) {
                                        let canLeft = realIdx > 0 && !isMoving
                                        let canRight = realIdx < items.count - 1 && !isMoving
                                        HStack(spacing: 2.5) {
                                            Button {
                                                moveItem(at: realIdx, toIndex: 0)
                                            } label: {
                                                Image(systemName: "arrow.left.to.line")
                                                    .font(.system(size: 8.8, weight: .semibold))
                                                    .foregroundStyle(canLeft ? Color.secondary : Color.secondary.opacity(0.28))
                                                    .frame(width: 19, height: 19)
                                                    .background(DS.Palette.surfaceSubtle, in: Circle())
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(!canLeft)
                                            .help(L("移到菜单栏最左侧", "Move to leftmost"))

                                            Button {
                                                moveItem(at: realIdx, toIndex: realIdx - 1)
                                            } label: {
                                                Image(systemName: "chevron.left")
                                                    .font(.system(size: 8.8, weight: .bold))
                                                    .foregroundStyle(canLeft ? Color.primary : Color.secondary.opacity(0.28))
                                                    .frame(width: 19, height: 19)
                                                    .background(DS.Palette.surfaceSubtle, in: Circle())
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(!canLeft)
                                            .help(L("左移一位", "Move left"))

                                            Button {
                                                moveItem(at: realIdx, toIndex: realIdx + 1)
                                            } label: {
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 8.8, weight: .bold))
                                                    .foregroundStyle(canRight ? Color.primary : Color.secondary.opacity(0.28))
                                                    .frame(width: 19, height: 19)
                                                    .background(DS.Palette.surfaceSubtle, in: Circle())
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(!canRight)
                                            .help(L("右移一位", "Move right"))

                                            Button {
                                                moveItem(at: realIdx, toIndex: items.count - 1)
                                            } label: {
                                                Image(systemName: "arrow.right.to.line")
                                                    .font(.system(size: 8.8, weight: .semibold))
                                                    .foregroundStyle(canRight ? Color.secondary : Color.secondary.opacity(0.28))
                                                    .frame(width: 19, height: 19)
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
                                    (draggingItemID == item.id ? DS.Palette.accent.opacity(0.18) : (isSel ? DS.Palette.accent.opacity(0.12) : DS.Palette.cardFill)),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(isSel ? DS.Palette.accent.opacity(0.35) : DS.Palette.cardBorder, lineWidth: 0.6))
                                .draggable(item.id) {
                                    Text(item.appName)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(DS.Palette.cardFill, in: Capsule())
                                }
                                .dropDestination(for: String.self) { droppedIDs, _ in
                                    guard canReorder, !isMoving,
                                          let srcID = droppedIDs.first,
                                          let srcIdx = items.firstIndex(where: { $0.id == srcID }),
                                          let dstIdx = items.firstIndex(where: { $0.id == item.id }),
                                          srcIdx != dstIdx else { return false }
                                    moveItem(at: srcIdx, toIndex: dstIdx)
                                    return true
                                } isTargeted: { targeted in
                                    draggingItemID = targeted ? item.id : (draggingItemID == item.id ? nil : draggingItemID)
                                }
                                .contextMenu {
                                    Button(L("打开 / 激活 \(item.appName)", "Open / Activate \(item.appName)")) {
                                        MenuBarFinderService.triggerOrActivate(item)
                                        onClose()
                                    }
                                    if canReorder, let realIdx = items.firstIndex(where: { $0.id == item.id }) {
                                        if realIdx > 0 {
                                            Button(L("左移一位", "Move Left")) {
                                                moveItem(at: realIdx, toIndex: realIdx - 1)
                                            }
                                            Button(L("移到菜单栏最左侧", "Move to Leftmost")) {
                                                moveItem(at: realIdx, toIndex: 0)
                                            }
                                        }
                                        if realIdx < items.count - 1 {
                                            Button(L("右移一位", "Move Right")) {
                                                moveItem(at: realIdx, toIndex: realIdx + 1)
                                            }
                                            Button(L("移到菜单栏最右侧", "Move to Rightmost")) {
                                                moveItem(at: realIdx, toIndex: items.count - 1)
                                            }
                                        }
                                    }
                                    Button(L("在 Finder 中显示", "Reveal in Finder")) {
                                        MenuBarFinderService.revealApp(pid: item.pid)
                                    }
                                    Divider()
                                    Button(L("退出 \(item.appName)", "Quit \(item.appName)"), role: .destructive) {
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
                .frame(maxHeight: 320)
            }
            .padding(12)
        }
        .frame(width: 368, height: 460)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(DS.Palette.cardBorder, lineWidth: 0.6)
        )
        .background(
            Group {
                Button("") { moveSelection(-1) }.keyboardShortcut(.upArrow, modifiers: [])
                Button("") { moveSelection(1) }.keyboardShortcut(.downArrow, modifiers: [])
                Button("") { onClose() }.keyboardShortcut(.escape, modifiers: [])
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .onAppear {
            prefs.syncHiddenBarFromHost()
            refreshItems()
            selectedIndex = 0
            DispatchQueue.main.async { searchFocused = true }
        }
    }

    private func refreshItems() {
        axGranted = MenuBarFinderService.isAccessibilityGranted
        items = MenuBarFinderService.listAllItems()
    }

    private func moveItem(at srcIdx: Int, toIndex dstIdx: Int) {
        guard !isMoving, srcIdx != dstIdx,
              srcIdx >= 0, srcIdx < items.count,
              dstIdx >= 0, dstIdx < items.count else { return }
        let moving = items[srcIdx]
        let anchor = items[dstIdx]
        // Drop just inside the left edge of anchor when moving left, or right edge when moving right (never lands on Control Center)
        let targetX: CGFloat = (dstIdx < srcIdx)
            ? max(4, anchor.x + 2)
            : (anchor.x + max(12, anchor.width) - 2)
        isMoving = true
        DispatchQueue.global(qos: .userInitiated).async {
            _ = MenuBarFinderService.reorderItem(moving, toX: targetX)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                refreshItems()
                isMoving = false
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
