using BoomBoom.UI;
using Microsoft.UI.Xaml;

namespace BoomBoom;

public partial class App : Application
{
    private readonly AppOptions options;
    private ShellWindow? window;

    public App(AppOptions options)
    {
        this.options = options;
        UnhandledException += (_, fault) => Trace.Fault("the screens", fault.Exception);
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        window = new ShellWindow(options, PrototypePages.All);
        window.Activate();
        Trace.Write("window shown");
    }

    /// Any thread: a second start of the app asks for the window of the first.
    public void BringToFront() => window?.DispatcherQueue.TryEnqueue(window.BringToFront);

#if TYPE_CHECK_ONLY
    private void InitializeComponent() { }
#endif
}
