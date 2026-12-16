using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using CleverPrintingAgent.Models;

namespace CleverPrintingAgent.Services;

public sealed class TmsClient
{
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNameCaseInsensitive = true,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    private readonly HttpClient _http = new()
    {
        Timeout = TimeSpan.FromSeconds(30),
    };

    public async Task<IReadOnlyList<PendingServerJob>> FetchPendingJobsAsync(
        AgentConfig config,
        CancellationToken token = default)
    {
        using var req = CreateRequest(config, HttpMethod.Get, "/api/command-center/printing/pending-jobs?limit=10");
        using var res = await _http.SendAsync(req, token);
        var body = await res.Content.ReadAsStringAsync(token);
        if (!res.IsSuccessStatusCode)
        {
            throw new InvalidOperationException(
                DescribeHttpFailure((int)res.StatusCode, body, req.RequestUri?.ToString() ?? ""));
        }

        var parsed = JsonSerializer.Deserialize<PendingJobsResponse>(body, JsonOptions)
                     ?? new PendingJobsResponse();
        return parsed.Jobs;
    }

    public async Task UpdateJobStatusAsync(
        AgentConfig config,
        string jobId,
        string status,
        string? errorMessage,
        CancellationToken token = default)
    {
        var payload = new Dictionary<string, string> { ["status"] = status };
        if (status == "failed" && !string.IsNullOrWhiteSpace(errorMessage))
        {
            payload["errorMessage"] = errorMessage;
        }

        using var req = CreateRequest(
            config,
            HttpMethod.Post,
            $"/api/command-center/printing/jobs/{jobId}/status",
            payload);
        using var res = await _http.SendAsync(req, token);
        if (!res.IsSuccessStatusCode)
        {
            var body = await res.Content.ReadAsStringAsync(token);
            throw new InvalidOperationException(
                DescribeHttpFailure((int)res.StatusCode, body, req.RequestUri?.ToString() ?? ""));
        }
    }

    public async Task SendHeartbeatAsync(
        AgentConfig config,
        string status,
        CancellationToken token = default)
    {
        var payload = new Dictionary<string, string>
        {
            ["hostname"] = Environment.MachineName,
            ["agentVersion"] = config.AgentVersion,
            ["status"] = status,
        };
        using var req = CreateRequest(
            config,
            HttpMethod.Post,
            "/api/command-center/printing/heartbeat",
            payload);
        using var res = await _http.SendAsync(req, token);
        if (!res.IsSuccessStatusCode)
        {
            var body = await res.Content.ReadAsStringAsync(token);
            throw new InvalidOperationException(
                DescribeHttpFailure((int)res.StatusCode, body, req.RequestUri?.ToString() ?? ""));
        }
    }

    public async Task<string> DownloadPdfAsync(string pdfUrl, CancellationToken token = default)
    {
        using var res = await _http.GetAsync(pdfUrl, token);
        res.EnsureSuccessStatusCode();
        var bytes = await res.Content.ReadAsByteArrayAsync(token);
        if (bytes.Length < 5 ||
            bytes[0] != (byte)'%' ||
            bytes[1] != (byte)'P' ||
            bytes[2] != (byte)'D' ||
            bytes[3] != (byte)'F')
        {
            var snippet = Encoding.UTF8.GetString(bytes, 0, Math.Min(bytes.Length, 120))
                .Replace('\n', ' ');
            throw new InvalidOperationException(
                $"Download was not a PDF (got {bytes.Length} bytes). Check the Server URL / job link. Starts with: {snippet}");
        }

        var path = Path.Combine(Path.GetTempPath(), $"clever-print-{Guid.NewGuid():N}.pdf");
        await File.WriteAllBytesAsync(path, bytes, token);
        return path;
    }

    private static HttpRequestMessage CreateRequest(
        AgentConfig config,
        HttpMethod method,
        string path,
        object? jsonBody = null)
    {
        var baseUrl = config.ServerBaseUrl.Trim().TrimEnd('/');
        if (string.IsNullOrWhiteSpace(baseUrl))
        {
            throw new InvalidOperationException("Server base URL is not configured");
        }

        var req = new HttpRequestMessage(method, baseUrl + path);
        req.Headers.UserAgent.ParseAdd($"CleverPrintingAgent/{config.AgentVersion}");
        req.Headers.Accept.ParseAdd("application/json");
        var key = config.ApiKey.Trim();
        req.Headers.TryAddWithoutValidation("X-API-Key", key);
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
        if (jsonBody is not null)
        {
            req.Content = new StringContent(
                JsonSerializer.Serialize(jsonBody, JsonOptions),
                Encoding.UTF8,
                "application/json");
        }
        return req;
    }

    public static string DescribeHttpFailure(int statusCode, string body, string url)
    {
        var lower = body.ToLowerInvariant();
        if ((statusCode is 403 or 503) &&
            (lower.Contains("just a moment") || lower.Contains("cloudflare") || lower.Contains("challenge-platform")))
        {
            return $"Cloudflare blocked this request (bot challenge). Allowlist print agent API paths or use an API origin that skips the challenge. Tried: {url}";
        }
        if (body.TrimStart().StartsWith("<", StringComparison.Ordinal))
        {
            return $"Server returned HTML instead of JSON (HTTP {statusCode}). Check Server URL. Tried: {url}";
        }
        var snippet = body.Replace('\n', ' ');
        if (snippet.Length > 240) snippet = snippet[..240];
        return $"HTTP {statusCode}: {snippet}";
    }

    private sealed class PendingJobsResponse
    {
        public List<PendingServerJob> Jobs { get; set; } = new();
    }
}
