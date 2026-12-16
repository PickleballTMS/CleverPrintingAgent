using System.Collections.ObjectModel;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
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
    private readonly DispatcherTimer _printerWatchTimer;
    private int _printerDetailsGeneration;
    private bool _reloadingPrinters;

    public MainWindow()
    {
        InitializeComponent();
        _config = _configStore.Load();
        ServerUrlBox.Text = _config.ServerBaseUrl;
        ApiKeyBox.Password = _config.ApiKey;
        JobsGrid.ItemsSource = _jobs;
        _printerWatchTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(8) };
        _printerWatchTimer.Tick += (_, _) => RefreshPrinterDetails();
        _printerWatchTimer.Start();
        ReloadPrinters();
        RefreshStatusUi();
        if (!string.IsNullOrWhiteSpace(_config.ServerBaseUrl) &&
            !string.IsNullOrWhiteSpace(_config.ApiKey))
        {
            StartAgent();
        }
    }

    private void ReloadPrinters()
    {
        _reloadingPrinters = true;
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
        _reloadingPrinters = false;
        RefreshStatusUi();
        RefreshPrinterDetails();
    }

    private void PrinterBox_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_reloadingPrinters)
        {
            return;
        }

        RefreshPrinterDetails();
    }

    private void RefreshPrinterDetails()
    {
        var generation = ++_printerDetailsGeneration;
        var selected = PrinterBox.SelectedIndex <= 0
            ? string.Empty
            : PrinterBox.SelectedItem?.ToString() ?? string.Empty;

        _ = Task.Run(() =>
        {
            PrinterDetails? details = null;
            try
            {
                details = PrinterService.GetDetails(selected);
            }
            catch
            {
                details = null;
            }

            if (Dispatcher.HasShutdownStarted)
            {
                return;
            }

            try
            {
                Dispatcher.Invoke(() =>
                {
                    if (generation != _printerDetailsGeneration)
                    {
                        return;
                    }

                    ApplyPrinterDetails(details);
                });
            }
            catch (InvalidOperationException)
            {
                // Window is closing.
            }
        });
    }

    private void ApplyPrinterDetails(PrinterDetails? details)
    {
        if (details is null)
        {
            PrinterDetailsPanel.Visibility = Visibility.Collapsed;
            PrinterDetailsError.Visibility = Visibility.Visible;
            return;
        }

        PrinterDetailsError.Visibility = Visibility.Collapsed;
        PrinterDetailsPanel.Visibility = Visibility.Visible;

        var color = details.StatusLabel switch
        {
            "Online" => Color.FromRgb(22, 163, 74),
            "Paused" => Color.FromRgb(217, 119, 6),
            _ => Color.FromRgb(220, 38, 38),
        };
        PrinterStatusDot.Fill = new SolidColorBrush(color);
        PrinterStatusText.Foreground = new SolidColorBrush(color);
        PrinterStatusText.Text = details.StatusLabel;
        PrinterDefaultHint.Visibility = details.IsSystemDefault ? Visibility.Visible : Visibility.Collapsed;

        PrinterQueueText.Text = details.QueueState;
        PrinterConnectionText.Text = details.Connection;
        PrinterLocationText.Text = details.Location;
        PrinterLocationRow.Visibility = string.IsNullOrWhiteSpace(details.Location)
            ? Visibility.Collapsed
            : Visibility.Visible;
        PrinterModelText.Text = details.Model;
        PrinterModelRow.Visibility = string.IsNullOrWhiteSpace(details.Model)
            ? Visibility.Collapsed
            : Visibility.Visible;
        PrinterAlertsText.Text = details.AlertSummary;
        PrinterAlertsRow.Visibility = string.IsNullOrWhiteSpace(details.AlertSummary)
            ? Visibility.Collapsed
            : Visibility.Visible;
    }

    private void RefreshStatusUi()
    {
        JobsCountText.Text = _jobs.Count.ToString();
        JobsHeaderCount.Text = $"{_jobs.Count} total";
        ProcessingText.Text = StartButton.IsEnabled ? "No" : "Yes";
        DefaultPrinterText.Text = _config.DefaultPrinter is { Length: > 0 }
            ? _config.DefaultPrinter
            : "System default";
    }

    private void SetStatus(string text, bool running, bool error = false)
    {
        StatusText.Text = text;
        StatusDot.Fill = error
            ? new SolidColorBrush(Color.FromRgb(239, 68, 68))
            : running
                ? new SolidColorBrush(Color.FromRgb(74, 222, 128))
                : new SolidColorBrush(Color.FromRgb(255, 215, 0));
        RefreshStatusUi();
    }

    private void Save_Click(object sender, RoutedEventArgs e)
    {
        ApplyUiToConfig();
        _configStore.Save(_config);
        SetStatus("Settings saved", running: !StartButton.IsEnabled);
        ErrorText.Text = string.Empty;
    }

    private async void Test_Click(object sender, RoutedEventArgs e)
    {
        ApplyUiToConfig();
        try
        {
            await _client.SendHeartbeatAsync(_config, "online");
            SetStatus("Connected", running: false);
            ErrorText.Text = string.Empty;
        }
        catch (Exception ex)
        {
            SetStatus("Connection failed", running: false, error: true);
            ErrorText.Text = ex.Message;
        }
    }

    private void RefreshPrinters_Click(object sender, RoutedEventArgs e) => ReloadPrinters();

    private void ClearCompleted_Click(object sender, RoutedEventArgs e)
    {
        for (var i = _jobs.Count - 1; i >= 0; i--)
        {
            if (_jobs[i].Status == "completed")
            {
                _jobs.RemoveAt(i);
            }
        }
        RefreshStatusUi();
    }

    private async void ViewPdf_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: string pdfUrl } || string.IsNullOrWhiteSpace(pdfUrl))
        {
            return;
        }

        try
        {
            // Download to a local .pdf first (S3 URLs often have no .pdf suffix).
            var localPath = await _client.DownloadPdfAsync(pdfUrl);
            if (!localPath.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase))
            {
                var withExt = localPath + ".pdf";
                File.Move(localPath, withExt, overwrite: true);
                localPath = withExt;
            }

            // Many tournament PCs have no default PDF association — ShellExecute
            // then shows "no app associated". Launch Edge/Chrome directly instead.
            if (!TryOpenPdfWithBrowser(localPath) && !TryOpenPdfWithShell(localPath))
            {
                ErrorText.Text =
                    $"Saved PDF to {localPath} but no PDF viewer could open it. " +
                    "Install Microsoft Edge or set a default PDF app in Windows Settings.";
            }
        }
        catch (Exception ex)
        {
            ErrorText.Text = $"Could not open PDF: {ex.Message}";
        }
    }

    private static bool TryOpenPdfWithBrowser(string pdfPath)
    {
        foreach (var browser in PdfViewerCandidates())
        {
            try
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = browser,
                    Arguments = $"\"{pdfPath}\"",
                    UseShellExecute = false,
                });
                return true;
            }
            catch
            {
                // try next candidate
            }
        }

        return false;
    }

    private static bool TryOpenPdfWithShell(string pdfPath)
    {
        try
        {
            Process.Start(new ProcessStartInfo
            {
                FileName = pdfPath,
                UseShellExecute = true,
            });
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static IEnumerable<string> PdfViewerCandidates()
    {
        var pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        var pf86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86);
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);

        string[] paths =
        [
            Path.Combine(pf, @"Microsoft\Edge\Application\msedge.exe"),
            Path.Combine(pf86, @"Microsoft\Edge\Application\msedge.exe"),
            Path.Combine(local, @"Microsoft\Edge\Application\msedge.exe"),
            Path.Combine(pf, @"Google\Chrome\Application\chrome.exe"),
            Path.Combine(pf86, @"Google\Chrome\Application\chrome.exe"),
            Path.Combine(local, @"Google\Chrome\Application\chrome.exe"),
            Path.Combine(pf, @"Adobe\Acrobat DC\Acrobat\Acrobat.exe"),
            Path.Combine(pf86, @"Adobe\Acrobat Reader DC\Reader\AcroRd32.exe"),
            Path.Combine(pf, @"Adobe\Acrobat Reader DC\Reader\AcroRd32.exe"),
        ];

        foreach (var path in paths)
        {
            if (File.Exists(path))
            {
                yield return path;
            }
        }

        // Last resort: rely on PATH (works on many Windows installs).
        yield return "msedge";
        yield return "chrome";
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
            SetStatus("Not configured", running: false, error: true);
            return;
        }

        _configStore.Save(_config);
        _cts?.Cancel();
        _cts = new CancellationTokenSource();
        StartButton.IsEnabled = false;
        StopButton.IsEnabled = true;
        ErrorText.Text = string.Empty;
        SetStatus("Starting", running: true);
        _ = RunLoopsAsync(_cts.Token);
    }

    private void StopAgent()
    {
        _cts?.Cancel();
        StartButton.IsEnabled = true;
        StopButton.IsEnabled = false;
        SetStatus("Stopped", running: false);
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
                    SetStatus("Online", running: true);
                    ErrorText.Text = string.Empty;
                });
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                Dispatcher.Invoke(() =>
                {
                    SetStatus("Heartbeat error", running: true, error: true);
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
                Dispatcher.Invoke(() => SetStatus($"Online ({remoteJobs.Count} pending)", running: true));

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
                        Label = remote.MatchIdentifier
                            ?? remote.BracketName
                            ?? remote.DivisionName
                            ?? remote.Id,
                        TournamentId = remote.TournamentId,
                        TournamentName = remote.TournamentName,
                        TournamentUrl = JobLinkBuilder.TournamentUrl(
                            _config.ServerBaseUrl,
                            remote.TournamentId),
                        EventId = remote.EventId,
                        BracketName = remote.BracketName ?? remote.DivisionName,
                        BracketUrl = JobLinkBuilder.BracketUrl(
                            _config.ServerBaseUrl,
                            remote.TournamentId,
                            remote.EventId),
                        Status = "queued",
                    };
                    Dispatcher.Invoke(() =>
                    {
                        _jobs.Insert(0, local);
                        RefreshStatusUi();
                    });
                    _ = ProcessJobAsync(local, token);
                }
            }
            catch (Exception ex) when (ex is not OperationCanceledException)
            {
                Dispatcher.Invoke(() =>
                {
                    SetStatus("Poll error", running: true, error: true);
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
            Dispatcher.Invoke(RefreshStatusUi);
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
            RefreshStatusUi();
        });
    }

    protected override void OnClosed(EventArgs e)
    {
        _printerWatchTimer.Stop();
        StopAgent();
        base.OnClosed(e);
    }
}
