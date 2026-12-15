import Foundation
import PDFKit
import AppKit

enum PrintSpoolerError: LocalizedError {
    case cannotOpenPDF
    case printFailed(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .cannotOpenPDF: return "Could not open PDF document"
        case .printFailed(let msg): return msg
        case .timedOut:
            return "Timed out waiting for the printer to finish the CUPS job"
        }
    }
}

final class PrintSpooler {
    /// How long to wait for the physical printer / CUPS job to leave the active queue.
    private let cupsCompletionTimeout: TimeInterval = 5 * 60

    /// Silent print for tournament scorecards.
    /// Prefers CUPS `lp`, then waits until that CUPS job is no longer active so
    /// COMPLETED means the printer finished (or CUPS discarded/failed the job),
    /// not merely that the file was accepted into the queue.
    func printPDF(at url: URL, printerName: String?, copies: Int) throws {
        do {
            try printWithLP(url: url, printerName: printerName, copies: copies)
            return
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

        // Best-effort: wait for any active jobs on this printer to drain.
        if let printerName, !printerName.isEmpty {
            try waitForPrinterQueueIdle(printerName: printerName, timeout: cupsCompletionTimeout)
        }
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
        if let jobId = Self.parseCupsJobId(from: stdout) {
            try waitForCupsJob(jobId: jobId, timeout: cupsCompletionTimeout)
        } else if let printerName, !printerName.isEmpty {
            try waitForPrinterQueueIdle(printerName: printerName, timeout: cupsCompletionTimeout)
        }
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

    private func waitForCupsJob(jobId: String, timeout: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let failure = cupsJobFailureMessage(jobId: jobId) {
                throw PrintSpoolerError.printFailed(failure)
            }
            if !cupsJobIsActive(jobId: jobId) {
                return
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw PrintSpoolerError.timedOut
    }

    private func waitForPrinterQueueIdle(printerName: String, timeout: TimeInterval) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let active = runCommandCapture(
                "/usr/bin/lpstat",
                arguments: ["-o", printerName, "-W", "not-completed"]
            )
            if active.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw PrintSpoolerError.timedOut
    }

    private func cupsJobIsActive(jobId: String) -> Bool {
        let output = runCommandCapture(
            "/usr/bin/lpstat",
            arguments: ["-W", "not-completed"]
        )
        return output.split(whereSeparator: \.isNewline).contains { line in
            line.split(whereSeparator: \.isWhitespace).first.map(String.init) == jobId
        }
    }

    private func cupsJobFailureMessage(jobId: String) -> String? {
        // Long form can include "held", "stopped", "canceled", or filter/backend errors.
        let output = runCommandCapture(
            "/usr/bin/lpstat",
            arguments: ["-l", "-W", "not-completed"]
        )
        let blocks = output.components(separatedBy: "\n\n")
        for block in blocks where block.contains(jobId) {
            let lower = block.lowercased()
            if lower.contains("canceled") || lower.contains("cancelled") {
                return "CUPS job \(jobId) was canceled"
            }
            if lower.contains("stopped") || lower.contains("held") {
                return "CUPS job \(jobId) is stopped/held — check the printer"
            }
            if lower.contains("error") || lower.contains("abort") {
                return "CUPS job \(jobId) failed: \(block.trimmingCharacters(in: .whitespacesAndNewlines))"
            }
        }
        return nil
    }

    @discardableResult
    private func runCommandCapture(_ launchPath: String, arguments: [String]) -> String {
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
            return ""
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
