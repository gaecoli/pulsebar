import SwiftUI
import Charts

extension PopoverView {
    // MARK: - Tab 4: 设备（显示器亮度 / 音频输出 / 蓝牙外设 / 热状态）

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
                            Text("显示器亮度")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        Button {
                            hw.refreshOnOpen(forceCapabilities: true)
                            store.showToast("已重新检测显示器与外设")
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
                                        Label("测坏点", systemImage: "checkerboard.rectangle")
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
                                                            .background(active ? Color.purple : Color.primary.opacity(0.08), in: Capsule())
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
                        VStack(alignment: .leading, spacing: 5) {
                            Text(hw.displays.count > 1 ? "全屏同步快设" : "亮度快设")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(.secondary)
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
                            Text("音频输出")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        Text("\(hw.audioOutputs.count) 台设备")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    if hw.audioOutputs.isEmpty {
                        Text("未检测到音频输出设备")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 4) {
                            ForEach(hw.audioOutputs) { dev in
                                Button {
                                    hw.setDefaultAudioOutput(dev.id)
                                    store.showToast("音频已切至 \(dev.name)")
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: dev.isDefault ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(dev.isDefault ? Color.blue : Color.secondary)
                                        Text(dev.name)
                                            .font(.system(size: 11, weight: dev.isDefault ? .semibold : .regular))
                                            .lineLimit(1)
                                        Spacer()
                                        if dev.isDefault {
                                            Text("当前输出")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(.blue)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(dev.isDefault ? Color.blue.opacity(0.14) : Color.primary.opacity(0.05))
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !hw.audioInputs.isEmpty {
                            Divider().opacity(0.2).padding(.top, 2)
                            HStack(spacing: 6) {
                                Image(systemName: "mic.badge.xmark")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(hw.lockedInputName != nil ? DS.Palette.success : Color.secondary)
                                Text("防蓝牙降质（锁定输入麦）")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Menu {
                                    Button("不锁定（系统默认）") {
                                        hw.setLockedAudioInput(nil)
                                        store.showToast("已解除麦克风输入锁定")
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
                                    Text(hw.lockedInputName ?? "未锁定")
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
                            Text("蓝牙外设")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        let (tLbl, tCol): (String, Color) = {
                            switch hw.thermalState {
                            case .fair: return ("机身温热", .orange)
                            case .serious: return ("机身偏热", .orange)
                            case .critical: return ("过热降频", .red)
                            default: return ("机身凉爽", .green)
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
                        Text("当前未连接蓝牙外设")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(hw.btBatteries) { bt in
                                let iconName: String = {
                                    switch bt.kind {
                                    case "keyboard": return "keyboard.fill"
                                    case "mouse": return "computermouse.fill"
                                    case "headphones": return "airpodspro"
                                    case "speaker": return "hifispeaker.fill"
                                    default: return "wave.3.right.circle.fill"
                                    }
                                }()
                                HStack(spacing: 8) {
                                    Image(systemName: iconName)
                                        .font(.system(size: 11))
                                        .foregroundStyle((bt.percent ?? 100) <= 20 ? Color.orange : Color.green)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(bt.name)
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(1)
                                        if let detail = bt.detail {
                                            Text(detail)
                                                .font(.system(size: 9, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if let pct = bt.percent {
                                        ProgressView(value: Double(pct), total: 100)
                                            .tint(pct <= 20 ? .orange : .green)
                                            .frame(width: 68)
                                        Text("\(pct)%")
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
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
                    Text("多机联邦 & 双向切屏")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    if fed.isEnabled {
                        Button {
                            fed.generatePairingCode()
                        } label: {
                            Text(fed.activePairingCode != nil ? "配对码 \(fed.activePairingCode!)" : "生成配对码")
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(fed.activePairingCode != nil ? Color.white : DS.Palette.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(fed.activePairingCode != nil ? DS.Palette.accent : DS.Palette.accent.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Toggle("", isOn: $fed.isEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                }

                if !fed.isEnabled {
                    Text("默认关闭（0 端口、0 能耗）。开启后局域网自动发现你的其他 Mac，支持加密配对与双向拉回显示器画面。")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                } else {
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
                                            Label("屏幕共享", systemImage: "rectangle.on.rectangle")
                                                .font(.system(size: 9.5, weight: .medium))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(DS.Palette.surfaceSubtle, in: Capsule())
                                        }
                                        .buttonStyle(.plain)

                                        if let s = st, !s.displayInputs.isEmpty {
                                            Menu {
                                                ForEach(s.displayInputs) { inp in
                                                    Button("让 \(peer.name) 将显示器切到 \(inp.label)") {
                                                        fed.requestPeerSwitchDisplayInput(peer: peer, inputCode: inp.code) { ok in
                                                            store.showToast(ok ? "已通知 \(peer.name) 切屏至 \(inp.label)" : "远程切屏失败")
                                                        }
                                                    }
                                                }
                                            } label: {
                                                Label("远程切屏/拉回", systemImage: "arrow.left.arrow.right.circle.fill")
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
                                                    store.showToast(ok ? (s.keepAwake ? "已关闭对方防休眠" : "已开启对方防休眠") : "操作失败")
                                                }
                                            } label: {
                                                Label(s.keepAwake ? "常亮中" : "远程保活", systemImage: "cup.and.saucer.fill")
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
                        Text("正在通过 Bonjour 扫描局域网内的 PulseBar 设备… 在另一台 Mac 开启多机联邦即可配对。")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

}
