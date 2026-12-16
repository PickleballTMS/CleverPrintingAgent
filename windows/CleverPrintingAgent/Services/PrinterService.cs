using System.Drawing.Printing;
using System.Runtime.InteropServices;
using System.Text;

namespace CleverPrintingAgent.Services;

public sealed class PrinterDetails
{
    public required string Model { get; init; }
    public required string QueueState { get; init; }
    public required string StatusLabel { get; init; }
    public required string Connection { get; init; }
    public required string Location { get; init; }
    public required string AlertSummary { get; init; }
    public bool IsOnline { get; init; }
    public bool IsSystemDefault { get; init; }
}

public static class PrinterService
{
    public static IReadOnlyList<string> GetPrinterNames()
    {
        var names = new List<string>();
        foreach (string printer in PrinterSettings.InstalledPrinters)
        {
            names.Add(printer);
        }
        return names;
    }

    /// <summary>
    /// Winspool status for the selected printer. An empty name uses the system default.
    /// </summary>
    public static PrinterDetails? GetDetails(string? printerName)
    {
        var requested = printerName?.Trim() ?? string.Empty;
        var isSystemDefault = requested.Length == 0;
        var target = isSystemDefault ? GetDefaultPrinterName() : requested;
        if (string.IsNullOrWhiteSpace(target))
        {
            return null;
        }

        if (!OpenPrinter(target, out var handle, IntPtr.Zero))
        {
            return null;
        }

        try
        {
            return ReadDetails(handle, target, isSystemDefault);
        }
        finally
        {
            ClosePrinter(handle);
        }
    }

    private static PrinterDetails? ReadDetails(IntPtr handle, string printerName, bool isSystemDefault)
    {
        GetPrinter(handle, 2, IntPtr.Zero, 0, out var needed);
        if (needed == 0)
        {
            return null;
        }

        var buffer = Marshal.AllocHGlobal((int)needed);
        try
        {
            if (!GetPrinter(handle, 2, buffer, needed, out _))
            {
                return null;
            }

            var info = Marshal.PtrToStructure<PRINTER_INFO_2>(buffer);
            var status = info.Status;
            var attributes = info.Attributes;
            var port = Marshal.PtrToStringUni(info.pPortName) ?? string.Empty;
            var driver = Marshal.PtrToStringUni(info.pDriverName) ?? printerName;
            var location = Marshal.PtrToStringUni(info.pLocation) ?? string.Empty;

            var workOffline = (attributes & PRINTER_ATTRIBUTE_WORK_OFFLINE) != 0;
            var offlineBits = (status & (PRINTER_STATUS_OFFLINE | PRINTER_STATUS_NOT_AVAILABLE | PRINTER_STATUS_SERVER_UNKNOWN)) != 0;
            var isOnline = !workOffline && !offlineBits;
            var paused = (status & PRINTER_STATUS_PAUSED) != 0;

            string queueState;
            if ((status & (PRINTER_STATUS_PRINTING | PRINTER_STATUS_PROCESSING | PRINTER_STATUS_BUSY)) != 0)
            {
                queueState = "Printing";
            }
            else if (paused)
            {
                queueState = "Paused";
            }
            else
            {
                queueState = "Idle";
            }

            string statusLabel;
            if (!isOnline)
            {
                statusLabel = "Offline";
            }
            else if (paused)
            {
                statusLabel = "Paused";
            }
            else
            {
                statusLabel = "Online";
            }

            return new PrinterDetails
            {
                Model = string.IsNullOrWhiteSpace(driver) ? printerName : driver,
                QueueState = queueState,
                StatusLabel = statusLabel,
                Connection = DescribeConnection(port, attributes),
                Location = location.Trim(),
                AlertSummary = DescribeAlerts(status),
                IsOnline = isOnline,
                IsSystemDefault = isSystemDefault,
            };
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    private static string DescribeConnection(string port, uint attributes)
    {
        if (port.StartsWith("USB", StringComparison.OrdinalIgnoreCase) ||
            port.StartsWith("DOT4", StringComparison.OrdinalIgnoreCase))
        {
            return "USB";
        }

        if (port.StartsWith("IP_", StringComparison.OrdinalIgnoreCase) ||
            port.StartsWith("WSD", StringComparison.OrdinalIgnoreCase) ||
            port.StartsWith("TCP", StringComparison.OrdinalIgnoreCase) ||
            port.StartsWith("http", StringComparison.OrdinalIgnoreCase) ||
            port.StartsWith("ipp", StringComparison.OrdinalIgnoreCase) ||
            port.StartsWith(@"\\", StringComparison.Ordinal) ||
            (attributes & PRINTER_ATTRIBUTE_NETWORK) != 0)
        {
            return "Network";
        }

        if (port.Equals("FILE:", StringComparison.OrdinalIgnoreCase))
        {
            return "File";
        }

        return string.IsNullOrWhiteSpace(port) ? "Unknown" : port;
    }

    private static string DescribeAlerts(uint status)
    {
        var parts = new List<string>();
        if ((status & PRINTER_STATUS_PAPER_JAM) != 0) parts.Add("Paper jam");
        if ((status & PRINTER_STATUS_PAPER_OUT) != 0) parts.Add("Out of paper");
        if ((status & PRINTER_STATUS_PAPER_PROBLEM) != 0 && (status & (PRINTER_STATUS_PAPER_JAM | PRINTER_STATUS_PAPER_OUT)) == 0)
        {
            parts.Add("Paper problem");
        }
        if ((status & PRINTER_STATUS_NO_TONER) != 0) parts.Add("Toner empty");
        if ((status & PRINTER_STATUS_TONER_LOW) != 0) parts.Add("Toner low");
        if ((status & PRINTER_STATUS_DOOR_OPEN) != 0) parts.Add("Cover open");
        if ((status & PRINTER_STATUS_OUTPUT_BIN_FULL) != 0) parts.Add("Output bin full");
        if ((status & PRINTER_STATUS_USER_INTERVENTION) != 0) parts.Add("Needs attention");
        if ((status & PRINTER_STATUS_ERROR) != 0 && parts.Count == 0) parts.Add("Error");
        return string.Join(", ", parts);
    }

    private static string? GetDefaultPrinterName()
    {
        var buffer = new StringBuilder(256);
        var size = buffer.Capacity;
        if (GetDefaultPrinter(buffer, ref size))
        {
            return buffer.ToString();
        }

        if (size <= buffer.Capacity)
        {
            return null;
        }

        buffer = new StringBuilder(size);
        return GetDefaultPrinter(buffer, ref size) ? buffer.ToString() : null;
    }

    private const uint PRINTER_ATTRIBUTE_NETWORK = 0x00000010;
    private const uint PRINTER_ATTRIBUTE_WORK_OFFLINE = 0x00000400;

    private const uint PRINTER_STATUS_PAUSED = 0x00000001;
    private const uint PRINTER_STATUS_ERROR = 0x00000002;
    private const uint PRINTER_STATUS_PAPER_JAM = 0x00000008;
    private const uint PRINTER_STATUS_PAPER_OUT = 0x00000010;
    private const uint PRINTER_STATUS_PAPER_PROBLEM = 0x00000040;
    private const uint PRINTER_STATUS_OFFLINE = 0x00000080;
    private const uint PRINTER_STATUS_BUSY = 0x00000200;
    private const uint PRINTER_STATUS_PRINTING = 0x00000400;
    private const uint PRINTER_STATUS_OUTPUT_BIN_FULL = 0x00000800;
    private const uint PRINTER_STATUS_NOT_AVAILABLE = 0x00001000;
    private const uint PRINTER_STATUS_PROCESSING = 0x00004000;
    private const uint PRINTER_STATUS_TONER_LOW = 0x00020000;
    private const uint PRINTER_STATUS_NO_TONER = 0x00040000;
    private const uint PRINTER_STATUS_USER_INTERVENTION = 0x00100000;
    private const uint PRINTER_STATUS_DOOR_OPEN = 0x00400000;
    private const uint PRINTER_STATUS_SERVER_UNKNOWN = 0x00800000;

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool OpenPrinter(string pPrinterName, out IntPtr phPrinter, IntPtr pDefault);

    [DllImport("winspool.drv", SetLastError = true)]
    private static extern bool ClosePrinter(IntPtr hPrinter);

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetPrinter(
        IntPtr hPrinter,
        uint Level,
        IntPtr pPrinter,
        uint cbBuf,
        out uint pcbNeeded);

    [DllImport("winspool.drv", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetDefaultPrinter(StringBuilder pszBuffer, ref int pcchBuffer);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct PRINTER_INFO_2
    {
        public IntPtr pServerName;
        public IntPtr pPrinterName;
        public IntPtr pShareName;
        public IntPtr pPortName;
        public IntPtr pDriverName;
        public IntPtr pComment;
        public IntPtr pLocation;
        public IntPtr pDevMode;
        public IntPtr pSepFile;
        public IntPtr pPrintProcessor;
        public IntPtr pDatatype;
        public IntPtr pParameters;
        public IntPtr pSecurityDescriptor;
        public uint Attributes;
        public uint Priority;
        public uint DefaultPriority;
        public uint StartTime;
        public uint UntilTime;
        public uint Status;
        public uint cJobs;
        public uint AveragePPM;
    }
}
