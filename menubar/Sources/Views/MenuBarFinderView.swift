import SwiftUI
import AppKit

// MARK: - Vertical Searchable Menu Bar Item Finder + Hidden Bar Quick Control

struct MenuBarFinderView: View {
    var onClose: () -> Void
    @Bindable var prefs = MenuBarPreferences.shared
    @State private var query: String = ""
    @State private var items: [MenuBarItemInfo] = []
    @State private var selectedIndex: Int = 0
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

    var body: some View {
        let _ = prefs.language
        ZStack {
            VisualEffectBackdrop(material: .popover, blending: .behindWindow)
                .ignoresSafeArea()
            DS.Palette.windowScrim
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "menubar.rectangle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DS.Palette.accent)
                    Text(L("菜单栏图标查找", "Menu Bar Finder"))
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
                        items = MenuBarFinderService.listAllItems()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L("刷新图标列表", "Refresh icons"))
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                // Built-in Hidden Bar quick control strip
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
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                items = MenuBarFinderService.listAllItems()
                            }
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

                TextField(L("搜索应用（如 Orca / Docker）… ↑↓ 选，⏎ 激活", "Search app (Orca / Docker)… ↑↓ select, ⏎ open"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .focused($searchFocused)
                    .onSubmit {
                        activateSelected()
                    }
                    .onChange(of: query) { _, _ in
                        selectedIndex = 0
                    }

                ScrollView(.vertical, showsIndicators: true) {
                    if filtered.isEmpty {
                        Text(L("未找到匹配的菜单栏图标", "No matching menu bar icons"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                    } else {
                        VStack(spacing: 4) {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, item in
                                let isSel = idx == min(selectedIndex, max(0, filtered.count - 1))
                                Button {
                                    MenuBarFinderService.activateApp(pid: item.pid)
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
                                        Spacer()
                                        if item.isHiddenByBar {
                                            Text(L("已收纳", "Collapsed"))
                                                .font(.system(size: 8.5, weight: .semibold))
                                                .foregroundStyle(DS.Palette.accent)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(DS.Palette.accent.opacity(0.14), in: Capsule())
                                        } else if item.isBehindNotch {
                                            Text(L("被遮挡", "Notch"))
                                                .font(.system(size: 8.5, weight: .semibold))
                                                .foregroundStyle(DS.Palette.warning)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(DS.Palette.warning.opacity(0.14), in: Capsule())
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(isSel ? DS.Palette.accent.opacity(0.12) : DS.Palette.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(isSel ? DS.Palette.accent.opacity(0.35) : DS.Palette.cardBorder, lineWidth: 0.6))
                                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(L("激活 \(item.appName)", "Activate \(item.appName)")) {
                                        MenuBarFinderService.activateApp(pid: item.pid)
                                        onClose()
                                    }
                                    Button(L("在 Finder 中显示", "Reveal in Finder")) {
                                        MenuBarFinderService.revealApp(pid: item.pid)
                                    }
                                    Divider()
                                    Button(L("退出 \(item.appName)", "Quit \(item.appName)"), role: .destructive) {
                                        NSRunningApplication(processIdentifier: item.pid)?.terminate()
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                            items = MenuBarFinderService.listAllItems()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 310)
            }
            .padding(12)
        }
        .frame(width: 336, height: 440)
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
            items = MenuBarFinderService.listAllItems()
            selectedIndex = 0
            DispatchQueue.main.async { searchFocused = true }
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
        MenuBarFinderService.activateApp(pid: filtered[idx].pid)
        onClose()
    }
}
