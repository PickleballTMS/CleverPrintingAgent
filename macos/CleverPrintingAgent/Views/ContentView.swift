import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Clever Printing Agent")
                        .font(.title2.bold())
                    Text(model.connectionStatus)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.isRunning {
                    Button("Stop") { model.stop() }
                        .keyboardShortcut(".", modifiers: [.command])
                } else {
                    Button("Start") { model.start() }
                        .keyboardShortcut("r", modifiers: [.command])
                        .buttonStyle(.borderedProminent)
                }
                Button("Refresh printers") { model.refreshPrinters() }
            }

            if let error = model.lastError {
                Text(error)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            GroupBox("Printer") {
                Picker("Default printer", selection: $model.config.defaultPrinter) {
                    Text("System default").tag("")
                    ForEach(model.printers, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                // macOS 13-compatible onChange (two-parameter form needs macOS 14+)
                .onChange(of: model.config.defaultPrinter) { _ in
                    model.saveConfig()
                }
            }

            GroupBox("Recent jobs") {
                if model.jobs.isEmpty {
                    Text("No jobs yet. Waiting for pending scorecards from TMS…")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                } else {
                    Table(model.jobs) {
                        TableColumn("Match") { job in Text                            Text(job.label)
                        }
                        TableColumn("Status") { job in
                            Text(job.status.rawValue)
                        }
                        TableColumn("Error") { job in
                            Text(job.error ?? "")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(minHeight: 240)
                }
            }
        }
        .padding(20)
        .onAppear {
            model.refreshPrinters()
            if !model.config.serverBaseUrl.isEmpty && !model.config.apiKey.isEmpty {
                model.start()
            }
        }
    }
}
