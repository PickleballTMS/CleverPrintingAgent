using System.Diagnostics;
using System.Drawing.Printing;
using System.Runtime.InteropServices;

namespace CleverPrintingAgent.Services;

/// <summary>
/// Native Windows PDF printing without Electron/Sumatra bundling.
/// Prefers Shell print-to; falls back to default print verb.
/// </summary>
public sealed class PrintSpooler
{
    public Task PrintPdfAsync(string pdfPath, string? printerName, CancellationToken token = default)
    {
        if (!File.Exists(pdfPath))
        {
            throw new FileNotFoundException("PDF not found", pdfPath);
        }

        return Task.Run(() =>
        {
            token.ThrowIfCancellationRequested();

            if (!string.IsNullOrWhiteSpace(printerName))
            {
                if (TryPrintTo(pdfPath, printerName))
                {
                    return;
                }
            }

            if (TryPrintDefault(pdfPath))
            {
                return;
            }

            // Last resort: PowerShell Start-Process -Verb Print
            var psi = new ProcessStartInfo
            {
                FileName = "powershell",
                Arguments =
                    $"-NoProfile -ExecutionPolicy Bypass -Command \"Start-Process -FilePath '{pdfPath.Replace("'", "''")}' -Verb Print -WindowStyle Hidden\"",
                UseShellExecute = false,
                CreateNoWindow = true,
            };
            using var proc = Process.Start(psi)
                ?? throw new InvalidOperationException("Failed to start print process");
            if (!proc.WaitForExit(60_000))
            {
                try { proc.Kill(entireProcessTree: true); } catch { /* ignore */ }
                throw new TimeoutException("Print process timed out");
            }
            if (proc.ExitCode != 0)
            {
                throw new InvalidOperationException($"Print process exited with code {proc.ExitCode}");
            }
        }, token);
    }

    private static bool TryPrintTo(string pdfPath, string printerName)
    {
        try
        {
            // Native Shell print-to verb
            var result = ShellExecuteEx(new SHELLEXECUTEINFO
            {
                cbSize = Marshal.SizeOf<SHELLEXECUTEINFO>(),
                fMask = SEE_MASK_NOCLOSEPROCESS,
                lpVerb = "printto",
                lpFile = pdfPath,
                lpParameters = $"\"{printerName}\"",
                nShow = SW_HIDE,
            });
            return result;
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
            var result = ShellExecuteEx(new SHELLEXECUTEINFO
            {
                cbSize = Marshal.SizeOf<SHELLEXECUTEINFO>(),
                fMask = SEE_MASK_NOCLOSEPROCESS,
                lpVerb = "print",
                lpFile = pdfPath,
                nShow = SW_HIDE,
            });
            return result;
        }
        catch
        {
            return false;
        }
    }

    private const int SW_HIDE = 0;
    private const int SEE_MASK_NOCLOSEPROCESS = 0x00000040;

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern bool ShellExecuteEx(ref SHELLEXECUTEINFO lpExecInfo);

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
}
