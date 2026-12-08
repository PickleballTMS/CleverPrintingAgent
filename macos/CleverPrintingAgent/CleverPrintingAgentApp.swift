import SwiftUI

@main
struct CleverPrintingAgentApp: App {
    @StateObject private var appModel = AppModel()

    var body: some Scene {
        WindowGroup("Clever Printing Agent") {
            ContentView()
                .environmentObject(appModel)
                .frame(minWidth: 720, minHeight: 520)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        Settings {
            SettingsView()
                .environmentObject(appModel)
                .frame(width: 480, height: 360)
        }
    }
}
