import SwiftUI
import FanboyCore

struct FanRuleEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var vm: AppViewModel
    let fan: FanGroupStatus
    let initialAddedSensorId: String?

    enum EditorTab: String, CaseIterable, Identifiable {
        case auto = "Automatic"
        case constant = "Constant RPM"
        case sensorBased = "Multi-Sensor (OR)"
        var id: String { rawValue }
    }

    @State private var selectedTab: EditorTab = .sensorBased
    @State private var constantRPM: Double = 1500
    @State private var rules: [SensorRule] = []
    @State private var didInitialize = false

    private var sensorMap: [String: SensorReading] {
        Dictionary(uniqueKeysWithValues: vm.sensors.map { ($0.id, $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fan Control — \(fan.displayName)")
                        .font(.headline)
                    Text("Range: \(Int(fan.minRPM)) – \(Int(fan.maxRPM)) RPM (Current: \(Int(fan.currentRPM.rounded())) RPM)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
            }

            // Mode Picker
            Picker("Mode", selection: $selectedTab) {
                ForEach(EditorTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Divider()

            Group {
                switch selectedTab {
                case .auto:
                    autoModeView
                case .constant:
                    constantModeView
                case .sensorBased:
                    multiSensorModeView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider()

            // Footer Buttons
            HStack {
                if !vm.daemonConnected && selectedTab != .auto {
                    Label("Will prompt for admin password once to enable fan control", systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button((!vm.daemonConnected && selectedTab != .auto) ? "Enable & Apply" : "Apply") {
                    applyChanges()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(18)
        .frame(width: 610, height: 540)
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            loadInitialState()
        }
    }

    private func loadInitialState() {
        constantRPM = max(fan.minRPM, min(fan.maxRPM, fan.currentRPM))

        switch fan.mode {
        case .auto:
            selectedTab = initialAddedSensorId != nil ? .sensorBased : .sensorBased
            rules = defaultStarterRules()
        case .constant(let rpm):
            selectedTab = initialAddedSensorId != nil ? .sensorBased : .constant
            constantRPM = rpm
            rules = defaultStarterRules()
        case .sensorBased(let existing):
            selectedTab = .sensorBased
            rules = existing.isEmpty ? defaultStarterRules() : existing
        }

        if let addId = initialAddedSensorId,
           !rules.contains(where: { $0.sensorId == addId }),
           let sensor = sensorMap[addId] {
            rules.append(SensorRule(
                sensorId: sensor.id,
                sensorName: sensor.name,
                minTemp: 55,
                maxTemp: 85
            ))
        }
    }

    private func defaultStarterRules() -> [SensorRule] {
        var starters: [SensorRule] = []
        if let cpu = sensorMap[VirtualSensorID.cpuCoreAverage] {
            starters.append(SensorRule(sensorId: cpu.id, sensorName: cpu.name, minTemp: 55, maxTemp: 85))
        }
        if let gpu = sensorMap[VirtualSensorID.gpuCoreAverage] {
            starters.append(SensorRule(sensorId: gpu.id, sensorName: gpu.name, minTemp: 50, maxTemp: 80))
        }
        if starters.isEmpty, let first = vm.sensors.first {
            starters.append(SensorRule(sensorId: first.id, sensorName: first.name, minTemp: 50, maxTemp: 85))
        }
        return starters
    }

    // MARK: - Tab Views

    private var autoModeView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("macOS Automatic Control", systemImage: "checkmark.shield")
                .font(.subheadline.weight(.semibold))
            Text("Hands fan speed control completely back to Apple's built-in SMC thermal controller (F0md = 0).")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.top, 8)
    }

    private var constantModeView: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Target RPM:")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Int(constantRPM.rounded())) RPM")
                    .font(.title3.weight(.semibold).monospacedDigit())
            }

            Slider(value: $constantRPM, in: fan.minRPM...fan.maxRPM, step: 25)

            HStack {
                Text("\(Int(fan.minRPM)) RPM")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(Int(fan.maxRPM)) RPM")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("Emergency thermal failsafe still overrides to max RPM if a CPU/GPU core hits \(Int(vm.config.failsafe.emergencyTempCelsius))°C.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.top, 8)
    }

    private var multiSensorModeView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Monitor multiple sensors — fan uses the highest RPM requested by any rule (OR logic).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            // Quick-add pills for common sensors
            HStack(spacing: 6) {
                Text("Quick add:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                quickAddButton(VirtualSensorID.cpuCoreAverage, label: "CPU Avg", minT: 55, maxT: 85)
                quickAddButton(VirtualSensorID.gpuCoreAverage, label: "GPU Avg", minT: 50, maxT: 80)
                quickAddButton(VirtualSensorID.cpuCoreMax, label: "CPU Max", minT: 65, maxT: 95)
                quickAddButton(VirtualSensorID.gpuCoreMax, label: "GPU Max", minT: 60, maxT: 90)
                Spacer()
                Button {
                    addAnyRule()
                } label: {
                    Label("Add Rule", systemImage: "plus")
                }
                .controlSize(.small)
            }

            // Rules List
            ScrollView {
                VStack(spacing: 8) {
                    let preview = computePreview()
                    ForEach($rules) { $rule in
                        ruleCard(rule: $rule, preview: preview)
                    }
                    if rules.isEmpty {
                        Text("Add at least one sensor rule, or switch to Automatic.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 24)
                    }
                }
            }
            .frame(maxHeight: 245)

            // Live Combined Preview + Curve Chart
            livePreviewBar
        }
    }

    @ViewBuilder
    private func quickAddButton(_ sensorId: String, label: String, minT: Double, maxT: Double) -> some View {
        let alreadyAdded = rules.contains { $0.sensorId == sensorId }
        if let sensor = sensorMap[sensorId] {
            Button("+ \(label)") {
                rules.append(SensorRule(
                    sensorId: sensor.id,
                    sensorName: sensor.name,
                    minTemp: minT,
                    maxTemp: maxT
                ))
            }
            .controlSize(.small)
            .disabled(alreadyAdded)
        }
    }

    private func addAnyRule() {
        let unused = vm.sensors.first { s in !rules.contains(where: { $0.sensorId == s.id }) } ?? vm.sensors.first
        guard let sensor = unused else { return }
        rules.append(SensorRule(
            sensorId: sensor.id,
            sensorName: sensor.name,
            minTemp: 55,
            maxTemp: 85
        ))
    }

    private func ruleCard(rule: Binding<SensorRule>, preview: (winningId: UUID?, rpmByRule: [UUID: Double])) -> some View {
        let r = rule.wrappedValue
        let currentTemp = sensorMap[r.sensorId]?.celsius
        let demanded = preview.rpmByRule[r.id]
        let isWinning = preview.winningId == r.id

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Toggle("", isOn: rule.enabled)
                    .labelsHidden()
                    .toggleStyle(.checkbox)

                Picker("Sensor", selection: Binding(
                    get: { rule.wrappedValue.sensorId },
                    set: { newId in
                        rule.wrappedValue.sensorId = newId
                        if let found = sensorMap[newId] {
                            rule.wrappedValue.sensorName = found.name
                        }
                    }
                )) {
                    ForEach(SensorCategory.allCases) { category in
                        let items = vm.sensors.filter { $0.category == category }
                        if !items.isEmpty {
                            Section(category.rawValue) {
                                ForEach(items) { s in
                                    Text("\(s.name) (\(Int(s.celsius.rounded()))°C)").tag(s.id)
                                }
                            }
                        }
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)

                Spacer()

                if let temp = currentTemp, let rpm = demanded, r.enabled {
                    HStack(spacing: 4) {
                        if isWinning {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 10))
                        }
                        Text(String(format: "%.0f°C → %d RPM", temp, Int(rpm.rounded())))
                            .font(.system(size: 11.5, weight: isWinning ? .semibold : .regular).monospacedDigit())
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(isWinning ? Color.accentColor.opacity(0.16) : Color(nsColor: .controlBackgroundColor))
                    .foregroundStyle(isWinning ? Color.accentColor : .secondary)
                    .clipShape(Capsule())
                }

                Button(role: .destructive) {
                    rules.removeAll { $0.id == r.id }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Remove rule")
            }

            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("Start ramping:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("", value: rule.minTemp, format: .number)
                        .frame(width: 44)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                    Stepper("", value: rule.minTemp, in: 20...max(25, r.maxTemp - 2), step: 1)
                        .labelsHidden()
                    Text("°C")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 6) {
                    Text("Max RPM at:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("", value: rule.maxTemp, format: .number)
                        .frame(width: 44)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                    Stepper("", value: rule.maxTemp, in: min(105, r.minTemp + 2)...105, step: 1)
                        .labelsHidden()
                    Text("°C")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 24)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isWinning ? Color.accentColor.opacity(0.75) : Color(nsColor: .separatorColor), lineWidth: isWinning ? 1.5 : 0.75)
        )
        .opacity(r.enabled ? 1.0 : 0.6)
    }

    private var livePreviewBar: some View {
        let preview = computePreview()
        let winningRule = rules.first { $0.id == preview.winningId }
        let winningRPM = preview.winningId.flatMap { preview.rpmByRule[$0] } ?? fan.minRPM

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Live Combined Result (OR)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let win = winningRule {
                    let temp = sensorMap[win.sensorId]?.celsius ?? 0
                    Text("Driven by **\(win.sensorName)** (\(Int(temp.rounded()))°C) → **\(Int(winningRPM.rounded())) RPM**")
                        .font(.callout)
                } else {
                    Text("No active rules — fan will stay in Automatic mode.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func computePreview() -> (winningId: UUID?, rpmByRule: [UUID: Double]) {
        var rpmByRule: [UUID: Double] = [:]
        var winningId: UUID?
        var highestRPM = -1.0

        for r in rules where r.enabled {
            guard let reading = sensorMap[r.sensorId] else { continue }
            let span = max(1.0, r.maxTemp - r.minTemp)
            let frac = min(max((reading.celsius - r.minTemp) / span, 0.0), 1.0)
            let rpm = fan.minRPM + frac * (fan.maxRPM - fan.minRPM)
            rpmByRule[r.id] = rpm
            if rpm > highestRPM {
                highestRPM = rpm
                winningId = r.id
            }
        }
        return (winningId, rpmByRule)
    }

    private func applyChanges() {
        switch selectedTab {
        case .auto:
            vm.setFanMode(groupId: fan.id, mode: .auto)
        case .constant:
            vm.setFanMode(groupId: fan.id, mode: .constant(rpm: constantRPM))
        case .sensorBased:
            let sanitized = rules.map { r -> SensorRule in
                var copy = r
                if copy.maxTemp <= copy.minTemp {
                    copy.maxTemp = copy.minTemp + 5
                }
                return copy
            }
            if sanitized.filter(\.enabled).isEmpty {
                vm.setFanMode(groupId: fan.id, mode: .auto)
            } else {
                vm.setFanMode(groupId: fan.id, mode: .sensorBased(rules: sanitized))
            }
        }
    }
}
