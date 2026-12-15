import Foundation
import Combine

@MainActor
final class AppModel: ObservableObject {
    @Published var config: AgentConfig
    @Published var jobs: [LocalPrintJob] = []
    @Published var printers: [String] = []
    @Published var selectedPrinter: PrinterDetails?
    @Published var printerDetailsResolved = false
    @Published var connectionStatus: String = "Idle"
    @Published var lastError: String?
    @Published var isRunning: Bool = false

    private let configStore = ConfigStore()
    private let client: TMSClient
    private let spooler: PrintSpooler
    private var pollTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var printerWatchTask: Task<Void, Never>?
    private var printerWatchGeneration = 0

    init() {
        let loaded = ConfigStore().load()
        self.config = loaded
        self.client = TMSClient()
        self.spooler = PrintSpooler()
        refreshPrinters()
        watchPrinterStatus()
    }

    func saveConfig() {
        configStore.save(config)
        restartIfNeeded()
    }

    func refreshPrinters() {
        printers = PrinterService.availablePrinters()
        if config.defaultPrinter.isEmpty, let first = printers.first {
            config.defaultPrinter = first
        }
        refreshSelectedPrinter()
    }

    func refreshSelectedPrinter() {
        printerWatchGeneration += 1
        let generation = printerWatchGeneration
        let name = config.defaultPrinter
        Task {
            let details = await Task.detached(priority: .utility) {
                PrinterService.details(forDisplayName: name)
            }.value
            guard generation == self.printerWatchGeneration else { return }
            self.selectedPrinter = details
            self.printerDetailsResolved = true
        }
    }

    private func watchPrinterStatus() {
        printerWatchTask?.cancel()
        printerWatchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard let self else { return }
                self.refreshSelectedPrinter()
            }
        }
    }

    func start() {
        config.serverBaseUrl = TMSClient.normalizeBaseURL(config.serverBaseUrl)
        config.apiKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !config.serverBaseUrl.isEmpty, !config.apiKey.isEmpty else {
            connectionStatus = "Not configured"
            lastError = "Enter Server URL and API key, then click Save and Start agent."
            return
        }
        // Persist so relaunch keeps working
        configStore.save(config)
        isRunning = true
        connectionStatus = "Starting"
        lastError = nil
        startPolling()
        startHeartbeat()
    }

    func stop() {
        isRunning = false
        pollTask?.cancel()
        heartbeatTask?.cancel()
        pollTask = nil
        heartbeatTask = nil
        Task {
            _ = try? await client.sendHeartbeat(config: config, status: "offline")
        }
        connectionStatus = "Stopped"
    }

    func clearCompletedJobs() {
        jobs.removeAll { $0.status == .completed }
    }

    func testConnection() async {
        do {
            let status = try await client.testHealth(config: config)
            connectionStatus = "Connected (\(status))"
            lastError = nil
        } catch {
            connectionStatus = "Connection failed"
            lastError = error.localizedDescription
        }
    }

    private func restartIfNeeded() {
        if isRunning {
            stop()
            start()
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.isRunning {
                await self.pollOnce()
                let ms = UInt64(max(2, self.config.pollIntervalSeconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ms)
            }
        }
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.isRunning {
                do {
                    _ = try await self.client.sendHeartbeat(config: self.config, status: "online")
                    await MainActor.run {
                        self.connectionStatus = "Online"
                        self.lastError = nil
                    }
                } catch {
                    await MainActor.run {
                        self.connectionStatus = "Heartbeat error"
                        self.lastError = error.localizedDescription
                    }
                }
                let ms = UInt64(max(15, self.config.heartbeatIntervalSeconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ms)
            }
        }
    }

    private func pollOnce() async {
        do {
            let remoteJobs = try await client.fetchPendingJobs(config: config)
            connectionStatus = "Online (\(remoteJobs.count) pending)"
            for remote in remoteJobs {
                if jobs.contains(where: { $0.serverJobId == remote.id && $0.status != .failed }) {
                    continue
                }
                let tournamentId = remote.tournamentId
                let eventId = remote.eventId
                let local = LocalPrintJob(
                    id: UUID().uuidString,
                    serverJobId: remote.id,
                    pdfUrl: remote.pdfUrl,
                    label: remote.matchIdentifier ?? remote.bracketName ?? remote.divisionName ?? remote.id,
                    tournamentId: tournamentId,
                    tournamentName: remote.tournamentName,
                    tournamentUrl: JobLinkBuilder.tournamentURL(
                        serverBaseUrl: config.serverBaseUrl,
                        tournamentId: tournamentId
                    ),
                    eventId: eventId,
                    bracketName: remote.bracketName ?? remote.divisionName,
                    bracketUrl: JobLinkBuilder.bracketURL(
                        serverBaseUrl: config.serverBaseUrl,
                        tournamentId: tournamentId,
                        eventId: eventId
                    ),
                    status: .queued,
                    createdAt: Date()
                )
                jobs.insert(local, at: 0)
                await process(job: local)
            }
        } catch {
            connectionStatus = "Poll error"
            lastError = error.localizedDescription
        }
    }

    private func process(job: LocalPrintJob) async {
        updateJob(job.id) { $0.status = .printing }
        do {
            let pdfURL = try await client.downloadPDF(from: job.pdfUrl)
            let printerName = config.defaultPrinter.isEmpty ? nil : config.defaultPrinter
            // Never print on the MainActor — NSPrintOperation + semaphore deadlocks the UI
            // and leaves jobs stuck on PRINTING.
            try await Task.detached(priority: .userInitiated) { [spooler] in
                try spooler.printPDF(at: pdfURL, printerName: printerName, copies: 1)
            }.value
            try? FileManager.default.removeItem(at: pdfURL)
            updateJob(job.id) { $0.status = .completed }
            _ = try? await client.updateJobStatus(
                config: config,
                jobId: job.serverJobId,
                status: "printed",
                errorMessage: nil
            )
        } catch {
            updateJob(job.id) {
                $0.status = .failed
                $0.error = error.localizedDescription
            }
            _ = try? await client.updateJobStatus(
                config: config,
                jobId: job.serverJobId,
                status: "failed",
                errorMessage: error.localizedDescription
            )
            lastError = error.localizedDescription
        }
    }

    private func updateJob(_ id: String, mutate: (inout LocalPrintJob) -> Void) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        var copy = jobs[idx]
        mutate(&copy)
        jobs[idx] = copy
    }
}
