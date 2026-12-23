using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using BoomBoom.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace BoomBoom;

public static partial class Program
{
    // The uninstaller looks for this name to know that the app is open.
    private static Mutex? running;
    private static App? app;

    [STAThread]
    private static void Main(string[] words)
    {
        var options = AppOptions.Parse(words);
        Trace.Open(options);
        AppDomain.CurrentDomain.UnhandledException += (_, fault) => Trace.Fault("the app", fault.ExceptionObject as Exception);
        TaskScheduler.UnobservedTaskException += (_, fault) => Trace.Fault("a task", fault.Exception);

        WinRT.ComWrappersSupport.InitializeComWrappers();

        var first = AppInstance.FindOrRegisterForKey(InstanceKey(options.IsTabCheck ? options.DataFolder + "|check" : options.DataFolder));
        if (!first.IsCurrent)
        {
            // Windows lets only the program in front hand the front to another one.
            AllowSetForegroundWindow(first.ProcessId);
            var activation = AppInstance.GetCurrent().GetActivatedEventArgs();
            // Off this thread: waiting for the answer on a single-threaded apartment would block the call itself.
            try
            {
                Task.Run(() => first.RedirectActivationToAsync(activation).AsTask()).Wait(TimeSpan.FromSeconds(10));
            }
            catch (AggregateException error)
            {
                // The other one was just closing.
                Trace.Fault("handing over to the open app", error);
            }
            return;
        }
        first.Activated += (_, _) => app?.BringToFront();
        running = new Mutex(false, "BoomBoomIsRunning");

        Trace.Write("started");
        Application.Start(_ =>
        {
            SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            app = new App(options);
        });
        GC.KeepAlive(running);
    }

    /// One app for each data folder, so that a test copy never ends up in the listener's own window.
    private static string InstanceKey(string folder) =>
        "BoomBoom-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(folder.ToUpperInvariant())))[..16];

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AllowSetForegroundWindow(uint process);
}
