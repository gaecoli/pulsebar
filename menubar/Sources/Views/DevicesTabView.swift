import SwiftUI

extension PopoverView {
    // MARK: - Tab 3: 设备（显示器 / 音频 / 蓝牙 / 多机协同）

    var devicesTab: some View {
        VStack(spacing: DS.Spacing.lg) {
            // 0. Multi-Mac LAN Federation & Bi-Directional Soft-KVM (Off by default -> 0 sockets / 0 CPU)
            federationCard

            // 1. Displays & Brightness (External DDC/CI + Built-in DisplayServices + Software fallback)
            LiquidGlassCard {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        HStack(spacing: 5) {
                            Image(systemName: hw.hasExternalDisplay ? "display.2" : "sun.max.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.orange)
                            Text("显示器")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        Button {
                            hw.refreshOnOpen(forceCapabilities: true)
                            store.showToast("硬件已重检")
                        } label: {
                            Label("重检", systemImage: "arrow.clockwise")
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    if hw.displays.isEmpty {
                        Text("未检测到可控显示器")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(hw.displays) { disp in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Image(systemName: disp.isBuiltIn ? "laptopcomputer" : "display")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(disp.isBuiltIn ? Color.secondary : Color.blue)
                                    Text(disp.name)
                                        .font(.system(size: 11, weight: .semibold))
                                        .lineLimit(1)
                                    Text(disp.mode.rawValue)
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(disp.mode == .ddcHardware ? Color.green : Color.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                    Spacer()
                                    Button {
                                        onClose?()
                                        hw.startDeadPixelTest(displayID: disp.id)
                                    } label: {
                                        Label("坏点", systemImage: "checkerboard.rectangle")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.primary)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.primary.opacity(0.08), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .help("在「\(disp.name)」全屏启动坏点与均匀度检测（左键/空格切换，ESC/右键退出）")
                                    Text("\(Int(round(disp.brightness * 100)))%")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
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
                                .help("支持滚轮微调亮度")
                                .modifier(ScrollBrightnessModifier { delta in
                                    let step = max(-0.08, min(0.08, delta * 0.01))
                                    if abs(step) > 0.001 {
                                        hw.setBrightness(displayID: disp.id, value: disp.brightness + step)
                                    }
                                })

                                // Dynamically discovered DDC/CI Input Sources (VCP 0x60) — never hardcoded!
                                if !disp.inputSources.isEmpty {
                                    HStack(spacing: 4) {
                                        Text("信号源")
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 34, alignment: .leading)
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 4) {
                                                ForEach(disp.inputSources) { src in
                                                    let active = disp.currentInput == src.code
                                                    Button {
                                                        hw.setInputSource(displayID: disp.id, code: src.code)
                                                        store.showToast("已切换 \(disp.name) 至 \(src.label)")
                                                    } label: {
                                                        Text(src.label)
                                                            .font(.system(size: 9.5, weight: active ? .bold : .medium))
                                                            .foregroundStyle(active ? Color.white : Color.primary)
                                                            .padding(.horizontal, 7)
                                                            .padding(.vertical, 2.5)
                                                            .background(active ? Color.blue : Color.primary.opacity(0.08), in: Capsule())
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
                                        Text("模式")
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 34, alignment: .leading)
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 4) {
                                                ForEach(disp.displayModes) { m in
                                                    let active = disp.currentDisplayMode == m.code
                                                    Button {
                                                        hw.setDisplayMode(displayID: disp.id, vcp: disp.displayModeVCP, code: m.code)
                                                        store.showToast("\(disp.name) 已切至 \(m.label)模式")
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
                            ForEach([("深夜", 0.15), ("微光", 0.35), ("舒适", 0.55), ("办公", 0.75), ("全亮", 1.0)], id: \.0) { label, val in
                                let isActive = abs(curBri - val) <= 0.06
                                Button {
                                    hw.syncAllDisplays(to: val)
                                } label: {
                                    VStack(spacing: 1) {
                                        Text("\(Int(round(val * 100)))%")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                        Text(label)
                                            .font(.system(size: 8.5, weight: .medium))
                                            .foregroundStyle(isActive ? Color.blue : Color.secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isActive ? Color.blue.opacity(0.16) : Color.primary.opacity(0.07))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(isActive ? Color.blue.opacity(0.45) : Color.clear, lineWidth: 0.8)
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
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        HStack(spacing: 5) {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.blue)
                            Text("音频")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        Text("\(hw.audioOutputs.count) 个")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    if hw.audioOutputs.isEmpty {
                        Text("未检测到音频输出设备")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 5) {
                            ForEach(hw.audioOutputs) { dev in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 7) {
                                        Button {
                                            hw.setDefaultAudioOutput(dev.id)
                                            store.showToast("音频已切至 \(dev.name)")
                                        } label: {
                                            HStack(spacing: 7) {
                                                Image(systemName: dev.isDefault ? "checkmark.circle.fill" : "circle")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(dev.isDefault ? Color.blue : Color.secondary)
                                                Text(dev.name)
                                                    .font(.system(size: 11, weight: dev.isDefault ? .semibold : .regular))
                                                    .lineLimit(1)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        Spacer()

                                        if dev.canControlVolume {
                                            Button {
                                                hw.setAudioOutputMute(dev.id, muted: !dev.isMuted)
                                            } label: {
                                                Image(systemName: dev.isMuted || dev.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                                    .font(.system(size: 10, weight: .medium))
                                                    .foregroundStyle(dev.isMuted ? Color.orange : Color.secondary)
                                                    .frame(width: 18, height: 18)
                                                    .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .help(dev.isMuted ? "取消静音" : "静音")

                                            Text(dev.isMuted ? "静音" : "\(Int(round(dev.volume * 100)))%")
                                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(dev.isMuted ? Color.orange : Color.primary)
                                                .frame(width: 32, alignment: .trailing)
                                        } else {
                                            Text("固定")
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
                                        .help("支持滚轮微调音量")
                                        .modifier(ScrollBrightnessModifier { delta in
                                            let step = max(-0.08, min(0.08, delta * 0.01))
                                            if abs(step) > 0.001 {
                                                hw.setAudioOutputVolume(dev.id, volume: dev.volume + step)
                                            }
                                        })
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(dev.isDefault ? Color.blue.opacity(0.14) : Color.primary.opacity(0.05))
                                )
                            }
                        }

                        if !hw.audioInputs.isEmpty {
                            Divider().opacity(0.2).padding(.top, 2)
                            HStack(spacing: 6) {
                                Image(systemName: "mic.badge.xmark")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(hw.lockedInputName != nil ? DS.Palette.success : Color.secondary)
                                Text("锁定输入麦")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .help("防止蓝牙耳机切至低音质通话模式")
                                Spacer()
                                Menu {
                                    Button("系统默认") {
                                        hw.setLockedAudioInput(nil)
                                        store.showToast("已恢复默认麦克风")
                                    }
                                    Divider()
                                    ForEach(hw.audioInputs) { inp in
                                        Button {
                                            hw.setLockedAudioInput(inp)
                                            store.showToast("已锁定输入麦：\(inp.name)")
                                        } label: {
                                            if hw.lockedInputName == inp.name {
                                                Label(inp.name, systemImage: "checkmark")
                                            } else {
                                                Text(inp.name)
                                            }
                                        }
                                    }
                                } label: {
                                    Text(hw.lockedInputName ?? "默认")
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
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        HStack(spacing: 5) {
                            Image(systemName: "dot.radiowaves.right")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.green)
                            Text("蓝牙")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        let (tLbl, tCol): (String, Color) = {
                            if let tC = store.hostSoCTempC {
                                let col: Color = tC >= 82 ? .red : (tC >= 62 ? .orange : .green)
                                return (String(format: "%.1f°C", tC), col)
                            }
                            switch hw.thermalState {
                            case .fair: return ("温热", .orange)
                            case .serious: return ("偏热", .orange)
                            case .critical: return ("过热", .red)
                            default: return ("正常", .green)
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
                        Text("未连接设备")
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
                                    guard let p = bt.percent else { return .green }
                                    if p <= 10 { return .red }
                                    if p <= 20 { return .orange }
                                    return .green
                                }()
                                HStack(spacing: 8) {
                                    Image(systemName: iconName)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(pctColor)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 4) {
                                            Text(bt.name)
                                                .font(.system(size: 11, weight: .medium))
                                                .lineLimit(1)
                                            if bt.isCharging {
                                                Image(systemName: "bolt.fill")
                                                    .font(.system(size: 8.5))
                                                    .foregroundStyle(DS.Palette.warning)
                                            }
                                        }
                                        if let detail = bt.detail {
                                            Text(detail)
                                                .font(.system(size: 9, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if let pct = bt.percent {
                                        ProgressView(value: Double(pct), total: 100)
                                            .tint(pctColor)
                                            .frame(width: 68)
                                        Text("\(pct)%")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundStyle(pct <= 20 ? pctColor : .primary)
                                            .frame(width: 34, alignment: .trailing)
                                    } else {
                                        Text("已连接")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.14), in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var federationCard: some View {
        LiquidGlassCard {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "macbook.and.macmini")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(fed.isEnabled ? DS.Palette.accent : Color.secondary)
                    Text("多机协同")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .help("局域网加密发现与显示器双向切屏（关闭时零端口零能耗）")
                    Spacer()
                    if fed.isEnabled {
                        Button {
                            fed.generatePairingCode()
                        } label: {
                            Text(fed.activePairingCode != nil ? "配对码 \(fed.activePairingCode!)" : "配对码")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(fed.activePairingCode != nil ? Color.white : DS.Palette.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(fed.activePairingCode != nil ? DS.Palette.accent : DS.Palette.accent.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text("局域网切屏")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                    Toggle("", isOn: $fed.isEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                }

                if fed.isEnabled {
                    // Paired peers with live on-demand stats + Bi-Directional Soft-KVM controls
                    if !fed.pairedPeers.isEmpty {
                        VStack(spacing: 5) {
                            ForEach(fed.pairedPeers) { peer in
                                let st = fed.peerStatuses[peer.id]
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(st != nil ? DS.Palette.success : Color.secondary)
                                            .frame(width: 6, height: 6)
                                        Text(st?.deviceName ?? peer.name)
                                            .font(.system(size: 11, weight: .semibold))
                                        Spacer()
                                        if let s = st {
                                            Text(String(format: "C %.0f%% · M %.0f%% · %.0fG", s.cpuPct, s.memPct, s.diskFreeGB))
                                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Text("离线 / 等待连接")
                                                .font(.system(size: 9))
                                                .foregroundStyle(.secondary)
                                        }
                                        Button {
                                            fed.removePairedPeer(peer.id)
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 8.5, weight: .bold))
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("取消配对")
                                    }

                                    HStack(spacing: 5) {
                                        Button {
                                            fed.openScreenSharing(peer: peer)
                                        } label: {
                                            Label("共享", systemImage: "rectangle.on.rectangle")
                                                .font(.system(size: 9.5, weight: .medium))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(DS.Palette.surfaceSubtle, in: Capsule())
                                        }
                                        .buttonStyle(.plain)

                                        if let s = st, !s.displayInputs.isEmpty {
                                            Menu {
                                                ForEach(s.displayInputs) { inp in
                                                    Button("切至 \(inp.label)") {
                                                        fed.requestPeerSwitchDisplayInput(peer: peer, inputCode: inp.code) { ok in
                                                            store.showToast(ok ? "已切至 \(inp.label)" : "切屏失败")
                                                        }
                                                    }
                                                }
                                            } label: {
                                                Label("切屏", systemImage: "arrow.left.arrow.right.circle.fill")
                                                    .font(.system(size: 9.5, weight: .semibold))
                                                    .foregroundStyle(DS.Palette.accent)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 3)
                                                    .background(DS.Palette.accent.opacity(0.14), in: Capsule())
                                            }
                                            .menuStyle(.borderlessButton)
                                            .fixedSize()
                                        }

                                        if let s = st {
                                            Button {
                                                fed.requestPeerToggleKeepAwake(peer: peer, enable: !s.keepAwake) { ok in
                                                    store.showToast(ok ? (s.keepAwake ? "已关对方常亮" : "已开对方常亮") : "操作失败")
                                                }
                                            } label: {
                                                Label(s.keepAwake ? "常亮中" : "常亮", systemImage: "cup.and.saucer.fill")
                                                    .font(.system(size: 9.5, weight: .medium))
                                                    .foregroundStyle(s.keepAwake ? DS.Palette.warning : Color.primary)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 3)
                                                    .background(DS.Palette.surfaceSubtle, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        Spacer()
                                    }
                                }
                                .padding(7)
                                .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                        }
                    }

                    // Unpaired Bonjour discovered peers on LAN
                    let unpaired = fed.discovered.filter { d in !fed.pairedPeers.contains(where: { $0.name == d.name }) }
                    if !unpaired.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("局域网发现的 Mac")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
                            ForEach(unpaired) { dp in
                                HStack(spacing: 6) {
                                    Image(systemName: "desktopcomputer")
                                        .font(.system(size: 10))
                                        .foregroundStyle(DS.Palette.accent)
                                    Text(dp.name)
                                        .font(.system(size: 10.5, weight: .medium))
                                    Spacer()
                                    if pairingTargetID == dp.id {
                                        TextField("6位配对码", text: $pairCodeInput)
                                            .textFieldStyle(.roundedBorder)
                                            .frame(width: 78)
                                            .controlSize(.mini)
                                        Button("确认") {
                                            fed.pairWith(peer: dp, code: pairCodeInput) { ok, msg in
                                                store.showToast(msg)
                                                if ok {
                                                    pairingTargetID = nil
                                                    pairCodeInput = ""
                                                }
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(DS.Palette.accent, in: Capsule())
                                    } else {
                                        Button("配对") {
                                            pairingTargetID = dp.id
                                            pairCodeInput = ""
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(DS.Palette.accent)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2.5)
                                        .background(DS.Palette.accent.opacity(0.14), in: Capsule())
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(DS.Palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    } else if fed.pairedPeers.isEmpty {
                        Text("正在扫描局域网设备…")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

}
