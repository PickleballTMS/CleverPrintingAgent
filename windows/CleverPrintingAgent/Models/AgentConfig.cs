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
    public string Status { get; set; } = "queued";
    public string? Error { get; set; }
}

public sealed class PendingServerJob
{
    public string Id { get; set; } = "";
    public string PdfUrl { get; set; } = "";
    public string? DivisionName { get; set; }
    public string? MatchIdentifier { get; set; }
    public string? MatchId { get; set; }
}
