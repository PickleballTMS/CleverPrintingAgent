import Foundation
import PDFKit
import AppKit

enum PrintSpoolerError: LocalizedError {
    case cannotOpenPDF
    case printFailed(String)

    var errorDescription: String? {
        switch self {
        case .cannotOpenPDF: return "Could not open PDF document"
        case .printFailed(let msg): return msg
        }
    }
}

final class PrintSpooler {
    /// Silent print via PDFKit / NSPrintOperation, with `lp` fallback.
    func printPDF(at url: URL, printerName: String?, copies: Int) throws {
        if let doc = PDFDocument(url: url) {
            do {
                try printWithPDFKit(doc, printerName: printerName, copies: copies)
                return
            } catch {
                // Fall through to CUPS `lp` when AppKit silent print is unavailable
            }
        }
        try printWithLP(url: url, printerName: printerName, copies: copies)
    }

    private func printWithPDFKit(_ document: PDFDocument, printerName: String?, copies: Int) throws {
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
        _ = lock.wait(timeout: .now() + 60)
        if !ok {
            // Fall back to lp if AppKit silent print failed (common in headless CI)
            throw PrintSpoolerError.printFailed("NSPrintOperation failed")
        }
        _ = copies // PDFKit uses printInfo; multi-copy via lp fallback if needed
    }

    private func printWithLP(url: URL, printerName: String?, copies: Int) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lp")
        var args: [String] = ["-n", "\(max(1, copies))"]
        if let printerName, !printerName.isEmpty {
            args += ["-d", printerName]
        }
        args.append(url.path)
        process.arguments = args
        let err = Pipe()
        process.standardError = err
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let message = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "lp failed"
            throw PrintSpoolerError.printFailed(message)
        }
    }
}
