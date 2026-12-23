using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.UI.Dispatching;
using Microsoft.Web.WebView2.Core;
using Windows.Foundation;

namespace BoomBoom.Web;

/// <summary>Microsoft's WebView2 runtime is not on this PC.</summary>
internal sealed class BrowserMissingException(Exception inner) : Exception("WebView2 is not installed.", inner);

/// <summary>
/// The app's one browser (WebView2): the hidden tab, the sign-in window and every profile share its process and its folder.
/// Everything here runs on the UI thread.
/// </summary>
internal sealed class Browser(string folder)
{
    // The first four: an unseen page keeps its frames and timers. Then: no play button in Windows' own media controls for
    // the silent page, and its player may start without a click.
    private const string Arguments =
        "--disable-features=CalculateNativeWinOcclusion,HardwareMediaKeyHandling --disable-backgrounding-occluded-windows " +
        "--disable-renderer-backgrounding --disable-background-timer-throttling --autoplay-policy=no-user-gesture-required";

    private Task<CoreWebView2Environment>? environment;

    public Task<CoreWebView2Environment> EnvironmentAsync() =>
        environment is { IsFaulted: false, IsCanceled: false } ? environment : environment = MakeAsync();

    /// <summary>After its process died, or could not be used: the next one asked for is made afresh.</summary>
    public void Forget() => environment = null;

    /// <summary>A null profile is the browser's default one.</summary>
    public async Task<CoreWebView2ControllerOptions> OptionsAsync(string? profile)
    {
        var options = (await EnvironmentAsync()).CreateCoreWebView2ControllerOptions();
        if (profile is not null) options.ProfileName = profile;
        return options;
    }

    public async Task<CoreWebView2Controller> OpenAsync(HostWindow host, string? profile)
    {
        var options = await OptionsAsync(profile);
        var controller = await (await EnvironmentAsync()).CreateCoreWebView2ControllerAsync(host.Reference, options);
        // The page is laid out the same on every screen.
        controller.ShouldDetectMonitorScaleChanges = false;
        controller.RasterizationScale = 1;
        controller.Bounds = new Rect(0, 0, HostWindow.Width, HostWindow.Height);
        return controller;
    }

    private async Task<CoreWebView2Environment> MakeAsync()
    {
        try
        {
            CoreWebView2Environment.GetAvailableBrowserVersionString();
        }
        catch (Exception error)
        {
            throw new BrowserMissingException(error);
        }
        return await CoreWebView2Environment.CreateWithOptionsAsync(null, folder, new CoreWebView2EnvironmentOptions
        {
            AdditionalBrowserArguments = Arguments,
            EnableTrackingPrevention = false,
        });
    }
}

/// <summary>How a window of ours keeps out of sight. <c>--tab-check</c> measures which of them give a page its frames.</summary>
internal enum Hiding
{
    /// <summary>Far outside every screen.</summary>
    OffScreen,

    /// <summary>Outside every screen, and told to Windows as not to be drawn.</summary>
    Cloaked,

    /// <summary>A window for messages only, which Windows never shows or lists.</summary>
    MessageOnly,
}

/// <summary>The window an unseen page lives in: no button in the taskbar, no place in Alt+Tab, never in front.</summary>
internal sealed partial class HostWindow : IDisposable
{
    /// <summary>The one the hidden tab uses: a screen reader finds the others.</summary>
    public const Hiding ForTab = Hiding.MessageOnly;

    // As on Android: a page laid out at nothing by nothing may not make a player.
    public const int Width = 183;
    public const int Height = 122;

    private const uint Popup = 0x80000000, Visible = 0x10000000;
    private const uint ToolWindow = 0x80, NoActivate = 0x08000000;
    private const int Cloak = 13;
    private const int FarAway = -20000;

    private readonly nint window;

    public HostWindow(Hiding hiding)
    {
        var isMessageOnly = hiding == Hiding.MessageOnly;
        // Made hidden, so that it is cloaked before it could be seen.
        window = CreateWindowEx(ToolWindow | NoActivate, "STATIC", "", Popup, FarAway, FarAway, Width, Height,
            isMessageOnly ? -3 : 0, 0, 0, 0);
        if (window == 0) throw new InvalidOperationException($"No window for the hidden tab: {Marshal.GetLastPInvokeError()}");
        if (hiding == Hiding.Cloaked)
        {
            var yes = 1;
            Marshal.ThrowExceptionForHR(DwmSetWindowAttribute(window, Cloak, in yes, sizeof(int)));
        }
        if (!isMessageOnly) ShowWindow(window, 4); // Shown without becoming the active window.
    }

    public CoreWebView2ControllerWindowReference Reference =>
        CoreWebView2ControllerWindowReference.CreateFromWindowHandle((ulong)window);

    public void Dispose() => DestroyWindow(window);

    [LibraryImport("user32.dll", EntryPoint = "CreateWindowExW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    private static partial nint CreateWindowEx(uint exStyle, string className, string title, uint style, int x, int y,
        int width, int height, nint parent, nint menu, nint instance, nint parameter);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool ShowWindow(nint window, int how);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool DestroyWindow(nint window);

    [LibraryImport("dwmapi.dll")]
    private static partial int DwmSetWindowAttribute(nint window, int attribute, in int value, int size);
}

/// <summary>
/// Whether the unseen page gets its animation frames. The site does its own background work on them: making its player, and
/// the session check after which it hands out whole songs. So it gets them all while it has work and for a while after, and
/// none at rest, which keeps the processor at rest too.
/// </summary>
internal sealed class FrameGate
{
    private readonly TimeSpan settle;
    private readonly Action<bool> open;
    private readonly DispatcherQueueTimer timer;
    private long livelyAt = Environment.TickCount64;

    /// <param name="settle">How long after its last work the page keeps its frames.</param>
    /// <param name="open">Told each time the answer changes.</param>
    public FrameGate(TimeSpan settle, Action<bool> open)
    {
        this.settle = settle;
        this.open = open;
        timer = DispatcherQueue.GetForCurrentThread().CreateTimer();
        timer.IsRepeating = false;
        timer.Tick += (_, _) => Look();
        Look();
    }

    public bool IsOpen { get; private set; } = true;

    /// <summary>True while there is work: a song being fetched, a page loading.</summary>
    public bool HasWork
    {
        get;
        set
        {
            if (value == field) return;
            field = value;
            Touch();
        }
    }

    /// <summary>The page has something to do now.</summary>
    public void Touch()
    {
        livelyAt = Environment.TickCount64;
        Look();
    }

    public void Stop() => timer.Stop();

    private void Look()
    {
        var left = settle - TimeSpan.FromMilliseconds(Environment.TickCount64 - livelyAt);
        timer.Stop();
        if (!HasWork && left > TimeSpan.Zero)
        {
            timer.Interval = left;
            timer.Start();
        }
        var isOpen = HasWork || left > TimeSpan.Zero;
        if (isOpen == IsOpen) return;
        IsOpen = isOpen;
        open(isOpen);
    }
}

/// <summary>
/// The addresses the browser asks the app about, made from the block rules themselves. Each asked request waits for the UI
/// thread, so everything else, the songs' audio above all, never comes here.
/// </summary>
internal static partial class RequestFilters
{
    /// <param name="left">How many rules have no filter: none of their requests would be refused.</param>
    public static IReadOnlyList<(string Address, bool OnlyStyleSheets)> From(string rules, out int left)
    {
        left = 0;
        var filters = new List<(string, bool)>();
        using var document = JsonDocument.Parse(rules);
        foreach (var rule in document.RootElement.EnumerateArray())
        {
            if (rule.GetProperty("action").GetProperty("type").GetString() != "block") continue;
            var trigger = rule.GetProperty("trigger");
            // The only kind of request the rules name (AdRules leaves out a rule that names another).
            var onlyStyleSheets = trigger.TryGetProperty("resource-type", out _);
            if (Glob(trigger.GetProperty("url-filter").GetString()!) is { } filter) filters.Add((filter, onlyStyleSheets));
            else left++;
        }
        return filters;
    }

    /// <summary>
    /// The regular expression as a pattern with stars that matches at least as much (the rule itself has the last word):
    /// <c>^https?://([a-z0-9-]+\.)*example\.com/</c> is <c>http*://*example.com/*</c>. Null when it cannot be written so.
    /// </summary>
    internal static string? Glob(string pattern)
    {
        if (!pattern.StartsWith("^https?://", StringComparison.Ordinal)) return null;
        var glob = Repeats().Replace(pattern["^https?://".Length..], "*").Replace(@"\.", ".");
        return Plain().IsMatch(glob) ? $"http*://{glob}*" : null;
    }

    [GeneratedRegex(@"\((\[[^\]]*\]\+)\\\.\)\*|\[[^\]]*\][*+]|(?<!\\)\.\*")]
    private static partial Regex Repeats();

    [GeneratedRegex(@"^[A-Za-z0-9_./*-]+$")]
    private static partial Regex Plain();
}
