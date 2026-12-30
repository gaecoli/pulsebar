import SwiftUI
import AppKit

// MARK: - Vertical Searchable Menu Bar Item Finder (Notch Overflow Rescue)

struct MenuBarFinderView: View {
    var onClose: () -> Void
    @State private var query: String = ""
    @State private var items: [MenuBarItemInfo] = []

    private var filtered: [MenuBarItemInfo] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return items }
        return items.filter {
            $0.appName.lowercased().contains(q) || $0.windowTitle.lowercased().contains(q)
        }
    }

    var body: some View {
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
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                TextField(L("搜索应用（如 Orca / Docker）…", "Search app (e.g. Orca / Docker)…"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))

                ScrollView(.vertical, showsIndicators: true) {
                    if filtered.isEmpty {
                        Text(L("未找到匹配的菜单栏图标", "No matching menu bar icons"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 20)
                    } else {
                        LazyVStack(spacing: 4) {
                            ForEach(filtered) { item in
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
                                        if item.isBehindNotch {
                                            Text(L("被遮挡", "Hidden"))
                                                .font(.system(size: 8.5, weight: .semibold))
                                                .foregroundStyle(DS.Palette.warning)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(DS.Palette.warning.opacity(0.14), in: Capsule())
                                        }
                                        Text("PID \(item.pid)")
                                            .font(.system(size: 8.5, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(DS.Palette.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(DS.Palette.cardBorder, lineWidth: 0.5))
                                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .frame(maxHeight: 340)
            }
            .padding(12)
        }
        .frame(width: 320, height: 420)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(DS.Palette.cardBorder, lineWidth: 0.6)
        )
        .onAppear {
            items = MenuBarFinderService.listAllItems()
        }
    }
}
