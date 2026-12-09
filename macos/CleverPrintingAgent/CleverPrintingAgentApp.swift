import SwiftUI

@main
struct CleverPrintingAgentApp: App {
    @StateObject private var appModel = AppModel()

    var body: some Scene {
        WindowGroup("Clever Printing Agent") {
            ContentView()
                .environmentObject(appModel)
                .frame(minWidth: 960, minHeight: 620)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
