import SwiftUI
import Charts

extension PopoverView {
    // MARK: - Tab 4: 设备（显示器亮度 / 音频输出 / 蓝牙外设 / 热状态）

    var devicesTab: some View {
        VStack(spacing: 10) {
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

            // 4. Real-Time Network Speed Test (Cloudflare Multi-Stream, Zero Disk Footprint)
            speedTestCard
        }
    }

    private var speedTestCard: some View {
        LiquidGlassCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    HStack(spacing: 5) {
                        Image(systemName: "speedometer")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.purple)
                        Text("网络测速")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    if speed.phase != .idle {
                        Text(speed.phase.rawValue)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(speed.phase == .failed ? Color.red : (speed.phase == .done ? Color.green : Color.blue))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background((speed.phase == .failed ? Color.red : (speed.phase == .done ? Color.green : Color.blue)).opacity(0.14), in: Capsule())
                    }
                    Spacer()
                    Button {
                        if speed.isRunning {
                            speed.stop()
                        } else {
                            speed.start()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: speed.isRunning ? "stop.fill" : (speed.phase == .done ? "arrow.clockwise" : "play.fill"))
                                .font(.system(size: 9, weight: .bold))
                            Text(speed.isRunning ? "停止" : (speed.phase == .done ? "重测" : "开始测速"))
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(speed.isRunning ? Color.red : Color.blue, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if speed.isRunning {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(String(format: "%.1f", speed.liveMbps))
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("Mbps")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "≈ %.1f MB/s", speed.liveMbps / 8.0))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    ProgressView(value: speed.progress, total: 1.0)
                        .tint(speed.phase == .upload ? .blue : .green)

                    if speed.samples.count >= 2 {
                        let lineColor: Color = speed.phase == .upload ? .blue : .green
                        Chart(speed.samples) { s in
                            AreaMark(x: .value("T", s.id), y: .value("Mbps", s.mbps))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(LinearGradient(colors: [lineColor.opacity(0.32), lineColor.opacity(0.0)], startPoint: .top, endPoint: .bottom))
                            LineMark(x: .value("T", s.id), y: .value("Mbps", s.mbps))
                                .interpolationMethod(.catmullRom)
                                .foregroundStyle(lineColor)
                                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        }
                        .chartXAxis(.hidden)
                        .chartYAxis(.hidden)
                        .frame(height: 36)
                    }
                } else if let err = speed.errorMessage, speed.phase == .failed {
                    Text(err)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                }

                if speed.pingMs != nil || speed.downloadMbps != nil || speed.uploadMbps != nil {
                    HStack(spacing: 6) {
                        speedMetricBox(
                            title: "下载",
                            icon: "arrow.down.circle.fill",
                            color: .green,
                            value: speed.downloadMbps.map { String(format: "%.1f", $0) } ?? "--",
                            unit: "Mbps",
                            sub: speed.downloadMbps.map { String(format: "%.1f MB/s", $0 / 8.0) } ?? "测试中"
                        )
                        speedMetricBox(
                            title: "上传",
                            icon: "arrow.up.circle.fill",
                            color: .blue,
                            value: speed.uploadMbps.map { String(format: "%.1f", $0) } ?? "--",
                            unit: "Mbps",
                            sub: speed.uploadMbps.map { String(format: "%.1f MB/s", $0 / 8.0) } ?? "等待中"
                        )
                        speedMetricBox(
                            title: "延迟",
                            icon: "timer",
                            color: .orange,
                            value: speed.pingMs.map { String(format: "%.0f", $0) } ?? "--",
                            unit: "ms",
                            sub: speed.jitterMs.map { String(format: "抖动 %.1fms", $0) } ?? "--"
                        )
                    }
                } else if !speed.isRunning && speed.phase != .failed {
                    Text("通过当前活跃出口多线程实测下载 / 上传带宽与延迟抖动（零磁盘缓存）")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func speedMetricBox(title: String, icon: String, color: Color, value: String, unit: String, sub: String) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(unit)
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(sub)
                .font(.system(size: 8.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

}
