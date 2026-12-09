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
        let baseString = Self.normalizeBaseURL(config.serverBaseUrl)
        guard let base = URL(string: baseString) else {
            throw TMSClientError.invalidURL
        }
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL else {
            throw TMSClientError.invalidURL
        }

        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw TMSClientError.badStatus(
                401,
                "API key is empty in the agent. Paste the full key (pk_live_...), click outside the field, then Save/Test. If you only have a truncated prefix from Command Center, click Regenerate there and copy the full key once."
            )
        }
        if key.hasSuffix("...") || key.count < 40 || !key.hasPrefix("pk_live_") {
            throw TMSClientError.badStatus(
                401,
                "That does not look like a full print API key. In Command Center → Printing, click Regenerate, copy the complete pk_live_... key (not the truncated prefix), then paste it here."
            )
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("CleverPrintingAgent/\(config.agentVersion)", forHTTPHeaderField: "User-Agent")
        // localtunnel (loca.lt) interstitial bypass when testing via public tunnels
        request.setValue("true", forHTTPHeaderField: "Bypass-Tunnel-Reminder")
        // Send several header names; some proxies strip Authorization
        request.setValue(key, forHTTPHeaderField: "X-API-Key")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(key, forHTTPHeaderField: "api-key")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")

        if let jsonBody {
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody)
        }

        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        let body = String(data: data, encoding: .utf8) ?? ""

        if Self.looksLikeCloudflareChallenge(statusCode: code, body: body) {
            throw TMSClientError.badStatus(
                code,
                "Cloudflare blocked this request (bot challenge HTML). Use your API origin if different, or allowlist print agent paths (/api/command-center/printing/*, /api/print-jobs/*) in Cloudflare. Tried: \(url.absoluteString)"
            )
        }

        guard (200..<300).contains(code) else {
            let snippet = body
                .replacingOccurrences(of: "\n", with: " ")
                .prefix(240)
            throw TMSClientError.badStatus(code, String(snippet))
        }
        if T.self == EmptyResponse.self {
            return EmptyResponse() as! T
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            if body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
                throw TMSClientError.badStatus(
                    code,
                    "Server returned HTML instead of JSON. Check the server URL points at the Nest API (path /api/...), not a marketing page. Tried: \(url.absoluteString)"
                )
            }
            throw TMSClientError.decode
        }
    }

    static func normalizeBaseURL(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value
    }

    static func looksLikeCloudflareChallenge(statusCode: Int, body: String) -> Bool {
        if statusCode == 403 || statusCode == 503 {
            let lower = body.lowercased()
            return lower.contains("just a moment")
                || lower.contains("cf-mitigated")
                || lower.contains("cloudflare")
                || lower.contains("challenge-platform")
        }
        return false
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
