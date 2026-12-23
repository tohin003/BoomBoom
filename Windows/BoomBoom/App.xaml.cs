using BoomBoom.Core;
using BoomBoom.Engine;
using BoomBoom.Logic;
using BoomBoom.Logic.Pages;
using BoomBoom.UI;
using BoomBoom.UI.Design;
using BoomBoom.Web;
using Microsoft.UI.Xaml;

namespace BoomBoom;

public partial class App : Application, ISystemShell
{
    /// What plays the music, from the first moment to the last: made and ended together.
    private sealed record Machinery(IMusicApi Api, FileKeyValueStore Storage, NetworkWatch Network, HiddenTab Tab, BoomRuntime Runtime, PlayTrace? PlayTrace);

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
        window = new ShellWindow(options, options.IsPreview ? PreviewServices() : machinery is { } made ? ServicesOf(made) : null, this);
        // Someone looks at BoomBoom again: other devices may have changed My Top 100 meanwhile.
        if (window.IsSeen is { } isSeen) isSeen.Changed += seen => { if (seen) machinery?.Runtime.LookSoon(); };
        window.Closed += (_, _) => End();
        if (machinery is { } running)
        {
            parts = new WindowsParts(WinRT.Interop.WindowNative.GetWindowHandle(window), running.Runtime, running.Storage, options,
                window.BringToFront, window.Close);
        }
        foreach (var name in DamagedFiles.Found) Trace.Write($"could not be read, put aside as {name}.damaged");
        if (DamagedFiles.Words(DamagedFiles.Found) is { } words) window.Tell(words);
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

    public void OpenUrl(string address)
    {
        if (Uri.TryCreate(address, UriKind.Absolute, out var page) && page.Scheme is "https" or "http") Open(page.AbsoluteUri);
    }

    public void OpenDataFolder() => Open(options.DataFolder);

    public void ShowLog()
    {
        if (Trace.Written is not { } log) return;
        try
        {
            using var _ = System.Diagnostics.Process.Start("explorer.exe", $"/select,\"{log}\"");
        }
        catch (Exception error)
        {
            Trace.Fault("showing the log", error);
        }
    }

    public string Version => Environment.ProcessPath is { } exe && System.Diagnostics.FileVersionInfo.GetVersionInfo(exe) is var file
        ? $"{file.FileMajorPart}.{file.FileMinorPart} ({file.FilePrivatePart})" : "–";

    // The preview has no icon by the clock; it shows the setting all the same, for its pictures.
    public bool CanStayByTheClock => options.IsPreview || parts?.HasTray == true;

    /// Closing the window only hides it while the icon by the clock is there.
    public void Quit()
    {
        if (parts is null) window?.Close();
        else parts.Quit();
    }

    private static void Open(string what)
    {
        try
        {
            using var _ = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(what) { UseShellExecute = true });
        }
        catch (Exception error)
        {
            // No browser, or a folder that is not there yet.
            Trace.Fault("opening a page or a folder", error);
        }
    }

    private static AppServices ServicesOf(Machinery running)
    {
        var runtime = running.Runtime;
        return new AppServices(running.Api, runtime.Player, runtime.Equalizer, runtime.Session, runtime.Cache, runtime.Downloads,
            runtime.Listening, runtime.Playlists, runtime.Updates, runtime.TopSharing) { Storage = running.Storage };
    }

    private AppServices PreviewServices()
    {
        var api = new PreviewMusicApi(failsBrowsing: options.Fails, signedIn: !options.IsSignedOut, isEmpty: options.IsEmpty,
            delayOverride: options.IsSlow ? (_, _) => TimeSpan.FromHours(1) : null);
        var downloads = new PreviewDownloads();
        var services = AppServices.Preview(api, options.IsSignedOut ? null : PreviewMusicApi.Account, downloadBackend: downloads);
        if (!options.IsEmpty)
        {
            PreviewListening.Seed(services, api.Catalog);
            downloads.Seed(services, api.Catalog);
        }
        if (options.IsUpdate && services.Updates is { } updates)
        {
            var release = new Release("1.1", 2, "2026-12-23", "https://getboomboom.vercel.app/BoomBoom.exe", new string('0', 64), 1,
                "https://getboomboom.vercel.app", ["Louder without torn voices.", "My Top 100 is the same on all your devices."]);
            updates.State.Value = new UpdateState.Available(release);
            updates.Prompt.Value = release;
        }
        SoundPreview.Start(services.Equalizer);
        return services;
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
            var runtime = new BoomRuntime(api, tab, tab, native, network, storage, options.DataFolder, Trace.Write, build: Build,
                updateAddress: options.Feed);
            if (options.IsSilent) runtime.Engine.RunLevel = 0;
            if (options.PlayFile is null) tab.Start();
            runtime.Start();
            _ = SetSpeakerAngleAsync(runtime);
            if (options.Play is { } song) runtime.Player.Play(new Song(song, song));
            else if (options.PlayFile is { } file) _ = FilePlayer.PlayAsync(runtime, native, options.DataFolder, file);
            return new Machinery(api, storage, network, tab, runtime, options.TraceFile is null ? null : new PlayTrace(runtime, native, tab));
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
        // First what must not be lost, should the sound's driver hang below.
        running.Storage.Flush();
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
