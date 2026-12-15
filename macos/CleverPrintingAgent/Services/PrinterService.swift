import Foundation
import AppKit

struct PrinterDetails: Equatable {
    var queueName: String
    var model: String
    var queueState: String
    var isEnabled: Bool
    var isOnline: Bool
    var isSystemDefault: Bool
    var connection: String
    var location: String
    /// Human-readable alerts other than the online/offline badge (toner, paper, jam).
    var alerts: [String]

    var statusLabel: String {
        if !isEnabled { return "Disabled" }
        if alerts.contains("Connecting") { return "Connecting" }
        return isOnline ? "Online" : "Offline"
    }

    var alertSummary: String {
        alerts.filter { $0 != "Offline" && $0 != "Connecting" }.joined(separator: ", ")
    }
}

enum PrinterService {
    static func availablePrinters() -> [String] {
        NSPrinter.printerNames
    }

    /// CUPS status for the AppKit printer name, or the system default when `displayName` is empty.
    static func details(forDisplayName displayName: String) -> PrinterDetails? {
        let listed = CUPSProcess.run("/usr/bin/lpstat", arguments: ["-l", "-p"])
        let devices = CUPSProcess.run("/usr/bin/lpstat", arguments: ["-v"])
        let defaultDest = CUPSProcess.run("/usr/bin/lpstat", arguments: ["-d"])
        guard listed.code == 0 else { return nil }

        let printers = PrinterStatusParser.parse(
            lpstatLong: listed.stdout,
            devices: devices.stdout
        )
        let defaultQueue = PrinterStatusParser.defaultQueue(from: defaultDest.stdout)
        return PrinterStatusParser.match(
            displayName: displayName,
            printers: printers,
            defaultQueue: defaultQueue
        )
    }
}

enum CUPSProcess {
    static func run(_ path: String, arguments: [String]) -> (code: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            return (-1, "", error.localizedDescription)
        }

        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        process.waitUntilExit()
        group.wait()

        return (
            process.terminationStatus,
            String(data: outData, encoding: .utf8) ?? "",
            String(data: errData, encoding: .utf8) ?? ""
        )
    }
}

enum PrinterStatusParser {
    static func parse(lpstatLong: String, devices: String) -> [PrinterDetails] {
        let deviceByQueue = deviceURIs(from: devices)
        var printers: [PrinterDetails] = []
        var current: RawPrinter?

        func finish() {
            guard let current else { return }
            printers.append(makeDetails(current, deviceURI: deviceByQueue[current.queueName] ?? ""))
        }

        for line in lpstatLong.split(separator: "\n", omittingEmptySubsequences: false) {
            let raw = String(line)
            if raw.hasPrefix("printer ") {
                finish()
                current = parseHeader(raw)
                continue
            }
            guard current != nil else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = String(trimmed[..<colon]).lowercased()
            let value = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "description":
                current?.model = value
            case "alerts":
                current?.alerts = value.split(separator: " ").map(String.init)
            case "location":
                current?.location = value
            case "connection":
                current?.connection = value
            default:
                break
            }
        }
        finish()
        return printers
    }

    static func defaultQueue(from lpstatDefault: String) -> String? {
        let prefix = "system default destination:"
        for line in lpstatDefault.split(separator: "\n") {
            let text = String(line)
            guard let range = text.range(of: prefix, options: .caseInsensitive) else { continue }
            let value = text[range.upperBound...].trimmingCharacters(in: .whitespaces)
            return value.isEmpty ? nil : value
        }
        return nil
    }

    static func match(displayName: String, printers: [PrinterDetails], defaultQueue: String?) -> PrinterDetails? {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            guard let queue = defaultQueue,
                  var match = printers.first(where: { $0.queueName == queue }) ?? printers.first
            else { return nil }
            match.isSystemDefault = true
            return match
        }

        if var exact = printers.first(where: {
            $0.queueName == name || $0.model.caseInsensitiveCompare(name) == .orderedSame
        }) {
            exact.isSystemDefault = exact.queueName == defaultQueue && name.isEmpty
            return exact
        }

        let underscored = name.replacingOccurrences(of: " ", with: "_")
        guard var fallback = printers.first(where: {
            $0.queueName.caseInsensitiveCompare(underscored) == .orderedSame
        }) else { return nil }
        fallback.isSystemDefault = false
        return fallback
    }

    private struct RawPrinter {
        var queueName: String
        var queueState: String
        var isEnabled: Bool
        var model: String = ""
        var alerts: [String] = []
        var location: String = ""
        var connection: String = ""
    }

    private static func parseHeader(_ line: String) -> RawPrinter? {
        let rest = line.dropFirst("printer ".count)
        guard let space = rest.firstIndex(of: " ") else { return nil }
        let queue = String(rest[..<space])
        let status = String(rest[rest.index(after: space)...]).lowercased()
        let enabled = !status.contains("disabled")
        let state: String
        if status.contains("printing") {
            state = "Printing"
        } else if status.contains("idle") {
            state = "Idle"
        } else if !enabled {
            state = "Disabled"
        } else {
            state = "Unknown"
        }
        return RawPrinter(queueName: queue, queueState: state, isEnabled: enabled)
    }

    private static func makeDetails(_ raw: RawPrinter, deviceURI: String) -> PrinterDetails {
        let humanAlerts = raw.alerts.compactMap(humanizeAlert)
        let uniqueAlerts = uniquePreservingOrder(humanAlerts)
        let offline = !raw.isEnabled || raw.alerts.contains(where: {
            let token = $0.lowercased()
            return token.contains("offline") || token == "connecting-to-device"
        })
        return PrinterDetails(
            queueName: raw.queueName,
            model: raw.model.isEmpty ? raw.queueName : raw.model,
            queueState: raw.queueState,
            isEnabled: raw.isEnabled,
            isOnline: !offline,
            isSystemDefault: false,
            connection: connectionLabel(uri: deviceURI, fallback: raw.connection),
            location: raw.location,
            alerts: uniqueAlerts
        )
    }

    private static func deviceURIs(from listing: String) -> [String: String] {
        var map: [String: String] = [:]
        for line in listing.split(separator: "\n") {
            let text = String(line)
            let prefix = "device for "
            guard text.hasPrefix(prefix) else { continue }
            let remainder = text.dropFirst(prefix.count)
            guard let separator = remainder.range(of: ": ") else { continue }
            let queue = String(remainder[..<separator.lowerBound])
            let uri = String(remainder[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
            map[queue] = uri
        }
        return map
    }

    private static func connectionLabel(uri: String, fallback: String) -> String {
        let lower = uri.lowercased()
        if lower.hasPrefix("usb:") { return "USB" }
        if lower.hasPrefix("dnssd:") || lower.hasPrefix("ipp:") || lower.hasPrefix("ipps:")
            || lower.hasPrefix("socket:") || lower.hasPrefix("lpd:")
            || lower.hasPrefix("http:") || lower.hasPrefix("https:") {
            return "Network"
        }
        if fallback.isEmpty { return "Unknown" }
        return fallback.prefix(1).uppercased() + fallback.dropFirst()
    }

    static func humanizeAlert(_ token: String) -> String? {
        let key = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key.isEmpty || key == "none" { return nil }
        switch key {
        case "offline-report", "offline-warning":
            return "Offline"
        case "marker-supply-low-warning", "toner-low-report", "toner-low-warning":
            return "Toner low"
        case "marker-supply-empty-warning", "marker-supply-empty-error", "toner-empty-report", "toner-empty-warning":
            return "Toner empty"
        case "media-empty-warning", "media-empty-error", "media-needed-warning", "media-needed-error":
            return "Out of paper"
        case "media-jam-warning", "media-jam-error":
            return "Paper jam"
        case "door-open-report", "door-open-warning", "cover-open-report", "cover-open-warning":
            return "Cover open"
        case "connecting-to-device":
            return "Connecting"
        case "paused":
            return "Paused"
        default:
            var words = key.replacingOccurrences(of: "-", with: " ")
            for suffix in [" report", " warning", " error"] where words.hasSuffix(suffix) {
                words.removeLast(suffix.count)
            }
            words = words.trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty else { return nil }
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    private static func uniquePreservingOrder(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values where seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }
}
