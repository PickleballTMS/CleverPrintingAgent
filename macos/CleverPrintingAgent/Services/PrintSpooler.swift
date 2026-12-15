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
        case .timedOut: return "Print timed out waiting for the printer/CUPS"
        }
    }
}

final class PrintSpooler {
    /// Silent print for tournament scorecards.
    /// Prefers CUPS `lp` (reliable from agent threads). PDFKit is a fallback only
    /// when called off the main thread — never block the UI with NSPrintOperation.
    func printPDF(at url: URL, printerName: String?, copies: Int) throws {
        do {
            try printWithLP(url: url, printerName: printerName, copies: copies)
            return
        } catch {
            // Fall through to PDFKit only when we can safely run AppKit off-main.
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
        process.standardError = err
        process.standardOutput = Pipe()
        try process.run()

        let deadline = Date().addingTimeInterval(45)
        while process.isRunning {
            if Date() > deadline {
                process.terminate()
                throw PrintSpoolerError.timedOut
            }
            Thread.sleep(forTimeInterval: 0.1)
        }

        if process.terminationStatus != 0 {
            let message = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "lp failed"
            throw PrintSpoolerError.printFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
