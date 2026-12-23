using BoomBoom.Core;
using BoomBoom.Engine;
using BoomBoom.Logic;
using BoomBoom.UI;
using BoomBoom.Web;
using Microsoft.UI.Xaml;

namespace BoomBoom;

public partial class App : Application
{
    /// What plays the music, from the first moment to the last: made and ended together.
    private sealed record Machinery(FileKeyValueStore Storage, NetworkWatch Network, HiddenTab Tab, BoomRuntime Runtime, PlayTrace? PlayTrace);

    private readonly AppOptions options;
    private ShellWindow? window;
    private Machinery? machinery;
    private WindowsParts? parts;
    private SignInWindow? signIn;

    public App(AppOptions options)
    {
        this.options = options;
        UnhandledException += (_, fault) => Trace.Fault("the screens", fault.Exception);
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        if (options.IsTabCheck)
        {
            _ = CheckTabAsync();
            return;
        }
        if (!options.IsPreview) machinery = StartMachinery();
        window = new ShellWindow(options, PrototypePages.All);
        window.Closed += (_, _) => End();
        if (machinery is { } running)
        {
            parts = new WindowsParts(WinRT.Interop.WindowNative.GetWindowHandle(window), running.Runtime, running.Storage, options,
                window.BringToFront, window.Close);
        }
        window.Activate();
        Trace.Write("window shown");
    }

    /// Any thread: a second start of the app asks for the window of the first.
    public void BringToFront() => window?.DispatcherQueue.TryEnqueue(window.BringToFront);

    /// Google's sign-in page, in a window of its own. For another account when one is signed in already.
    public void ShowSignIn()
    {
        if (signIn is not null) signIn.Activate();
        else if (machinery is { } running && running.Runtime.Session.BeginAddingAccount() is { } profile)
        {
            signIn = new SignInWindow(running.Tab, running.Runtime.Session, profile);
            signIn.Closed += (_, _) => signIn = null;
            signIn.Activate();
        }
    }

    private string BrowserFolder => Path.Combine(options.DataFolder, "Browser");

    private Machinery? StartMachinery()
    {
        try
        {
            // The one most likely to be missing or of another version goes first.
            var native = new NativeEngine();
            var storage = new FileKeyValueStore(Path.Combine(options.DataFolder, "settings.json"));
            var network = new NetworkWatch();
            var tab = new HiddenTab(new Browser(BrowserFolder), storage, network);
            var api = new InnerTubeClient(new WebSessionProvider(tab));
            var runtime = new BoomRuntime(api, tab, tab, native, network, storage, options.DataFolder, Trace.Write, build: Build);
            if (options.IsSilent) runtime.Engine.RunLevel = 0;
            if (options.PlayFile is null) tab.Start();
            runtime.Start();
            _ = SetSpeakerAngleAsync(runtime);
            if (options.Play is { } song) runtime.Player.Play(new Song(song, song));
            else if (options.PlayFile is { } file) _ = FilePlayer.PlayAsync(runtime, native, options.DataFolder, file);
            return new Machinery(storage, network, tab, runtime, options.TraceFile is null ? null : new PlayTrace(runtime, native, tab));
        }
        catch (Exception error)
        {
            Trace.Fault("starting the player", error);
            return null;
        }
    }

    /// The number that releases are compared by: `BoomBuild`, the last part of the file's version.
    private static long? Build =>
        Environment.ProcessPath is { } exe ? System.Diagnostics.FileVersionInfo.GetVersionInfo(exe).FilePrivatePart : null;

    private static async Task SetSpeakerAngleAsync(BoomRuntime runtime) =>
        runtime.Engine.SpeakerDegrees = EqualizerStore.SpeakerDegrees(await BuiltInScreen.WidthAsync());

    private void End()
    {
        if (machinery is not { } running) return;
        machinery = null;
        parts?.Dispose();
        signIn?.Close();
        running.PlayTrace?.Stop();
        running.Runtime.Dispose();
        running.Tab.Dispose();
        running.Network.Dispose();
        running.Storage.Flush();
        Trace.Write("ended");
    }

    private async Task CheckTabAsync()
    {
        // Should Windows' part of the browser hang, this thread may hang with it.
        using var limit = new Timer(_ =>
        {
            Trace.Write("check: failed, not done within 55 seconds");
            Environment.Exit(1);
        }, null, TimeSpan.FromSeconds(55), Timeout.InfiniteTimeSpan);
        var passes = await FrameProbe.RunAsync(new Browser(BrowserFolder));
        Trace.Write(passes ? "check: passed" : "check: failed");
        Environment.Exit(passes ? 0 : 1);
    }

#if TYPE_CHECK_ONLY
    private void InitializeComponent() { }
#endif
}
