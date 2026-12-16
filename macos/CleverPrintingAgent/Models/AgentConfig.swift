import Foundation

struct AgentConfig: Codable, Equatable {
    var serverBaseUrl: String
    var apiKey: String
    var defaultPrinter: String
    var pollIntervalSeconds: Int
    var heartbeatIntervalSeconds: Int
    var agentVersion: String

    static let `default` = AgentConfig(
        serverBaseUrl: "",
        apiKey: "",
        defaultPrinter: "",
        pollIntervalSeconds: 5,
        heartbeatIntervalSeconds: 45,
        agentVersion: "2.0.0"
    )
}

enum LocalJobStatus: String, Codable {
    case queued
    case printing
    case completed
    case failed
}

struct LocalPrintJob: Identifiable, Equatable {
    let id: String
    let serverJobId: String
    let pdfUrl: String
    let label: String
    let tournamentId: String?
    let tournamentName: String?
    let tournamentUrl: String?
    let eventId: String?
    let bracketName: String?
    let bracketUrl: String?
    var status: LocalJobStatus
    var error: String?
    let createdAt: Date
}

struct PendingServerJob: Decodable {
    let id: String
    let pdfUrl: String
    let divisionName: String?
    let bracketName: String?
    let matchIdentifier: String?
    let matchId: String?
    let tournamentId: String?
    let tournamentName: String?
    let eventId: String?
}

enum JobLinkBuilder {
    static func normalizeBase(_ serverBaseUrl: String) -> String {
        var base = serverBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") {
            base.removeLast()
        }
        // Strip trailing /api so web command-center paths resolve on the site origin.
        if base.lowercased().hasSuffix("/api") {
            base = String(base.dropLast(4))
        }
        return base
    }

    static func tournamentURL(serverBaseUrl: String, tournamentId: String?) -> String? {
        guard let tournamentId, !tournamentId.isEmpty else { return nil }
        let base = normalizeBase(serverBaseUrl)
        guard !base.isEmpty else { return nil }
        return "\(base)/command/tournament/\(tournamentId)/dashboard"
    }

    static func bracketURL(serverBaseUrl: String, tournamentId: String?, eventId: String?) -> String? {
        guard let tournamentId, !tournamentId.isEmpty,
              let eventId, !eventId.isEmpty
        else { return nil }
        let base = normalizeBase(serverBaseUrl)
        guard !base.isEmpty else { return nil }
        return "\(base)/command/tournament/\(tournamentId)/brackets?divisionId=\(eventId)"
    }
}
