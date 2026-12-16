import Foundation
import PDFKit
import AppKit

enum PrintSpoolerError: LocalizedError {
    case cannotOpenPDF
    case printFailed(String)
    case timedOut
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .cannotOpenPDF: return "Could not open PDF document"
        case .printFailed(let msg): return msg
        case .timedOut:
            return "Timed out waiting for the printer to finish the CUPS job"
        case .commandFailed(let msg): return msg
        }
    }
}

final class PrintSpooler {
    /// How long to wait for the physical printer / CUPS job to finish successfully.
    private let cupsCompletionTimeout: TimeInterval = 5 * 60

    /// Silent print for tournament scorecards.
    /// Prefers CUPS `lp`, then requires a successful CUPS completion record
    /// (not merely “left the active queue”) so COMPLETED is not reported when
    /// the printer is offline/disconnected.
    func printPDF(at url: URL, printerName: String?, copies: Int) throws {
        // AppKit lists "Canon MF4700 Series"; CUPS queue is Canon_MF4700_Series.
        // lpstat only reports offline-report on the queue name.
        let destination = try resolvedQueue(printerName: printerName)
        try ensurePrinterReady(printerName: destination ?? printerName ?? "")

        do {
            try printWithLP(url: url, printerName: destination ?? printerName, copies: copies)
            return
        } catch let error as PrintSpoolerError {
            throw error
        } catch {
            if Thread.isMainThread {
                throw error
            }
        }

        guard let doc = PDFDocument(url: url) else {
            throw PrintSpoolerError.cannotOpenPDF
        }
        try printWithPDFKit(doc, printerName: printerName, copies: copies)
    }

    private func printWithPDFKit(_ document: PDFDocument, printerName: String?, copies: Int) throws {
        precondition(!Thread.isMainThread, "NSPrintOperation must not run while blocking the main thread")

        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
        printInfo.jobDisposition = .spool
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .fit
        printInfo.isHorizontallyCentered = true
        printInfo.isVerticallyCentered = true
        if let printerName, let printer = NSPrinter(name: printerName) {
            printInfo.printer = printer
        }

        guard let operation = document.printOperation(
            for: printInfo,
            scalingMode: .pageScaleToFit,
            autoRotate: true
        ) else {
            throw PrintSpoolerError.printFailed("PDFKit print operation unavailable")
        }
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.jobTitle = "Clever Scorecard"

        var ok = false
        let lock = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            ok = operation.run()
            lock.signal()
        }
        if lock.wait(timeout: .now() + 30) == .timedOut {
            throw PrintSpoolerError.timedOut
        }
        if !ok {
            throw PrintSpoolerError.printFailed("NSPrintOperation failed")
        }
        _ = copies

        guard let printerName, !printerName.isEmpty else {
            throw PrintSpoolerError.printFailed(
                "Print submitted without a printer name; cannot verify completion"
            )
        }
        try waitForPrinterQueueSuccess(printerName: printerName, timeout: cupsCompletionTimeout)
    }

    private func printWithLP(url: URL, printerName: String?, copies: Int) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lp")
        var args: [String] = ["-n", "\(max(1, copies))", "-o", "fit-to-page"]
        if let printerName, !printerName.isEmpty {
            args += ["-d", printerName]
        }
        args.append(url.path)
        process.arguments = args
        let err = Pipe()
        let out = Pipe()
        process.standardError = err
        process.standardOutput = out
        try process.run()

        let submitDeadline = Date().addingTimeInterval(45)
        while process.isRunning {
            if Date() > submitDeadline {
                process.terminate()
                throw PrintSpoolerError.timedOut
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        let stdout = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

        if process.terminationStatus != 0 {
            let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PrintSpoolerError.printFailed(message.isEmpty ? "lp failed" : message)
        }

        // lp prints: "request id is Canon_MF4700_Series-42 (1 file(s))"
        guard let jobId = Self.parseCupsJobId(from: stdout) else {
            throw PrintSpoolerError.printFailed(
                "lp did not return a CUPS job id; refusing to mark print completed"
            )
        }
        try waitForCupsJobSuccess(jobId: jobId, printerName: printerName, timeout: cupsCompletionTimeout)
    }

    static func parseCupsJobId(from lpOutput: String) -> String? {
        // request id is Printer_Name-123 (1 file(s))
        let pattern = #"request id is\s+(\S+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(lpOutput.startIndex..<lpOutput.endIndex, in: lpOutput)
        guard let match = regex.firstMatch(in: lpOutput, options: [], range: range),
              match.numberOfRanges >= 2,
              let jobRange = Range(match.range(at: 1), in: lpOutput)
        else {
            return nil
        }
        return String(lpOutput[jobRange])
    }

    private func waitForCupsJobSuccess(jobId: String, printerName: String?, timeout: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(timeout)
        var sawActive = false

        while Date() < deadline {
            if let printerName, !printerName.isEmpty {
                try ensurePrinterReady(printerName: printerName)
            }
            if let failure = cupsJobFailureMessage(jobId: jobId, which: "not-completed") {
                throw PrintSpoolerError.printFailed(failure)
            }
            if cupsJobIsActive(jobId: jobId) {
                sawActive = true
                Thread.sleep(forTimeInterval: 0.5)
                continue
            }

            // Job left the active queue — only succeed with a clean completion record.
            if let failure = cupsJobFailureMessage(jobId: jobId, which: "completed") {
                throw PrintSpoolerError.printFailed(failure)
            }
            if cupsJobAppearsCompletedSuccessfully(jobId: jobId) {
                return
            }

            // Brief grace period: completed history can lag a moment after leave-active.
            let graceDeadline = Date().addingTimeInterval(3)
            while Date() < graceDeadline && Date() < deadline {
                if let failure = cupsJobFailureMessage(jobId: jobId, which: "completed") {
                    throw PrintSpoolerError.printFailed(failure)
                }
                if cupsJobAppearsCompletedSuccessfully(jobId: jobId) {
                    return
                }
                Thread.sleep(forTimeInterval: 0.25)
            }

            if sawActive {
                throw PrintSpoolerError.printFailed(
                    "CUPS job \(jobId) left the queue without a successful completion record (printer may be offline)"
                )
            }
            throw PrintSpoolerError.printFailed(
                "CUPS job \(jobId) never became active and did not complete successfully (printer may be offline)"
            )
        }
        throw PrintSpoolerError.timedOut
    }

    private func waitForPrinterQueueSuccess(printerName: String, timeout: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(timeout)
        let appearDeadline = Date().addingTimeInterval(30)
        var sawActiveJob = false

        while Date() < deadline {
            try ensurePrinterReady(printerName: printerName)
            let active = try runCommandCapture(
                "/usr/bin/lpstat",
                arguments: ["-o", printerName, "-W", "not-completed"]
            )
            let trimmed = active.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                sawActiveJob = true
                if containsFailureKeywords(trimmed) {
                    throw PrintSpoolerError.printFailed(
                        "Printer '\(printerName)' reported a print error: \(trimmed)"
                    )
                }
                Thread.sleep(forTimeInterval: 0.5)
                continue
            }

            if sawActiveJob {
                // Queue drained after we saw work — still verify printer stayed healthy.
                try ensurePrinterReady(printerName: printerName)
                return
            }

            if Date() >= appearDeadline {
                throw PrintSpoolerError.printFailed(
                    "No CUPS job appeared for printer '\(printerName)' (is the printer connected?)"
                )
            }
            Thread.sleep(forTimeInterval: 0.5)
        }

        throw PrintSpoolerError.timedOut
    }

    /// Map the picker label onto the CUPS queue, and refuse to print when that queue is offline.
    private func resolvedQueue(printerName: String?) throws -> String? {
        let requested = printerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let details = PrinterService.details(forDisplayName: requested) else {
            return requested.isEmpty ? nil : requested
        }
        if !details.isOnline {
            throw PrintSpoolerError.printFailed(
                "Printer '\(details.model)' is \(details.statusLabel.lowercased()). The job was not printed."
            )
        }
        return details.queueName
    }

    private func ensurePrinterReady(printerName: String) throws {
        if printerName.isEmpty { return }
        if let details = PrinterService.details(forDisplayName: printerName) {
            if !details.isOnline {
                throw PrintSpoolerError.printFailed(
                    "Printer '\(details.model)' is \(details.statusLabel.lowercased()). The job was not printed."
                )
            }
            if !details.isEnabled {
                throw PrintSpoolerError.printFailed(
                    "Printer '\(details.model)' is disabled — check System Settings → Printers"
                )
            }
            return
        }

        let accepting = try runCommandCapture(
            "/usr/bin/lpstat",
            arguments: ["-a", printerName]
        ).lowercased()
        if accepting.contains("not accepting") {
            throw PrintSpoolerError.printFailed(
                "Printer '\(printerName)' is not accepting jobs"
            )
        }

        let status = try runCommandCapture(
            "/usr/bin/lpstat",
            arguments: ["-p", printerName, "-l"]
        )
        let lower = status.lowercased()
        if lower.contains("disabled") || lower.contains("paused") {
            throw PrintSpoolerError.printFailed(
                "Printer '\(printerName)' is disabled/paused — check System Settings → Printers"
            )
        }
        let offlineSignals = [
            "offline",
            "unable to locate",
            "unable to connect",
            "does not exist",
            "not connected",
            "printer not connected",
            "cannot write to",
        ]
        for signal in offlineSignals {
            if lower.contains(signal) {
                throw PrintSpoolerError.printFailed(
                    "Printer '\(printerName)' looks offline/disconnected: \(status.trimmingCharacters(in: .whitespacesAndNewlines))"
                )
            }
        }
        if status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw PrintSpoolerError.printFailed(
                "Printer '\(printerName)' was not found by CUPS"
            )
        }
    }

    private func cupsJobIsActive(jobId: String) -> Bool {
        let output = (try? runCommandCapture(
            "/usr/bin/lpstat",
            arguments: ["-W", "not-completed"]
        )) ?? ""
        return output.split(whereSeparator: \.isNewline).contains { line in
            line.split(whereSeparator: \.isWhitespace).first.map(String.init) == jobId
        }
    }

    private func cupsJobAppearsCompletedSuccessfully(jobId: String) -> Bool {
        let output = (try? runCommandCapture(
            "/usr/bin/lpstat",
            arguments: ["-l", "-W", "completed"]
        )) ?? ""
        guard let block = jobBlock(in: output, jobId: jobId) else {
            return false
        }
        return !containsFailureKeywords(block)
    }

    private func cupsJobFailureMessage(jobId: String, which: String) -> String? {
        let output = (try? runCommandCapture(
            "/usr/bin/lpstat",
            arguments: ["-l", "-W", which]
        )) ?? ""
        guard let block = jobBlock(in: output, jobId: jobId) else {
            return nil
        }
        if containsFailureKeywords(block) {
            return "CUPS job \(jobId) failed: \(block.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        return nil
    }

    private func jobBlock(in output: String, jobId: String) -> String? {
        let blocks = output.components(separatedBy: "\n\n")
        return blocks.first(where: {
            $0.split(whereSeparator: \.isNewline).first?
                .split(whereSeparator: \.isWhitespace).first
                .map(String.init) == jobId
                || $0.contains(jobId)
        })
    }

    private func containsFailureKeywords(_ text: String) -> Bool {
        let lower = text.lowercased()
        let keywords = [
            "canceled", "cancelled", "aborted", "abort",
            "stopped", "held", "filter failed",
            "backend failed", "unable to", "offline",
            "not connected", "permission denied",
            "waiting for printer to become available",
            // Prefer specific phrases over bare "error" to avoid false positives.
            "job-aborted", "job-canceled", "completed-with-errors",
            "print failure", "printer error",
        ]
        return keywords.contains { lower.contains($0) }
    }

    @discardableResult
    private func runCommandCapture(_ launchPath: String, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw PrintSpoolerError.commandFailed(
                "Failed to run \(launchPath): \(error.localizedDescription)"
            )
        }
        let stdout = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        // lpstat returns non-zero for unknown printers; surface that instead of "idle".
        if process.terminationStatus != 0 {
            let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if message.isEmpty && stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw PrintSpoolerError.commandFailed(
                    "\(launchPath) exited \(process.terminationStatus)"
                )
            }
        }
        return stdout.isEmpty ? stderr : stdout
    }
}
