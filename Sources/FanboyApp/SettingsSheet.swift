import SwiftUI
import FanboyCore

struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var vm: AppViewModel

    @State private var draftSmoothing: SmoothingConfig = SmoothingConfig()
    @State private var draftFailsafe: FailsafeConfig = FailsafeConfig()
    @State private var draftMenuBar: MenuBarConfig = MenuBarConfig()
    @State private var draftLinkDual: Bool = true
    @State private var didLoad = false

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $vm.selectedSettingsTab) {
                smoothingTab
                    .tabItem { Label("Smoothing", systemImage: "waveform.path.ecg") }
                    .tag(SettingsTab.smoothing)

                failsafeTab
                    .tabItem { Label("Failsafe", systemImage: "shield.checkered") }
                    .tag(SettingsTab.failsafe)

                menuBarTab
                    .tabItem { Label("Menu Bar", systemImage: "menubar.rectangle") }
                    .tag(SettingsTab.menuBar)

                daemonTab
                    .tabItem { Label("System Daemon", systemImage: "gearshape.2") }
                    .tag(SettingsTab.daemon)
            }
            .padding(16)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save") {
                    vm.updateConfig { cfg in
                        cfg.smoothing = draftSmoothing
                        cfg.failsafe = draftFailsafe
                        cfg.menuBar = draftMenuBar
                        cfg.linkDualExhaust = draftLinkDual
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 540, height: 420)
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            draftSmoothing = vm.config.smoothing
            draftFailsafe = vm.config.failsafe
            draftMenuBar = vm.config.menuBar
            draftLinkDual = vm.config.linkDualExhaust
        }
    }

    // MARK: - Smoothing & Hysteresis

    private var smoothingTab: some View {
        Form {
            Section("Temperature Smoothing & Hysteresis") {
                HStack {
                    Text("EMA Responsiveness")
                    Spacer()
                    Slider(value: $draftSmoothing.emaAlpha, in: 0.1...1.0, step: 0.05)
                        .frame(width: 180)
                    Text(String(format: "%.2f", draftSmoothing.emaAlpha))
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                }
                .help("Lower values smooth out brief 1-second temperature spikes; 1.0 uses raw instantaneous readings.")

                HStack {
                    Text("Cooldown Hysteresis")
                    Spacer()
                    Slider(value: $draftSmoothing.hysteresisCelsius, in: 0.0...6.0, step: 0.5)
                        .frame(width: 180)
                    Text(String(format: "%.1f °C", draftSmoothing.hysteresisCelsius))
                        .monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
                .help("Temperature must drop this far below peak before fan speed steps down, preventing oscillation.")
            }

            Section("Fan Ramp Rate Limits") {
                HStack {
                    Text("Max Ramp-Up Speed")
                    Spacer()
                    Stepper(value: $draftSmoothing.maxRampUpRPMPerSec, in: 50...2000, step: 50) {
                        Text("\(Int(draftSmoothing.maxRampUpRPMPerSec)) RPM/s")
                            .monospacedDigit()
                    }
                }

                HStack {
                    Text("Max Ramp-Down Speed")
                    Spacer()
                    Stepper(value: $draftSmoothing.maxRampDownRPMPerSec, in: 25...1000, step: 25) {
                        Text("\(Int(draftSmoothing.maxRampDownRPMPerSec)) RPM/s")
                            .monospacedDigit()
                    }
                }

                HStack {
                    Text("Poll Interval")
                    Spacer()
                    Picker("", selection: $draftSmoothing.pollIntervalSeconds) {
                        Text("0.5 s").tag(0.5)
                        Text("1.0 s").tag(1.0)
                        Text("2.0 s").tag(2.0)
                    }
                    .labelsHidden()
                    .frame(width: 90)
                }
            }

            Section("Hardware Layout") {
                Toggle("Link Dual-Fan Exhaust as one controller (recommended on Mac Studio)", isOn: $draftLinkDual)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Failsafe

    private var failsafeTab: some View {
        Form {
            Section("Automatic Failsafe Protections") {
                Toggle("Revert all fans to macOS Auto when daemon stops or restarts", isOn: $draftFailsafe.revertToAutoOnExit)

                HStack {
                    Text("Sensor failure threshold")
                    Spacer()
                    Stepper(value: $draftFailsafe.maxConsecutiveSensorFailures, in: 2...20, step: 1) {
                        Text("\(draftFailsafe.maxConsecutiveSensorFailures) ticks")
                            .monospacedDigit()
                    }
                }
                .help("Reverts all fans to macOS Auto if temperature sensors fail to read this many times in a row.")

                HStack {
                    Text("Emergency max-RPM override")
                    Spacer()
                    Stepper(value: $draftFailsafe.emergencyTempCelsius, in: 85...108, step: 1) {
                        Text("\(Int(draftFailsafe.emergencyTempCelsius)) °C")
                            .monospacedDigit()
                    }
                }
                .help("If any CPU or GPU core reaches this temperature, immediately commands 100% fan speed regardless of rules.")
            }

            Section {
                Button(role: .destructive) {
                    vm.revertAllToAuto()
                } label: {
                    Label("Immediately Revert All Fans to macOS Auto", systemImage: "arrow.uturn.backward.circle")
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Menu Bar

    private var menuBarTab: some View {
        Form {
            Section("Menu Bar Readout") {
                Toggle("Show Fan RPM in Menu Bar", isOn: $draftMenuBar.showRPM)

                HStack {
                    Text("Preview:")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(menuBarPreview)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
            }

            Section("Pinned Sensors in Menu Bar") {
                let candidates = vm.sensors.filter { $0.isVirtual || $0.category == .airflow || $0.category == .storage }
                List(candidates) { sensor in
                    Toggle(isOn: Binding(
                        get: { draftMenuBar.pinnedSensorIds.contains(sensor.id) },
                        set: { on in
                            if on {
                                if !draftMenuBar.pinnedSensorIds.contains(sensor.id) {
                                    draftMenuBar.pinnedSensorIds.append(sensor.id)
                                }
                            } else {
                                draftMenuBar.pinnedSensorIds.removeAll { $0 == sensor.id }
                            }
                        }
                    )) {
                        HStack {
                            Text(sensor.name)
                            Spacer()
                            Text("\(Int(sensor.celsius.rounded()))°C")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                .frame(height: 150)
            }
        }
        .formStyle(.grouped)
    }

    private var menuBarPreview: String {
        var parts: [String] = []
        if draftMenuBar.showRPM, let f = vm.fans.first {
            parts.append("\(Int(f.currentRPM.rounded()))")
        }
        let map = Dictionary(uniqueKeysWithValues: vm.sensors.map { ($0.id, $0) })
        for sid in draftMenuBar.pinnedSensorIds {
            if let s = map[sid] {
                parts.append("\(s.shortName) \(Int(s.celsius.rounded()))°")
            }
        }
        return parts.isEmpty ? "Fanboy" : parts.joined(separator: " · ")
    }

    // MARK: - System Daemon

    private var daemonTab: some View {
        Form {
            Section("Root LaunchDaemon (fanboyd)") {
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(vm.daemonConnected ? .green : .orange)
                            .frame(width: 8, height: 8)
                        Text(vm.daemonConnected ? "Running (PID \(vm.daemonPID ?? 0))" : "Not Running")
                    }
                }
                LabeledContent("Hardware Model", value: vm.hardwareModel)
                LabeledContent("Socket", value: FanboyPaths.socketPath)
                LabeledContent("Config", value: FanboyPaths.configPath)
                if vm.daemonConnected {
                    LabeledContent("Uptime", value: formatUptime(vm.daemonUptime))
                }
            }

            Section("Manage Boot Service") {
                HStack(spacing: 10) {
                    Button {
                        vm.runPrivilegedInstallScript(uninstall: false)
                    } label: {
                        Label(vm.daemonConnected ? "Reinstall / Restart Daemon" : "Install System Daemon", systemImage: "bolt.shield")
                    }
                    .buttonStyle(.borderedProminent)

                    if vm.daemonConnected {
                        Button(role: .destructive) {
                            vm.runPrivilegedInstallScript(uninstall: true)
                        } label: {
                            Label("Uninstall Daemon", systemImage: "trash")
                        }
                    }
                }

                Text("The root LaunchDaemon runs automatically at macOS boot (even before login and when this window is closed) and reverts all fans to Auto if stopped.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func formatUptime(_ seconds: Double) -> String {
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m \(s)s" }
        return "\(s)s"
    }
}
