using System.Collections.ObjectModel;
using System.Windows;
using CleverPrintingAgent.Models;
using CleverPrintingAgent.Services;

namespace CleverPrintingAgent;

public partial class MainWindow : Window
{
    private readonly ConfigStore _configStore = new();
    private readonly TmsClient _client = new();
    private readonly PrintSpooler _spooler = new();
    private readonly ObservableCollection<LocalPrintJob> _jobs = new();
    private AgentConfig _config;
    private CancellationTokenSource? _cts;
    private readonly HashSet<string> _inFlight = new();

    public MainWindow()
    {
        InitializeComponent();
        _config = _configStore.Load();
        ServerUrlBox.Text = _config.ServerBaseUrl;
        ApiKeyBox.Password = _config.ApiKey;
        JobsGrid.ItemsSource = _jobs;
        ReloadPrinters();
        if (!string.IsNullOrWhiteSpace(_config.ServerBaseUrl) &&
            !string.IsNullOrWhiteSpace(_config.ApiKey))
        {
            StartAgent();
        }
    }

    private void ReloadPrinters()
    {
        PrinterBox.Items.Clear();
        PrinterBox.Items.Add("(System default)");
        foreach (var name in PrinterService.GetPrinterNames())
        {
            PrinterBox.Items.Add(name);
        }
        if (!string.IsNullOrWhiteSpace(_config.DefaultPrinter) &&
            PrinterBox.Items.Contains(_config.DefaultPrinter))
        {
            PrinterBox.SelectedItem = _config.DefaultPrinter;
        }
        else
        {
            PrinterBox.SelectedIndex = 0;
        }
    }

    private void Save_Click(object sender, RoutedEventArgs e)
    {
        ApplyUiToConfig();
        _configStore.Save(_config);
        StatusText.Text = "Settings saved";
    }

    private void Start_Click(object sender, RoutedEventArgs e) => StartAgent();

    private void Stop_Click(object sender, RoutedEventArgs e) => StopAgent();

    private void ApplyUiToConfig()
    {
        _config.ServerBaseUrl = ServerUrlBox.Text.Trim();
        _config.ApiKey = ApiKeyBox.Password.Trim();
        _config.DefaultPrinter = PrinterBox.SelectedIndex <= 0
            ? string.Empty
            : PrinterBox.SelectedItem?.ToString() ?? string.Empty;
    }

    private void StartAgent()
    {
        ApplyUiToConfig();
        if (string.IsNullOrWhiteSpace(_config.ServerBaseUrl) ||
            string.IsNullOrWhiteSpace(_config.ApiKey))
        {
            ErrorText.Text = "Set server URL and API key first.";
            return;
        }

        _configStore.Save(_config);
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        StartButton.IsEnabled = false;
        StopButton.IsEnabled = true;
        ErrorText.Text = string.Empty;
        StatusText.Text = "Starting";
        _ = RunLoopsAsync(_cts.Token);
    }

    private void StopAgent()
    {
        _cts?.Cancel();
        StartButton.IsEnabled = true;
        StopButton.IsEnabled = false;
        StatusText.Text = "Stopped";
        _ = _client.SendHeartbeatAsync(_config, "offline");
    }

    private async Task RunLoopsAsync(CancellationToken token)
    {
        var poll = PollLoopAsync(token);
        var heartbeat = HeartbeatLoopAsync(token);
        await Task.WhenAll(poll, heartbeat);
    }

    private async Task HeartbeatLoopAsync(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            try
            {
                await _client.SendHeartbeatAsync(_config, "online", token);
                Dispatcher.Invoke(() =>
                {
                    if (StatusText.Text.StartsWith("Poll", StringComparison.OrdinalIgnoreCase) == false)
                    {
                        StatusText.Text = "Online";
                    }
                    ErrorText.Text = string.Empty;
                });
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                Dispatcher.Invoke(() =>
                {
                    StatusText.Text = "Heartbeat error";
                    ErrorText.Text = ex.Message;
                });
            }

            try
            {
                await Task.Delay(TimeSpan.FromSeconds(Math.Max(15, _config.HeartbeatIntervalSeconds)), token);
            }
            catch (OperationCanceledException)
            {
                break;
            }
        }
    }

    private async Task PollLoopAsync(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            try
            {
                var remoteJobs = await _client.FetchPendingJobsAsync(_config, token);
                Dispatcher.Invoke(() => StatusText.Text = $"Online ({remoteJobs.Count} pending)");

                foreach (var remote in remoteJobs)
                {
                    if (_inFlight.Contains(remote.Id) ||
                        _jobs.Any(j => j.ServerJobId == remote.Id && j.Status != "failed"))
                    {
                        continue;
                    }

                    _inFlight.Add(remote.Id);
                    var local = new LocalPrintJob
                    {
                        Id = Guid.NewGuid().ToString("N"),
                        ServerJobId = remote.Id,
                        PdfUrl = remote.PdfUrl,
                        Label = remote.MatchIdentifier ?? remote.DivisionName ?? remote.Id,
                        Status = "queued",
                    };
                    Dispatcher.Invoke(() => _jobs.Insert(0, local));
                    _ = ProcessJobAsync(local, token);
                }
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                Dispatcher.Invoke(() =>
                {
                    StatusText.Text = "Poll error";
                    ErrorText.Text = ex.Message;
                });
            }

            try
            {
                await Task.Delay(TimeSpan.FromSeconds(Math.Max(2, _config.PollIntervalSeconds)), token);
            }
            catch (OperationCanceledException)
            {
                break;
            }
        }
    }

    private async Task ProcessJobAsync(LocalPrintJob job, CancellationToken token)
    {
        try
        {
            UpdateJob(job.Id, j => j.Status = "printing");
            var pdfPath = await _client.DownloadPdfAsync(job.PdfUrl, token);
            await _spooler.PrintPdfAsync(
                pdfPath,
                string.IsNullOrWhiteSpace(_config.DefaultPrinter) ? null : _config.DefaultPrinter,
                token);
            try { File.Delete(pdfPath); } catch { /* ignore */ }
            UpdateJob(job.Id, j => j.Status = "completed");
            await _client.UpdateJobStatusAsync(_config, job.ServerJobId, "printed", null, token);
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            UpdateJob(job.Id, j =>
            {
                j.Status = "failed";
                j.Error = ex.Message;
            });
            try
            {
                await _client.UpdateJobStatusAsync(_config, job.ServerJobId, "failed", ex.Message, token);
            }
            catch { /* ignore */ }
            Dispatcher.Invoke(() => ErrorText.Text = ex.Message);
        }
        finally
        {
            _inFlight.Remove(job.ServerJobId);
        }
    }

    private void UpdateJob(string id, Action<LocalPrintJob> mutate)
    {
        Dispatcher.Invoke(() =>
        {
            var job = _jobs.FirstOrDefault(j => j.Id == id);
            if (job is null) return;
            mutate(job);
            JobsGrid.Items.Refresh();
        });
    }

    protected override void OnClosed(EventArgs e)
    {
        StopAgent();
        base.OnClosed(e);
    }
}
