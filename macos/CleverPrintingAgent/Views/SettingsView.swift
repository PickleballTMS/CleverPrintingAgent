import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            TextField("Server base URL", text: $model.config.serverBaseUrl)
                .textFieldStyle(.roundedBorder)
            SecureField("Tournament API key", text: $model.config.apiKey)
                .textFieldStyle(.roundedBorder)
            Stepper(
                "Poll interval: \(model.config.pollIntervalSeconds)s",
                value: $model.config.pollIntervalSeconds,
                in: 2...60
            )
            Stepper(
                "Heartbeat: \(model.config.heartbeatIntervalSeconds)s",
                value: $model.config.heartbeatIntervalSeconds,
                in: 15...120
            )
            Button("Save") {
                model.saveConfig()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(20)
    }
}
