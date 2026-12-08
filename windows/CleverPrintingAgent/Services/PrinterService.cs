using System.Drawing.Printing;

namespace CleverPrintingAgent.Services;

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
}
