import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header

            if let error = model.lastError {
                Text(error)
                    .foregroundColor(.red)
                    .textSelection(.enabled)
            }

            GroupBox(label: Text("Printer")) {
                Picker("Default printer", selection: printerSelection) {
                    Text("System default").tag("")
                    ForEach(model.printers, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
            }

            GroupBox(label: Text("Recent jobs")) {
                if model.jobs.isEmpty {
                    Text("No jobs yet. Waiting for pending scorecards from TMS...")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                } else {
                    List(model.jobs) { job in
                        HStack {
                            Text(job.label)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(job.status.rawValue)
                                .foregroundColor(.secondary)
                                .frame(width: 90, alignment: .leading)
                            Text(job.error ?? "")
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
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

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Clever Printing Agent")
                    .font(.title2.bold())
                Text(model.connectionStatus)
                    .foregroundColor(.secondary)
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
    }

    /// Binding that persists printer choice without ViewBuilder modifier chaining issues.
    private var printerSelection: Binding<String> {
        Binding(
            get: { model.config.defaultPrinter },
            set: { newValue in
                model.config.defaultPrinter = newValue
                model.saveConfig()
            }
        )
    }
}
