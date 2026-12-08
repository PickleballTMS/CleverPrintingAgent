import Foundation
import AppKit

enum PrinterService {
    static func availablePrinters() -> [String] {
        NSPrinter.printerNames
    }
}
