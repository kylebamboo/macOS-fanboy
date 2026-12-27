import SwiftUI
import FanboyCore

struct MainWindowView: View {
    @Bindable var vm: AppViewModel
    @State private var newPresetName: String = ""

    var body: some View {
        VStack(spacing: 0) {
            topToolbar
            Divider()
            warningBanners
            mainSplitContent
        }
        .frame(minWidth: 820, minHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: Binding(
            get: { vm.editingFanGroupId != nil },
            set: { if !$0 { vm.editingFanGroupId = nil; vm.pendingAddSensorId = nil } }
        )) {
            if let groupId = vm.editingFanGroupId,
               let fan = vm.fans.first(where: { $0.id == groupId }) {
                FanRuleEditorSheet(
                    vm: vm,
                    fan: fan,
                    initialAddedSensorId: vm.pendingAddSensorId
                )
            }
        }
        .sheet(isPresented: $vm.showSettings) {
            SettingsSheet(vm: vm)
        }
        .alert("Save Preset", isPresented: $vm.showSavePresetPrompt) {
            TextField("Preset name (e.g. Heavy Render)", text: $newPresetName)
            Button("Save") {
                vm.saveCurrentAsPreset(name: newPresetName)
                newPresetName = ""
            }
            Button("Cancel", role: .cancel) {
                newPresetName = ""
            }
        } message: {
            Text("Save the current fan rules as a reusable preset.")
        }
    }

    // MARK: - Top Toolbar (matches screenshot layout)

    private var topToolbar: some View {
        HStack(spacing: 12) {
            // Left: Active preset selector + actions menu
            HStack(spacing: 8) {
                Text("Active preset:")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)

                Menu {
                    Button {
                        vm.applyPreset(named: "Auto")
                    } label: {
                        presetMenuRow("Auto", selected: vm.config.activePresetName == "Auto")
                    }

                    if !vm.config.presets.isEmpty {
                        Divider()
                        ForEach(vm.config.presets) { preset in
                            Button {
                                vm.applyPreset(named: preset.name)
                            } label: {
                                presetMenuRow(preset.name, selected: vm.config.activePresetName == preset.name)
                            }
                        }
                    }

                    Divider()
                    Button("Save Current as Preset…") {
                        newPresetName = ""
                        vm.showSavePresetPrompt = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(vm.config.activePresetName ?? "Custom*")
                            .lineLimit(1)
                    }
                    .frame(minWidth: 110, alignment: .leading)
                }
                .menuStyle(.borderedButton)
                .fixedSize()

                Menu {
                    Toggle(isOn: Binding(
                        get: { vm.config.linkDualExhaust },
                        set: { linked in vm.updateConfig { $0.linkDualExhaust = linked } }
                    )) {
                        Text("Link Dual-Fan Exhaust")
                    }

                    Divider()

                    Button("Smoothing, Failsafe & Menu Bar…") {
                        vm.openSettings(tab: .smoothing)
                    }

                    Button("Revert All Fans to Auto") {
                        vm.revertAllToAuto()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderedButton)
                .fixedSize()
                .help("Settings & Actions")
            }

            Spacer()

            // Right: Status pill + Temperature sensors label
            HStack(spacing: 10) {
                Button {
                    vm.openSettings(tab: .daemon)
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(vm.daemonConnected ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(vm.daemonConnected ? "Daemon Active" : "Read-Only")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color(nsColor: .separatorColor), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .help(vm.daemonConnected
                      ? "fanboyd system daemon is running as root (PID \(vm.daemonPID ?? 0))."
                      : "System daemon is not running. Click to install fanboyd for fan speed control.")

                Text("Temperature sensors:")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private func presetMenuRow(_ title: String, selected: Bool) -> some View {
        if selected {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    // MARK: - Warning Banners

    @ViewBuilder
    private var warningBanners: some View {
        if vm.failsafeTriggered, let reason = vm.failsafeReason {
            bannerView(
                icon: "exclamationmark.triangle.fill",
                tint: .red,
                text: "Failsafe active: \(reason)"
            )
        }

        if let competitor = vm.competingController {
            bannerView(
                icon: "exclamationmark.circle.fill",
                tint: .orange,
                text: "\(competitor) is currently running. Quit it before applying Fanboy rules so both apps don't fight over SMC."
            )
        }

        if !vm.daemonConnected {
            HStack(spacing: 10) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(.orange)
                Text("Fan control is paused until the background service is enabled (requires Touch ID / admin password once).")
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                Spacer()
                if vm.isInstallingDaemon {
                    ProgressView()
                        .controlSize(.small)
                    Text("Enabling…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    Button("Enable Fan Control") {
                        vm.runPrivilegedInstallScript(uninstall: false)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.orange.opacity(0.10))
            Divider()
        }

        if let err = vm.lastError {
            bannerView(
                icon: "xmark.octagon.fill",
                tint: .red,
                text: err
            )
        }
    }

    private func bannerView(icon: String, tint: Color, text: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(tint)
                Text(text)
                    .font(.system(size: 12))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(tint.opacity(0.10))
            Divider()
        }
    }

    // MARK: - Main Split Content

    private var mainSplitContent: some View {
        HStack(spacing: 10) {
            fansPane
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
            sensorsPane
                .frame(minWidth: 270, idealWidth: 310, maxWidth: 360, maxHeight: .infinity)
        }
        .padding(10)
    }

    // MARK: - Left Pane: Fans Table

    private var fansPane: some View {
        VStack(spacing: 0) {
            // Column Headers
            HStack(spacing: 0) {
                Text("Fan")
                    .frame(maxWidth: .infinity, alignment: .center)
                Divider().frame(height: 16)
                Text("Min/Current/Max RPM")
                    .frame(width: 170, alignment: .center)
                Divider().frame(height: 16)
                Text("Control")
                    .frame(width: 205, alignment: .center)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    if vm.fans.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "fan.slash")
                                .font(.system(size: 28))
                                .foregroundStyle(.tertiary)
                            Text("No hardware fans detected")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("Temperature monitoring & menu bar readout remain active (e.g. fanless MacBook Air).")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.tertiary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 280)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 80)
                    } else {
                        ForEach(Array(vm.fans.enumerated()), id: \.element.id) { idx, fan in
                            fanRowView(fan: fan, isAlternating: idx % 2 == 1)
                            Divider().opacity(0.5)
                        }
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        )
    }

    private func fanRowView(fan: FanGroupStatus, isAlternating: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                // Fan Icon + Name
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(Color(nsColor: .separatorColor), lineWidth: 0.75)
                            )
                            .frame(width: 34, height: 34)
                        Image(systemName: "fan.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(fan.emergencyOverrideActive ? .red : (fan.mode.isAuto ? .secondary : Color.accentColor))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(fan.displayName)
                            .font(.system(size: 13.5, weight: .medium))
                            .lineLimit(1)
                        if fan.physicalFans.count > 1 {
                            let details = fan.physicalFans
                                .map { "F\($0.index): \(Int($0.currentRPM.rounded()))" }
                                .joined(separator: " · ")
                            Text(details)
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, alignment: .leading)

                // Min / Current / Max RPM
                HStack(spacing: 4) {
                    Text("\(Int(fan.minRPM.rounded()))")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("—")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Text("\(Int(fan.currentRPM.rounded()))")
                        .font(.system(size: 14.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(fan.emergencyOverrideActive ? .red : .primary)
                    Text("—")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    Text("\(Int(fan.maxRPM.rounded()))")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(width: 170, alignment: .center)

                // Segmented Auto / Custom Control (matching screenshot!)
                HStack(spacing: 0) {
                    Button {
                        vm.setFanMode(groupId: fan.id, mode: .auto)
                    } label: {
                        Text("Auto")
                            .font(.system(size: 12, weight: fan.mode.isAuto ? .medium : .regular))
                            .frame(width: 58, height: 24)
                            .background(fan.mode.isAuto ? Color(nsColor: .controlColor) : Color.clear)
                            .foregroundStyle(fan.mode.isAuto ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)

                    Divider().frame(height: 16)

                    Button {
                        vm.editingFanGroupId = fan.id
                    } label: {
                        Text(fan.mode.isAuto ? "Custom…" : fan.mode.shortLabel)
                            .font(.system(size: 12, weight: fan.mode.isAuto ? .regular : .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 8)
                            .frame(minWidth: 120, maxWidth: 132, minHeight: 24, maxHeight: 24)
                            .background(!fan.mode.isAuto ? Color(nsColor: .controlColor) : Color.clear)
                            .foregroundStyle(!fan.mode.isAuto ? .primary : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Configure multi-sensor OR rules or constant RPM")
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 0.75)
                )
                .frame(width: 205, alignment: .center)
            }

            // Inline Multi-Sensor OR Live Breakdown
            if !fan.ruleEvaluations.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("ACTIVE MULTI-SENSOR RULES (HIGHEST RPM WINS)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let cmd = fan.commandedRPM {
                            Text("Target: \(Int(cmd.rounded())) RPM")
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    ForEach(fan.ruleEvaluations) { eval in
                        HStack(spacing: 8) {
                            Image(systemName: eval.isWinning ? "bolt.fill" : "circle.fill")
                                .font(.system(size: eval.isWinning ? 10 : 5))
                                .foregroundStyle(eval.isWinning ? Color.accentColor : Color.secondary.opacity(0.5))
                                .frame(width: 12)

                            Text(eval.sensorName)
                                .font(.system(size: 11.5, weight: eval.isWinning ? .semibold : .regular))
                                .foregroundStyle(eval.isWinning ? .primary : .secondary)
                                .frame(width: 155, alignment: .leading)
                                .lineLimit(1)

                            Text(String(format: "%.1f°C", eval.rawTemp))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(eval.isWinning ? .primary : .secondary)
                                .frame(width: 46, alignment: .trailing)

                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color(nsColor: .separatorColor).opacity(0.35))
                                    Capsule()
                                        .fill(eval.isWinning ? Color.accentColor : Color.secondary.opacity(0.45))
                                        .frame(width: max(4, geo.size.width * eval.demandFraction))
                                }
                            }
                            .frame(height: 6)

                            Text("\(Int(eval.demandedRPM.rounded())) RPM")
                                .font(.system(size: 11.5, weight: eval.isWinning ? .semibold : .regular).monospacedDigit())
                                .foregroundStyle(eval.isWinning ? Color.accentColor : .secondary)
                                .frame(width: 68, alignment: .trailing)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 10)
            } else if fan.emergencyOverrideActive {
                HStack(spacing: 6) {
                    Image(systemName: "flame.fill")
                        .foregroundStyle(.red)
                    Text("Emergency thermal override active — commanding maximum RPM.")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.red)
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 10)
        .background(isAlternating ? Color(nsColor: .alternatingContentBackgroundColors[1]) : Color.clear)
    }

    // MARK: - Right Pane: Temperature Sensors Table

    private var sensorsPane: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 0) {
                Text("Sensor")
                    .frame(maxWidth: .infinity, alignment: .center)
                Divider().frame(height: 16)
                Text("Value °C")
                    .frame(width: 68, alignment: .center)
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // Compact Search Bar
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("Filter sensors…", text: $vm.sensorSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !vm.sensorSearchText.isEmpty {
                    Button {
                        vm.sensorSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))

            Divider()

            // Sensor Rows
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(vm.filteredSensors.enumerated()), id: \.element.id) { idx, sensor in
                        sensorRowView(sensor: sensor, isAlternating: idx % 2 == 1)
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        )
    }

    private func sensorRowView(sensor: SensorReading, isAlternating: Bool) -> some View {
        let isPinned = vm.config.menuBar.pinnedSensorIds.contains(sensor.id)
        return HStack(spacing: 6) {
            sensorIcon(for: sensor)
                .frame(width: 18, alignment: .center)

            Text(sensor.name)
                .font(.system(size: 12, weight: sensor.isVirtual ? .medium : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(.primary)

            Spacer(minLength: 4)

            if isPinned {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .help("Shown in Menu Bar")
            }

            Text("\(Int(sensor.celsius.rounded()))")
                .font(.system(size: 12.5, weight: sensor.isVirtual ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(tempColor(sensor.celsius))
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4.5)
        .background(isAlternating ? Color(nsColor: .alternatingContentBackgroundColors[1]) : Color.clear)
        .help(sensor.rawKey.map { "\(sensor.name) (\($0)): \(String(format: "%.1f°C", sensor.celsius))" }
              ?? "\(sensor.name): \(String(format: "%.1f°C", sensor.celsius))")
        .contextMenu {
            Button(isPinned ? "Remove from Menu Bar" : "Show in Menu Bar") {
                vm.toggleMenuBarSensor(sensor.id)
            }
            if !vm.fans.isEmpty {
                Button("Monitor in Fan Control…") {
                    vm.addSensorToFirstFan(sensor)
                }
            }
        }
    }

    @ViewBuilder
    private func sensorIcon(for sensor: SensorReading) -> some View {
        if sensor.isVirtual {
            if sensor.id.contains("gpu") {
                Image(systemName: "cpu.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.indigo)
            } else if sensor.id.contains("cpu") {
                Image(systemName: "cpu.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.green)
            } else if sensor.id.contains("airflow") {
                Image(systemName: "wind")
                    .font(.system(size: 11))
                    .foregroundStyle(.teal)
            } else {
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }
        } else {
            switch sensor.category {
            case .airflow:
                Color.clear.frame(width: 14, height: 14)
            case .cpu:
                Image(systemName: "cpu")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.green)
            case .gpu:
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.indigo)
            case .storage:
                Image(systemName: "internaldrive")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            case .battery:
                Image(systemName: "battery.100")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.mint)
            case .system, .summary:
                Image(systemName: "thermometer.medium")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func tempColor(_ celsius: Double) -> Color {
        if celsius >= 88 { return .red }
        if celsius >= 75 { return .orange }
        return .primary
    }
}
