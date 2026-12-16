import SwiftUI
import AppKit

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var isTesting = false
    /// Local drafts so SecureField/TextField values commit even if focus hasn't left the field yet.
    @State private var draftServerUrl: String = ""
    @State private var draftApiKey: String = ""
    @State private var showApiKey = false

    private let sidebarWidth: CGFloat = 300

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            HStack(alignment: .top, spacing: 0) {
                sidebar
                    .frame(width: sidebarWidth)
                    .background(Color(nsColor: .controlBackgroundColor))

                Divider()

                jobsPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .onAppear {
            draftServerUrl = model.config.serverBaseUrl
            draftApiKey = model.config.apiKey
            model.refreshPrinters()
            if !model.config.serverBaseUrl.isEmpty && !model.config.apiKey.isEmpty {
                model.start()
            }
        }
    }

    private func commitDrafts() {
        // Force SecureField/TextField to flush into @State before we read them
        NSApp.keyWindow?.makeFirstResponder(nil)
        model.config.serverBaseUrl = draftServerUrl
        model.config.apiKey = draftApiKey
    }

    // MARK: - Header (Electron-style top bar)

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image("AppLogo")
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                .accessibilityHidden(true)

            Text("Clever Printing Agent")
                .font(.title2.bold())
                .foregroundColor(.white)

            Spacer()

            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(model.connectionStatus)
                    .foregroundColor(.white)
                    .font(.callout)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.2))
            .cornerRadius(16)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 37 / 255, green: 99 / 255, blue: 235 / 255),
                    Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
    }

    private var statusColor: Color {
        if model.isRunning {
            return Color(red: 74 / 255, green: 222 / 255, blue: 128 / 255)
        }
        if model.lastError != nil {
            return Color(red: 239 / 255, green: 68 / 255, blue: 68 / 255)
        }
        return Color(red: 255 / 255, green: 215 / 255, blue: 0 / 255)
    }

    // MARK: - Left sidebar (config + actions)

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                sidebarCard(title: "Spooler Status") {
                    statusRow("Queue / jobs", "\(model.jobs.count)")
                    statusRow("Agent running", model.isRunning ? "Yes" : "No")
                    statusRow(
                        "Default printer",
                        model.config.defaultPrinter.isEmpty ? "System default" : model.config.defaultPrinter
                    )
                }

                sidebarCard(title: "Server Configuration") {
                    Text("Use the API base URL (Nest), not just the website. Example: https://www.cleverpickleball.com — then click Save and Start agent. If Test fails with Cloudflare, the API path must be allowlisted for agents.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    labeledField("Server URL") {
                        TextField("https://www.cleverpickleball.com", text: $draftServerUrl)
                            .textFieldStyle(.roundedBorder)
                    }
                    labeledField("API Key (full pk_live_… key)") {
                        HStack(spacing: 6) {
                            if showApiKey {
                                TextField("pk_live_...", text: $draftApiKey)
                                    .textFieldStyle(.roundedBorder)
                            } else {
                                SecureField("pk_live_...", text: $draftApiKey)
                                    .textFieldStyle(.roundedBorder)
                            }
                            Button(showApiKey ? "Hide" : "Show") {
                                showApiKey.toggle()
                            }
                            .controlSize(.small)
                        }
                    }
                    labeledField("Poll interval (sec)") {
                        Stepper(
                            "\(model.config.pollIntervalSeconds)s",
                            value: $model.config.pollIntervalSeconds,
                            in: 2...60
                        )
                    }
                    labeledField("Heartbeat (sec)") {
                        Stepper(
                            "\(model.config.heartbeatIntervalSeconds)s",
                            value: $model.config.heartbeatIntervalSeconds,
                            in: 15...120
                        )
                    }

                    HStack(spacing: 8) {
                        Button("Save") {
                            commitDrafts()
                            model.saveConfig()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button(isTesting ? "Testing..." : "Test") {
                            commitDrafts()
                            isTesting = true
                            Task {
                                await model.testConnection()
                                isTesting = false
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isTesting)
                    }
                }

                sidebarCard(title: "Printer") {
                    labeledField("Default printer") {
                        Picker("", selection: printerSelection) {
                            Text("System default").tag("")
                            ForEach(model.printers, id: \.self) { name in
                                Text(name).tag(name)
                            }
                        }
                        .labelsHidden()
                    }

                    if let details = model.selectedPrinter {
                        printerDetails(details)
                    } else if model.printerDetailsResolved {
                        Text("Could not read this printer’s status.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Button("Refresh printers") {
                        model.refreshPrinters()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                sidebarCard(title: "Actions") {
                    if model.isRunning {
                        Button("Stop agent") { model.stop() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .keyboardShortcut(".", modifiers: [.command])
                    } else {
                        Button("Start agent") {
                            commitDrafts()
                            model.start()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .keyboardShortcut("r", modifiers: [.command])
                    }

                    Button("Clear completed") {
                        model.clearCompletedJobs()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let error = model.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.red)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
        }
    }

    // MARK: - Main content: recent jobs on top

    private var jobsPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Print Jobs")
                    .font(.title3.bold())
                Spacer()
                Text("\(model.jobs.count) total")
                    .foregroundColor(.secondary)
                    .font(.callout)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            if model.jobs.isEmpty {
                VStack(spacing: 8) {
                    Text("No print jobs yet")
                        .font(.headline)
                    Text("When TMS enqueues a scorecard, it will appear here and print automatically.")
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                List(model.jobs) { job in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(job.label)
                                .font(.headline)
                            Spacer()
                            Text(job.status.rawValue.uppercased())
                                .font(.caption.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(jobStatusColor(job.status).opacity(0.15))
                                .foregroundColor(jobStatusColor(job.status))
                                .cornerRadius(6)
                        }

                        if let tournamentName = job.tournamentName, !tournamentName.isEmpty {
                            jobLinkRow(
                                title: "Tournament",
                                name: tournamentName,
                                urlString: job.tournamentUrl
                            )
                        }

                        if let bracketName = job.bracketName, !bracketName.isEmpty {
                            jobLinkRow(
                                title: "Bracket",
                                name: bracketName,
                                urlString: job.bracketUrl
                            )
                        }

                        HStack(spacing: 12) {
                            Text("Job \(job.serverJobId)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Spacer()
                            if let pdfURL = URL(string: job.pdfUrl) {
                                Link("View PDF", destination: pdfURL)
                                    .font(.caption.weight(.semibold))
                            }
                        }

                        if let error = job.error, !error.isEmpty {
                            Text(error)
                                .font(.caption)
                                .foregroundColor(.red)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Helpers

    private func sidebarCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.black.opacity(0.06), lineWidth: 1)
        )
    }

    private func labeledField<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundColor(.secondary)
            content()
        }
    }

    private func printerDetails(_ details: PrinterDetails) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(details.isOnline ? onlineColor : offlineColor)
                    .frame(width: 8, height: 8)
                Text(details.statusLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(details.isOnline ? onlineColor : offlineColor)
                if details.isSystemDefault {
                    Text("system default")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            statusRow("Queue", details.queueState)
            statusRow("Connection", details.connection)
            if !details.location.isEmpty {
                statusRow("Location", details.location)
            }
            if !details.model.isEmpty {
                statusRow("Model", details.model)
            }
            if !details.alertSummary.isEmpty {
                statusRow("Alerts", details.alertSummary)
            }
        }
        .padding(.top, 2)
    }

    private var onlineColor: Color {
        Color(red: 22 / 255, green: 163 / 255, blue: 74 / 255)
    }

    private var offlineColor: Color {
        Color(red: 220 / 255, green: 38 / 255, blue: 38 / 255)
    }

    private func statusRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
    }

    private func jobStatusColor(_ status: LocalJobStatus) -> Color {
        switch status {
        case .queued: return .orange
        case .printing: return .blue
        case .completed: return .green
        case .failed: return .red
        }
    }

    @ViewBuilder
    private func jobLinkRow(title: String, name: String, urlString: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(title):")
                .font(.caption)
                .foregroundColor(.secondary)
            if let urlString, let url = URL(string: urlString) {
                Link(name, destination: url)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            } else {
                Text(name)
                    .font(.caption.weight(.medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
            }
        }
    }

    private var printerSelection: Binding<String> {
        Binding(
            get: { model.config.defaultPrinter },
            set: { newValue in
                model.config.defaultPrinter = newValue
                model.saveConfig()
                model.refreshSelectedPrinter()
            }
        )
    }
}
