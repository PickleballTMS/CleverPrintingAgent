using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace CleverPrintingAgent.Services;

/// <summary>
/// Native Windows PDF printing without Electron/Sumatra bundling.
/// Submits via Shell print, then waits for the Winspool job to leave the
/// active queue so COMPLETED means the printer finished (or the job failed),
/// not merely that Windows accepted the spool file.
/// </summary>
public sealed class PrintSpooler
{
    private static readonly TimeSpan CompletionTimeout = TimeSpan.FromMinutes(5);

    public Task PrintPdfAsync(string pdfPath, string? printerName, CancellationToken token = default)
    {
        if (!File.Exists(pdfPath))
        {
            throw new FileNotFoundException("PDF not found", pdfPath);
        }

        return Task.Run(() =>
        {
            token.ThrowIfCancellationRequested();

            var targetPrinter = ResolvePrinterName(printerName);
            var beforeJobs = targetPrinter is null
                ? Array.Empty<uint>()
                : SnapshotJobIds(targetPrinter);

            var submitted = false;
            if (!string.IsNullOrWhiteSpace(printerName))
            {
                submitted = TryPrintTo(pdfPath, printerName);
            }

            if (!submitted)
            {
                submitted = TryPrintDefault(pdfPath);
            }

            if (!submitted)
            {
                submitted = TryPrintViaPowerShell(pdfPath, token);
            }

            if (!submitted)
            {
                throw new InvalidOperationException("Failed to submit PDF to the Windows print spooler");
            }

            if (targetPrinter is null)
            {
                // No printer handle to watch — fall back to a short settle delay.
                token.WaitHandle.WaitOne(TimeSpan.FromSeconds(3));
                return;
            }

            WaitForSpoolerCompletion(targetPrinter, beforeJobs, Path.GetFileName(pdfPath), token);
        }, token);
    }

    private static string? ResolvePrinterName(string? printerName)
    {
        if (!string.IsNullOrWhiteSpace(printerName))
        {
            return printerName.Trim();
        }

        var buffer = new StringBuilder(512);
        var size = buffer.Capacity;
        return GetDefaultPrinter(buffer, ref size) ? buffer.ToString() : null;
    }

    private static bool TryPrintTo(string pdfPath, string printerName)
    {
        try
        {
            var info = new SHELLEXECUTEINFO
            {
                cbSize = Marshal.SizeOf<SHELLEXECUTEINFO>(),
                fMask = SEE_MASK_NOCLOSEPROCESS,
                lpVerb = "printto",
                lpFile = pdfPath,
                lpParameters = $"\"{printerName}\"",
                nShow = SW_HIDE,
            };
            return ShellExecuteEx(ref info);
        }
        catch
        {
            return false;
        }
    }

    private static bool TryPrintDefault(string pdfPath)
    {
        try
        {
            var info = new SHELLEXECUTEINFO
            {
                cbSize = Marshal.SizeOf<SHELLEXECUTEINFO>(),
                fMask = SEE_MASK_NOCLOSEPROCESS,
                lpVerb = "print",
                lpFile = pdfPath,
                nShow = SW_HIDE,
            };
            return ShellExecuteEx(ref info);
        }
        catch
        {
            return false;
        }
    }

    private static bool TryPrintViaPowerShell(string pdfPath, CancellationToken token)
    {
        var psi = new ProcessStartInfo
        {
            FileName = "powershell",
            Arguments =
                $"-NoProfile -ExecutionPolicy Bypass -Command \"Start-Process -FilePath '{pdfPath.Replace("'", "''")}' -Verb Print -WindowStyle Hidden\"",
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        using var proc = Process.Start(psi);
        if (proc is null)
        {
            return false;
        }

        if (!proc.WaitForExit(60_000))
        {
            try { proc.Kill(entireProcessTree: true); } catch { /* ignore */ }
            throw new TimeoutException("Print process timed out");
        }

        token.ThrowIfCancellationRequested();
        return proc.ExitCode == 0;
    }

    private static void WaitForSpoolerCompletion(
        string printerName,
        IReadOnlyCollection<uint> beforeJobs,
        string documentHint,
        CancellationToken token)
    {
        var deadline = DateTime.UtcNow + CompletionTimeout;
        uint? trackedJobId = null;

        // Wait briefly for the new spool job to appear after ShellExecute returns.
        while (DateTime.UtcNow < deadline)
        {
            token.ThrowIfCancellationRequested();
            var jobs = EnumerateJobs(printerName);
            trackedJobId = FindNewJobId(jobs, beforeJobs, documentHint);
            if (trackedJobId is not null)
            {
                break;
            }

            Thread.Sleep(250);
        }

        if (trackedJobId is null)
        {
            // Never observed a spool entry; avoid hanging forever on COMPLETED-too-early.
            // Require the queue to be idle before returning.
            WaitUntilQueueIdle(printerName, deadline, token);
            return;
        }

        while (DateTime.UtcNow < deadline)
        {
            token.ThrowIfCancellationRequested();
            var jobs = EnumerateJobs(printerName);
            var job = jobs.FirstOrDefault(j => j.JobId == trackedJobId.Value);
            if (job is null)
            {
                // Job left the active queue — finished, deleted, or printed.
                return;
            }

            if ((job.Status & (JOB_STATUS_ERROR | JOB_STATUS_OFFLINE | JOB_STATUS_PAPEROUT | JOB_STATUS_USER_INTERVENTION | JOB_STATUS_BLOCKED_DEVQ)) != 0)
            {
                throw new InvalidOperationException(
                    $"Printer job {trackedJobId} failed (status=0x{job.Status:X})");
            }

            if ((job.Status & JOB_STATUS_DELETED) != 0)
            {
                throw new InvalidOperationException($"Printer job {trackedJobId} was deleted");
            }

            if ((job.Status & JOB_STATUS_PRINTED) != 0 && (job.Status & JOB_STATUS_PRINTING) == 0)
            {
                return;
            }

            Thread.Sleep(400);
        }

        throw new TimeoutException(
            $"Timed out waiting for printer '{printerName}' to finish job {trackedJobId}");
    }

    private static void WaitUntilQueueIdle(string printerName, DateTime deadline, CancellationToken token)
    {
        while (DateTime.UtcNow < deadline)
        {
            token.ThrowIfCancellationRequested();
            if (EnumerateJobs(printerName).Count == 0)
            {
                return;
            }
            Thread.Sleep(400);
        }

        throw new TimeoutException($"Timed out waiting for printer '{printerName}' queue to become idle");
    }

    private static uint? FindNewJobId(
        IReadOnlyList<SpoolJob> jobs,
        IReadOnlyCollection<uint> beforeJobs,
        string documentHint)
    {
        var newcomers = jobs.Where(j => !beforeJobs.Contains(j.JobId)).ToList();
        if (newcomers.Count == 0)
        {
            return null;
        }

        if (!string.IsNullOrWhiteSpace(documentHint))
        {
            var byName = newcomers.FirstOrDefault(j =>
                j.Document?.IndexOf(documentHint, StringComparison.OrdinalIgnoreCase) >= 0);
            if (byName is not null)
            {
                return byName.JobId;
            }
        }

        return newcomers.OrderByDescending(j => j.JobId).First().JobId;
    }

    private static uint[] SnapshotJobIds(string printerName) =>
        EnumerateJobs(printerName).Select(j => j.JobId).ToArray();

    private static List<SpoolJob> EnumerateJobs(string printerName)
    {
        if (!OpenPrinter(printerName, out var handle, IntPtr.Zero))
        {
            return new List<SpoolJob>();
        }

        try
        {
            EnumJobs(handle, 0, 255, 1, IntPtr.Zero, 0, out var needed, out _);
            if (needed == 0)
            {
                return new List<SpoolJob>();
            }

            var buffer = Marshal.AllocHGlobal((int)needed);
            try
            {
                if (!EnumJobs(handle, 0, 255, 1, buffer, needed, out needed, out var count) || count == 0)
                {
                    return new List<SpoolJob>();
                }

                var jobs = new List<SpoolJob>((int)count);
                var stride = Marshal.SizeOf<JOB_INFO_1>();
                for (var i = 0; i < count; i++)
                {
                    var info = Marshal.PtrToStructure<JOB_INFO_1>(IntPtr.Add(buffer, i * stride));
                    jobs.Add(new SpoolJob(
                        info.JobId,
                        Marshal.PtrToStringUni(info.pDocument),
                        info.Status));
                }

                return jobs;
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
            }
        }
        finally
        {
            ClosePrinter(handle);
        }
    }

    private sealed record SpoolJob(uint JobId, string? Document, uint Status);

    private const int SW_HIDE = 0;
    private const int SEE_MASK_NOCLOSEPROCESS = 0x00000040;

    private const uint JOB_STATUS_ERROR = 0x00000002;
    private const uint JOB_STATUS_OFFLINE = 0x00000020;
    private const uint JOB_STATUS_PAPEROUT = 0x00000040;
    private const uint JOB_STATUS_PRINTED = 0x00000080;
    private const uint JOB_STATUS_DELETED = 0x00000100;
    private const uint JOB_STATUS_BLOCKED_DEVQ = 0x00000200;
    private const uint JOB_STATUS_USER_INTERVENTION = 0x00000400;
    private const uint JOB_STATUS_PRINTING = 0x00000010;

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern bool ShellExecuteEx(ref SHELLEXECUTEINFO lpExecInfo);

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool OpenPrinter(string pPrinterName, out IntPtr phPrinter, IntPtr pDefault);

    [DllImport("winspool.drv", SetLastError = true)]
    private static extern bool ClosePrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool EnumJobs(
        IntPtr hPrinter,
        uint FirstJob,
        uint NoJobs,
        uint Level,
        IntPtr pJob,
        uint cbBuf,
        out uint pcbNeeded,
        out uint pcReturned);

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetDefaultPrinter(StringBuilder pszBuffer, ref int pcchBuffer);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct SHELLEXECUTEINFO
    {
        public int cbSize;
        public uint fMask;
        public IntPtr hwnd;
        [MarshalAs(UnmanagedType.LPWStr)] public string? lpVerb;
        [MarshalAs(UnmanagedType.LPWStr)] public string? lpFile;
        [MarshalAs(UnmanagedType.LPWStr)] public string? lpParameters;
        [MarshalAs(UnmanagedType.LPWStr)] public string? lpDirectory;
        public int nShow;
        public IntPtr hInstApp;
        public IntPtr lpIDList;
        [MarshalAs(UnmanagedType.LPWStr)] public string? lpClass;
        public IntPtr hkeyClass;
        public uint dwHotKey;
        public IntPtr hIcon;
        public IntPtr hProcess;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct JOB_INFO_1
    {
        public uint JobId;
        public IntPtr pPrinterName;
        public IntPtr pMachineName;
        public IntPtr pUserName;
        public IntPtr pDocument;
        public IntPtr pDatatype;
        public IntPtr pStatus;
        public uint Status;
        public uint Priority;
        public uint Position;
        public uint TotalPages;
        public uint PagesPrinted;
        public SYSTEMTIME Submitted;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SYSTEMTIME
    {
        public ushort wYear;
        public ushort wMonth;
        public ushort wDayOfWeek;
        public ushort wDay;
        public ushort wHour;
        public ushort wMinute;
        public ushort wSecond;
        public ushort wMilliseconds;
    }
}
