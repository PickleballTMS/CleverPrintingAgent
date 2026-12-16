namespace CleverPrintingAgent.Models;

public sealed class AgentConfig
{
    public string ServerBaseUrl { get; set; } = "";
    public string ApiKey { get; set; } = "";
    public string DefaultPrinter { get; set; } = "";
    public int PollIntervalSeconds { get; set; } = 5;
    public int HeartbeatIntervalSeconds { get; set; } = 45;
    public string AgentVersion { get; set; } = "2.0.0";
}

public sealed class LocalPrintJob
{
    public string Id { get; set; } = "";
    public string ServerJobId { get; set; } = "";
    public string PdfUrl { get; set; } = "";
    public string Label { get; set; } = "";
    public string? TournamentId { get; set; }
    public string? TournamentName { get; set; }
    public string? TournamentUrl { get; set; }
    public string? EventId { get; set; }
    public string? BracketName { get; set; }
    public string? BracketUrl { get; set; }
    public string Status { get; set; } = "queued";
    public string? Error { get; set; }
}

public sealed class PendingServerJob
{
    public string Id { get; set; } = "";
    public string PdfUrl { get; set; } = "";
    public string? DivisionName { get; set; }
    public string? BracketName { get; set; }
    public string? MatchIdentifier { get; set; }
    public string? MatchId { get; set; }
    public string? TournamentId { get; set; }
    public string? TournamentName { get; set; }
    public string? EventId { get; set; }
}

public static class JobLinkBuilder
{
    public static string NormalizeBase(string serverBaseUrl)
    {
        var baseUrl = (serverBaseUrl ?? "").Trim().TrimEnd('/');
        if (baseUrl.EndsWith("/api", StringComparison.OrdinalIgnoreCase))
        {
            baseUrl = baseUrl[..^4].TrimEnd('/');
        }
        return baseUrl;
    }

    public static string? TournamentUrl(string serverBaseUrl, string? tournamentId)
    {
        if (string.IsNullOrWhiteSpace(tournamentId)) return null;
        var baseUrl = NormalizeBase(serverBaseUrl);
        if (string.IsNullOrWhiteSpace(baseUrl)) return null;
        return $"{baseUrl}/command/tournament/{tournamentId}/dashboard";
    }

    public static string? BracketUrl(string serverBaseUrl, string? tournamentId, string? eventId)
    {
        if (string.IsNullOrWhiteSpace(tournamentId) || string.IsNullOrWhiteSpace(eventId)) return null;
        var baseUrl = NormalizeBase(serverBaseUrl);
        if (string.IsNullOrWhiteSpace(baseUrl)) return null;
        return $"{baseUrl}/command/tournament/{tournamentId}/brackets?divisionId={eventId}";
    }
}
