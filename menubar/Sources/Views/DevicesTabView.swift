import SwiftUI

extension PopoverView {
    // MARK: - Tab 6: 设备控制（显示器 / 音频 / 蓝牙与散热）

    var devicesTab: some View {
        VStack(spacing: DS.Spacing.md) {
            // 1. Displays & Brightness (External DDC/CI + Built-in DisplayServices + Software fallback)
            LiquidGlassCard {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        HStack(spacing: 7) {
                            CardIconBadge(systemName: hw.hasExternalDisplay ? "display.2" : "sun.max.fill", tint: DS.Palette.warning)
                            Text(L("显示器", "Displays"))
                                .font(DS.Typography.sectionTitle)
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        Button {
                            hw.refreshOnOpen(forceCapabilities: true)
                            store.showToast(L("正在重新检测硬件…", "Rescanning hardware…"))
                        } label: {
                            Label(L("重检", "Rescan"), systemImage: "arrow.clockwise")
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    if hw.displays.isEmpty && !hw.hasLoadedOnce {
                        compactLoadingRow(L("正在检测显示器与 DDC/CI 能力…", "Detecting displays & DDC/CI…"))
                    } else if hw.displays.isEmpty {
                        Text(L("未检测到可控显示器", "No controllable displays detected"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(hw.displays) { disp in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Image(systemName: disp.isBuiltIn ? "laptopcomputer" : "display")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(disp.isBuiltIn ? Color.secondary : DS.Palette.accent)
                                    Text(disp.name)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .lineLimit(1)
                                    if let port = disp.portLabel, !port.isEmpty {
                                        HStack(spacing: 3) {
                                            Image(systemName: "cable.connector")
                                                .font(.system(size: 8, weight: .semibold))
                                            Text(port)
                                                .font(.system(size: 8.8, weight: .semibold, design: .monospaced))
                                        }
                                        .foregroundStyle(DS.Palette.accent)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(DS.Palette.accent.opacity(0.11), in: Capsule())
                                        .overlay(Capsule().strokeBorder(DS.Palette.accent.opacity(0.22), lineWidth: 0.5))
                                    }
                                    Text(disp.mode.rawValue)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(disp.mode == .ddcHardware ? DS.Palette.success : Color.secondary)
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 1.5)
                                        .background(DS.Palette.surfaceSubtle, in: Capsule())
                                    if let ms = disp.modeSummary {
                                        Text(ms)
                                            .font(.system(size: 8.8, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button {
                                        onClose?()
                                        hw.startDeadPixelTest(displayID: disp.id)
                                    } label: {
                                        Label(L("坏点", "Pixels"), systemImage: "checkerboard.rectangle")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.primary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.primary.opacity(0.08), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .help(L("在「\(disp.name)」全屏启动坏点与均匀度检测（左键/空格切换，ESC/右键退出）", "Run dead-pixel test on \(disp.name) (Click/Space next, ESC/Right-click exit)"))
                                    Text("\(Int(round(disp.brightness * 100)))%")
                                        .font(.system(size: 11, weight: .bold))
                                        .monospacedDigit()
                                        .frame(width: 34, alignment: .trailing)
                                }
                                Slider(
                                    value: Binding(
                                        get: { disp.brightness },
                                        set: { hw.setBrightness(displayID: disp.id, value: $0) }
                                    ),
                                    in: 0.05...1.0
                                )
                                .controlSize(.small)

                                // Dynamically discovered DDC/CI Input Sources (VCP 0x60) — never hardcoded!
                                if !disp.inputSources.isEmpty {
                                    HStack(spacing: 4) {
                                        Text(L("信号源", "Input"))
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 34, alignment: .leading)
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 4) {
                                                ForEach(disp.inputSources) { src in
                                                    let active = disp.currentInput == src.code
                                                    Button {
                                                        hw.setInputSource(displayID: disp.id, code: src.code)
                                                        store.showToast(L("已切换 \(disp.name) 至 \(src.label)", "Switched \(disp.name) to \(src.label)"))
                                                    } label: {
                                                        Text(src.label)
                                                            .font(.system(size: 9.5, weight: active ? .bold : .medium))
                                                            .foregroundStyle(active ? Color.white : Color.primary)
                                                            .padding(.horizontal, 7)
                                                            .padding(.vertical, 2.5)
                                                            .background(active ? DS.Palette.accent : DS.Palette.surfaceSubtle, in: Capsule())
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                    }
                                    .padding(.top, 2)
                                }

                                // Dynamically discovered DDC/CI Display Modes (VCP 0xDC / 0x14) — never hardcoded!
                                if !disp.displayModes.isEmpty {
                                    HStack(spacing: 4) {
                                        Text(L("模式", "Preset"))
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 34, alignment: .leading)
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 4) {
                                                ForEach(disp.displayModes) { m in
                                                    let active = disp.currentDisplayMode == m.code
                                                    Button {
                                                        hw.setDisplayMode(displayID: disp.id, vcp: disp.displayModeVCP, code: m.code)
                                                        store.showToast(L("\(disp.name) 已切至 \(m.label)模式", "Switched \(disp.name) to \(m.label)"))
                                                    } label: {
                                                        Text(m.label)
                                                            .font(.system(size: 9.5, weight: active ? .bold : .medium))
                                                            .foregroundStyle(active ? Color.white : Color.primary)
                                                            .padding(.horizontal, 7)
                                                            .padding(.vertical, 2.5)
                                                            .background(active ? DS.Palette.indigo : Color.primary.opacity(0.08), in: Capsule())
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                    }
                                    .padding(.top, 1)
                                }
                            }
                            .padding(.vertical, 2)
                        }

                        let curBri = hw.displays.first?.brightness ?? 0.5
                        HStack(spacing: 5) {
                            ForEach([(L("深夜", "Night"), 0.15), (L("微光", "Dim"), 0.35), (L("舒适", "Cozy"), 0.55), (L("办公", "Work"), 0.75), (L("全亮", "Max"), 1.0)], id: \.0) { label, val in
                                let isActive = abs(curBri - val) <= 0.06
                                Button {
                                    hw.syncAllDisplays(to: val)
                                } label: {
                                    VStack(spacing: 1) {
                                        Text("\(Int(round(val * 100)))%")
                                            .font(.system(size: 10.5, weight: .bold))
                                            .monospacedDigit()
                                        Text(label)
                                            .font(.system(size: 9.5, weight: .medium))
                                            .foregroundStyle(isActive ? DS.Palette.accent : Color.secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isActive ? DS.Palette.accent.opacity(0.15) : DS.Palette.surfaceSubtle)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(isActive ? DS.Palette.accent.opacity(0.42) : Color.clear, lineWidth: 0.8)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
            }

            // 2. Audio Output Switcher (CoreAudio, one-click switch)
            LiquidGlassCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        HStack(spacing: 7) {
                            CardIconBadge(systemName: "speaker.wave.2.fill", tint: DS.Palette.accent)
                            Text(L("音频", "Audio"))
                                .font(DS.Typography.sectionTitle)
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        Text(L("\(hw.audioOutputs.count) 个", "\(hw.audioOutputs.count)"))
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    if hw.audioOutputs.isEmpty && !hw.hasLoadedOnce {
                        compactLoadingRow(L("正在检测音频输出与输入设备…", "Detecting audio devices…"))
                    } else if hw.audioOutputs.isEmpty {
                        Text(L("未检测到音频输出设备", "No audio output devices"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 5) {
                            ForEach(hw.audioOutputs) { dev in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 7) {
                                        Button {
                                            hw.setDefaultAudioOutput(dev.id)
                                            store.showToast(L("音频已切至 \(dev.name)", "Switched audio to \(dev.name)"))
                                        } label: {
                                            HStack(spacing: 7) {
                                                Image(systemName: dev.isDefault ? "checkmark.circle.fill" : "circle")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(dev.isDefault ? DS.Palette.accent : Color.secondary)
                                                Text(dev.name)
                                                    .font(.system(size: 11, weight: dev.isDefault ? .semibold : .regular))
                                                    .lineLimit(1)
                                                Spacer(minLength: 4)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        if dev.canControlVolume {
                                            Button {
                                                hw.setAudioOutputMute(dev.id, muted: !dev.isMuted)
                                            } label: {
                                                Image(systemName: dev.isMuted || dev.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                                    .font(.system(size: 10, weight: .medium))
                                                    .foregroundStyle(dev.isMuted ? DS.Palette.warning : Color.secondary)
                                                    .frame(width: 18, height: 18)
                                                    .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .help(dev.isMuted ? L("取消静音", "Unmute") : L("静音", "Mute"))

                                            Text(dev.isMuted ? L("静音", "Muted") : "\(Int(round(dev.volume * 100)))%")
                                                .font(.system(size: 10, weight: .semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(dev.isMuted ? DS.Palette.warning : Color.primary)
                                                .frame(width: 32, alignment: .trailing)
                                        } else {
                                            Text(L("固定", "Fixed"))
                                                .font(.system(size: 9, weight: .medium))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }

                                    if dev.canControlVolume {
                                        Slider(
                                            value: Binding(
                                                get: { dev.isMuted ? 0 : dev.volume },
                                                set: { hw.setAudioOutputVolume(dev.id, volume: $0) }
                                            ),
                                            in: 0.0...1.0
                                        )
                                        .controlSize(.mini)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(dev.isDefault ? DS.Palette.accent.opacity(0.13) : DS.Palette.surfaceSubtle)
                                )
                            }
                        }

                        if !hw.audioInputs.isEmpty {
                            Divider().opacity(0.2).padding(.top, 2)
                            HStack(spacing: 6) {
                                Image(systemName: "mic.badge.xmark")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(hw.lockedInputName != nil ? DS.Palette.success : Color.secondary)
                                Text(L("锁定输入麦", "Lock Input Mic"))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .help(L("防止蓝牙耳机切至低音质通话模式", "Prevent Bluetooth headphones from dropping to low-quality call mode"))
                                Spacer()
                                Menu {
                                    Button(L("系统默认", "System Default")) {
                                        hw.setLockedAudioInput(nil)
                                        store.showToast(L("已恢复默认麦克风", "Restored default microphone"))
                                    }
                                    Divider()
                                    ForEach(hw.audioInputs) { inp in
                                        Button {
                                            hw.setLockedAudioInput(inp)
                                            store.showToast(L("已锁定输入麦：\(inp.name)", "Locked mic: \(inp.name)"))
                                        } label: {
                                            if hw.lockedInputName == inp.name {
                                                Label(inp.name, systemImage: "checkmark")
                                            } else {
                                                Text(inp.name)
                                            }
                                        }
                                    }
                                } label: {
                                    Text(hw.lockedInputName ?? L("默认", "Default"))
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(hw.lockedInputName != nil ? DS.Palette.success : Color.primary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2.5)
                                        .background(DS.Palette.surfaceSubtle, in: Capsule())
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                        }
                    }
                }
            }

            // 3. Bluetooth Connected Devices & Batteries
            LiquidGlassCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        HStack(spacing: 7) {
                            CardIconBadge(systemName: "dot.radiowaves.right", tint: DS.Palette.success)
                            Text(L("蓝牙", "Bluetooth"))
                                .font(DS.Typography.sectionTitle)
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        let (tLbl, tCol): (String, Color) = {
                            if let tC = store.hostSoCTempC {
                                let col: Color = tC >= 82 ? DS.Palette.danger : (tC >= 62 ? DS.Palette.warning : DS.Palette.success)
                                return (String(format: "%.1f°C", tC), col)
                            }
                            switch hw.thermalState {
                            case .fair: return (L("温热", "Fair"), DS.Palette.warning)
                            case .serious: return (L("偏热", "Warm"), DS.Palette.warning)
                            case .critical: return (L("过热", "Hot"), DS.Palette.danger)
                            default: return (L("正常", "Normal"), DS.Palette.success)
                            }
                        }()
                        Label(tLbl, systemImage: "thermometer.medium")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(tCol)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(tCol.opacity(0.14), in: Capsule())
                    }

                    if hw.btBatteries.isEmpty {
                        Text(L("未连接设备", "No connected devices"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(hw.btBatteries) { bt in
                                let iconName: String = {
                                    switch bt.kind {
                                    case "keyboard": return "keyboard.fill"
                                    case "mouse": return "computermouse.fill"
                                    case "trackpad": return "rectangle.and.hand.point.up.left.filled"
                                    case "headphones": return "airpodspro"
                                    case "gamepad": return "gamecontroller.fill"
                                    case "speaker": return "hifispeaker.fill"
                                    default: return "wave.3.right.circle.fill"
                                    }
                                }()
                                let pctColor: Color = {
                                    guard let p = bt.percent else { return DS.Palette.success }
                                    if p <= 10 { return DS.Palette.quotaCritical }
                                    if p <= 20 { return DS.Palette.quotaLow }
                                    return DS.Palette.success
                                }()
                                HStack(spacing: 8) {
                                    Image(systemName: iconName)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 4) {
                                            Text(bt.name)
                                                .font(.system(size: 11, weight: .medium))
                                                .lineLimit(1)
                                            if bt.isCharging {
                                                Image(systemName: "bolt.fill")
                                                    .font(.system(size: 8.5))
                                                    .foregroundStyle(DS.Palette.success)
                                            }
                                        }
                                        if let detail = bt.detail {
                                            Text(detail)
                                                .font(.system(size: 9.5))
                                                .monospacedDigit()
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if let pct = bt.percent {
                                        HStack(spacing: 5) {
                                            MiniBatteryGlyph(percent: pct, fillColor: pctColor, isCharging: bt.isCharging)
                                            Text("\(pct)%")
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(pct <= 20 ? pctColor : .primary)
                                                .frame(minWidth: 32, alignment: .trailing)
                                        }
                                    } else {
                                        HStack(spacing: 4) {
                                            Circle().fill(DS.Palette.success).frame(width: 5, height: 5)
                                            Text(L("已连接", "Connected"))
                                                .font(.system(size: 9.5, weight: .medium))
                                                .foregroundStyle(.secondary)
                                        }
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(DS.Palette.surfaceSubtle, in: Capsule())
                                        .overlay(Capsule().strokeBorder(DS.Palette.hairline, lineWidth: 0.5))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// Crisp macOS Control-Center style proportional mini battery glyph
private struct MiniBatteryGlyph: View {
    let percent: Int
    let fillColor: Color
    var isCharging: Bool = false

    var body: some View {
        let frac = min(max(Double(percent) / 100.0, 0), 1)
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.28), lineWidth: 1)
                RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                    .fill(fillColor)
                    .frame(width: max(2, 18 * CGFloat(frac)), height: 7.5)
                    .padding(.horizontal, 1.8)
            }
            .frame(width: 21.6, height: 11)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color.primary.opacity(0.30))
                .frame(width: 1.8, height: 4.5)
        }
        .accessibilityHidden(true)
    }
}
