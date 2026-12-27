import SwiftUI
import AppKit
import FanboyCore

@main
struct FanboyApp: App {
    @State private var vm = AppViewModel()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        Window("Fanboy", id: "main") {
            MainWindowView(vm: vm)
        }
        .defaultSize(width: 880, height: 560)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    vm.showSettings = true
                }
                .keyboardShortcut(",")
            }
        }

        MenuBarExtra {
            MenuBarView(vm: vm)
        } label: {
            let sensorMap = Dictionary(uniqueKeysWithValues: vm.sensors.map { ($0.id, $0) })
            let img = MenuBarRenderer.render(
                showRPM: vm.config.menuBar.showRPM,
                currentRPM: vm.fans.first?.currentRPM,
                pinnedSensorIds: vm.config.menuBar.pinnedSensorIds,
                sensorMap: sensorMap
            )
            Image(nsImage: img)
        }
        .menuBarExtraStyle(.menu)
    }
}
