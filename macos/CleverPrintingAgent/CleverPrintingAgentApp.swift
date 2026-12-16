import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure Dock / Cmd-Tab show the Clever logo even when LaunchServices
        // still has a stale generic icon cached from an earlier build.
        if let image = NSImage(named: "AppLogo") {
            NSApplication.shared.applicationIconImage = image
        }
    }
}

@main
struct CleverPrintingAgentApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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
