import SwiftUI
import AppKit
import FanboyCore

struct MenuBarView: View {
    @Bindable var vm: AppViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            // Daemon Status Header
            Text(vm.daemonConnected ? "Fanboy · System Daemon Active" : "Fanboy · Read-Only Mode")
                .font(.caption)

            Divider()

            // Live Fans
            ForEach(vm.fans) { fan in
                let modeText = fan.mode.shortLabel
                Text("\(fan.displayName): \(Int(fan.currentRPM.rounded())) RPM (\(modeText))")
                if let win = fan.winningRule {
                    Text("   Driven by \(win.sensorName): \(Int(win.rawTemp.rounded()))°C")
                }
            }

            Divider()

            // Key Temperatures
            let summarySensors = vm.sensors.filter { $0.isVirtual }.prefix(6)
            ForEach(Array(summarySensors)) { sensor in
                Text("\(sensor.name): \(Int(sensor.celsius.rounded()))°C")
            }

            Divider()

            // Quick Preset Switcher
            Menu("Active Preset: \(vm.config.activePresetName ?? "Custom*")") {
                Button("Auto") {
                    vm.applyPreset(named: "Auto")
                }
                if !vm.config.presets.isEmpty {
                    Divider()
                    ForEach(vm.config.presets) { preset in
                        Button(preset.name) {
                            vm.applyPreset(named: preset.name)
                        }
                    }
                }
            }

            Button("Revert All Fans to Auto") {
                vm.revertAllToAuto()
            }

            Divider()

            Button("Open Fanboy Window") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut("o")

            Button("Settings…") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                vm.showSettings = true
            }
            .keyboardShortcut(",")

            Divider()

            Button("Quit Menu Bar App") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
            if vm.daemonConnected {
                Text("Note: fanboyd keeps running in background")
            }
        }
    }
}
