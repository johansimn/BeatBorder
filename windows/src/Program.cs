using System;
using System.Threading;
using System.Windows.Forms;

namespace Rimshot;

static class Program
{
    [STAThread]
    static void Main()
    {
        // One Rimshot at a time. Opening it again turns the running one's light on.
        using var turnOn = new EventWaitHandle(false, EventResetMode.AutoReset, @"Local\RimshotTurnOn");
        using var single = new Mutex(true, @"Local\RimshotRimLight", out bool first);
        if (!first)
        {
            turnOn.Set();
            return;
        }

        Application.ThreadException += (_, e) => Log.Write("UI error: " + e.Exception);
        AppDomain.CurrentDomain.UnhandledException += (_, e) => Log.Write("Fatal: " + e.ExceptionObject);
        Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Log.Write($"Rimshot {Application.ProductVersion} starting on Windows {Environment.OSVersion.Version}");
        Application.Run(new TrayApp(turnOn));
        GC.KeepAlive(single);
    }
}
