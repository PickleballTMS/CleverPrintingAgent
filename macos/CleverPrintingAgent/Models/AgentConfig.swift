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
    var status: LocalJobStatus
    var error: String?
    let createdAt: Date
}

struct PendingServerJob: Decodable {
    let id: String
    let pdfUrl: String
    let divisionName: String?
    let matchIdentifier: String?
    let matchId: String?
}
