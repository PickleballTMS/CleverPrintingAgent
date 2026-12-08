import Foundation

enum TMSClientError: LocalizedError {
    case invalidURL
    case badStatus(Int, String)
    case decode

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid server URL"
        case .badStatus(let code, let body): return "HTTP \(code): \(body)"
        case .decode: return "Failed to decode server response"
        }
    }
}

final class TMSClient {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchPendingJobs(config: AgentConfig) async throws -> [PendingServerJob] {
        let response: PendingJobsResponse = try await request(
            config: config,
            path: "/api/command-center/printing/pending-jobs?limit=10",
            method: "GET"
        )
        return response.jobs
    }

    func updateJobStatus(
        config: AgentConfig,
        jobId: String,
        status: String,
        errorMessage: String?
    ) async throws {
        var body: [String: String] = ["status": status]
        if let errorMessage, status == "failed" {
            body["errorMessage"] = errorMessage
        }
        let _: EmptyResponse = try await request(
            config: config,
            path: "/api/command-center/printing/jobs/\(jobId)/status",
            method: "POST",
            jsonBody: body
        )
    }

    func sendHeartbeat(config: AgentConfig, status: String) async throws {
        let body: [String: String] = [
            "hostname": ProcessInfo.processInfo.hostName,
            "agentVersion": config.agentVersion,
            "status": status,
        ]
        let _: EmptyResponse = try await request(
            config: config,
            path: "/api/command-center/printing/heartbeat",
            method: "POST",
            jsonBody: body
        )
    }

    func downloadPDF(from urlString: String) async throws -> URL {
        guard let url = URL(string: urlString) else { throw TMSClientError.invalidURL }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw TMSClientError.badStatus((response as? HTTPURLResponse)?.statusCode ?? -1, "PDF download failed")
        }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("clever-print-\(UUID().uuidString).pdf")
        try data.write(to: temp, options: .atomic)
        return temp
    }

    /// Hits `/api/print-jobs/health` to verify server URL + API key.
    func testHealth(config: AgentConfig) async throws -> String {
        let response: HealthResponse = try await request(
            config: config,
            path: "/api/print-jobs/health",
            method: "GET"
        )
        return response.agentStatus ?? "ok"
    }

    private func request<T: Decodable>(
        config: AgentConfig,
        path: String,
        method: String,
        jsonBody: [String: String]? = nil
    ) async throws -> T {
        guard var base = URL(string: config.serverBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw TMSClientError.invalidURL
        }
        if base.path.hasSuffix("/") {
            base.deleteLastPathComponent()
        }
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL else {
            throw TMSClientError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("CleverPrintingAgent/\(config.agentVersion)", forHTTPHeaderField: "User-Agent")
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        request.setValue(key, forHTTPHeaderField: "X-API-Key")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        if let jsonBody {
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        }

        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw TMSClientError.badStatus(code, body)
        }
        if T.self == EmptyResponse.self {
            return EmptyResponse() as! T
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw TMSClientError.decode
        }
    }
}

private struct PendingJobsResponse: Decodable {
    let jobs: [PendingServerJob]
}

private struct HealthResponse: Decodable {
    let ok: Bool?
    let agentStatus: String?
}

private struct EmptyResponse: Decodable {
    init() {}
}
