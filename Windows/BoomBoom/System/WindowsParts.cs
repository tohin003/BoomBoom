using System.Runtime;
using System.Runtime.InteropServices;
using BoomBoom.Logic;
using BoomBoom.UI;
using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Windowing;

namespace BoomBoom;

/// <summary>
/// Everything that makes it an app of this system, for one window: media keys, taskbar buttons, the icon by the clock, the
/// window's place, and no sleep while music plays. Closing the window only hides it; <see cref="Quit"/> ends the app.
/// One part that cannot be had is written to the trace, and the others go on without it.
/// </summary>
internal sealed partial class WindowsParts : IDisposable
{
    /// <summary>Posted to the window as a WM_COMMAND, this ends the app: for scripts, which cannot reach the icon's menu.</summary>
    private const int QuitCommand = 0xB04;

    private const uint EndOfSession = 0x0016, CloseAsked = 0x0010, Shown = 0x0018, SettingChanged = 0x001A,
        Command = 0x0111, ScaleChanged = 0x02E0;

    private const string NoteGiven = "window.closingExplained";

    /// <summary>Hidden this long with nothing playing, the app gives memory back.</summary>
    private static readonly TimeSpan UntilRest = TimeSpan.FromMinutes(5);

    private readonly nint window;
    private readonly PlayerStore player;
    private readonly IKeyValueStore storage;
    private readonly Action open;
    private readonly Action quit;
    private readonly DispatcherQueue ui = DispatcherQueue.GetForCurrentThread();
    private readonly DispatcherQueueTimer rest;
    private readonly PowerState power = new();
    private readonly WindowPlace place;
    private readonly WindowHook? hook;
    private readonly MediaKeys? mediaKeys;
    private readonly TaskbarButtons? taskbar;
    private readonly TrayIcon? tray;
    private Transport transport;
    private bool isHidden;
    private bool isQuitting;

    /// <summary>Made when the window has its content and before it is activated.</summary>
    /// <param name="open">Shows the window and brings it to the front.</param>
    /// <param name="quit">Closes the window for good.</param>
    public WindowsParts(nint window, BoomRuntime runtime, IKeyValueStore storage, AppOptions options, Action open, Action quit)
    {
        this.window = window;
        player = runtime.Player;
        this.storage = storage;
        this.open = open;
        this.quit = quit;
        rest = ui.CreateTimer();
        rest.Interval = UntilRest;
        rest.IsRepeating = false;
        rest.Tick += (_, _) => GiveMemoryBack();
        place = new WindowPlace(window, storage);
        hook = Made("the window's messages", () => new WindowHook(window, Handle));
        mediaKeys = Made("the media controls", () => new MediaKeys(window, player));
        taskbar = Made("the taskbar's buttons", () => new TaskbarButtons(window));
        // Its clicks come through the hook.
        tray = hook is null ? null : Made("the icon by the clock", () => new TrayIcon(window));
        player.State.Changed += Follow;
        Follow(player.State.Value);
        if (options.Size is null) Guarded("the window's place", place.Restore);
        Trace.Write($"parts: hook={hook is not null} media={mediaKeys is not null} taskbar={taskbar is not null} tray={tray?.IsShown == true}");
    }

    /// <summary>Whether there is an icon to bring a hidden window back by.</summary>
    public bool HasTray => tray?.IsShown == true;

    /// <summary>Ends the app, whatever plays.</summary>
    public void Quit()
    {
        if (isQuitting) return;
        isQuitting = true;
        Guarded("the window's place", place.Save);
        quit();
    }

    public void Dispose()
    {
        player.State.Changed -= Follow;
        rest.Stop();
        hook?.Dispose();
        if (mediaKeys is not null) Guarded("the media controls", mediaKeys.Dispose);
        taskbar?.Dispose();
        tray?.Dispose();
        power.Dispose();
    }

    private bool Handle(uint message, nuint wide, nint about)
    {
        switch (message)
        {
            // Without the icon the listener could not get the window back, so there closing ends the app.
            case CloseAsked when !isQuitting && HasTray:
                if (BoomBoom.Logic.Pages.SettingsLogic.Close(storage) == BoomBoom.Logic.Pages.CloseChoice.Quit) ui.TryEnqueue(Quit);
                else Hide();
                return true;
            case CloseAsked:
                Guarded("the window's place", place.Save);
                return false;
            case EndOfSession when wide != 0:
                // Windows may end the process as soon as this returns: everything is written now.
                Quit();
                return false;
            case Shown:
                isHidden = wide == 0;
                RestIfIdle();
                if (!isHidden) ui.TryEnqueue(BackOnAScreen);
                return false;
            case SettingChanged or ScaleChanged:
                Guarded("the taskbar's buttons", () => taskbar?.Redraw());
                return false;
            case Command when (int)(wide >> 16) == TaskbarButtons.Pressed:
                return Press((int)(wide & 0xFFFF));
            case Command when wide == QuitCommand && about == 0:
                ui.TryEnqueue(Quit);
                return true;
            case TrayIcon.Message:
                Choose(tray?.Choice(wide, about, transport) ?? TrayChoice.None);
                return true;
        }
        if (message == TaskbarButtons.ButtonMade) taskbar?.Add();
        else if (message == TrayIcon.TaskbarMade) tray?.Show();
        return false;
    }

    private bool Press(int button)
    {
        switch (button)
        {
            case TaskbarButtons.Previous: player.Previous(); return true;
            case TaskbarButtons.PlayOrPause: player.TogglePlayPause(); return true;
            case TaskbarButtons.Next: player.Next(); return true;
            default: return false;
        }
    }

    private void Choose(TrayChoice choice)
    {
        switch (choice)
        {
            case TrayChoice.Open: open(); break;
            case TrayChoice.PlayOrPause: player.TogglePlayPause(); break;
            case TrayChoice.Next: player.Next(); break;
            // Not from inside the message of an icon that goes with the window.
            case TrayChoice.Quit: ui.TryEnqueue(Quit); break;
        }
    }

    private void Hide()
    {
        Guarded("the window's place", place.Save);
        AppWindow.GetFromWindowId(Win32Interop.GetWindowIdFromWindow(window)).Hide();
        Trace.Write("window hidden");
        if (storage.GetBoolean(NoteGiven) == true) return;
        storage.Set(NoteGiven, true);
        tray?.Say("BoomBoom is still open", "Your music goes on. Open or quit BoomBoom with its icon here, by the clock.");
    }

    private void BackOnAScreen()
    {
        if (!isQuitting && !isHidden && !place.IsOnAScreen) Guarded("the window's place", place.Restore);
    }

    private void Follow(PlayerState state)
    {
        // Not while it waits for the network: that could last all night.
        power.IsKeptAwake = state.Status is PlaybackStatus.Playing;
        RestIfIdle();
        var next = new Transport(state.Current is not null, state.IsPlayingOrAboutTo, state.HasNext);
        if (next == transport) return;
        transport = next;
        taskbar?.Show(next);
    }

    private void RestIfIdle()
    {
        var isIdle = isHidden && !player.IsPlayingOrAboutTo;
        if (!isIdle) rest.Stop();
        else if (!rest.IsRunning) rest.Start();
    }

    private static void GiveMemoryBack()
    {
        GCSettings.LargeObjectHeapCompactionMode = GCLargeObjectHeapCompactionMode.CompactOnce;
        GC.Collect(GC.MaxGeneration, GCCollectionMode.Aggressive, blocking: true, compacting: true);
        // The pages not in use go to whoever needs them; the few that are wanted again come back by themselves.
        SetProcessWorkingSetSize(GetCurrentProcess(), -1, -1);
        Trace.Write("memory given back");
    }

    private static T? Made<T>(string what, Func<T> make) where T : class
    {
        try
        {
            return make();
        }
        catch (Exception error)
        {
            Trace.Fault(what, error);
            return null;
        }
    }

    private static void Guarded(string what, Action work)
    {
        try
        {
            work();
        }
        catch (Exception error)
        {
            Trace.Fault(what, error);
        }
    }

    [LibraryImport("kernel32.dll")]
    private static partial nint GetCurrentProcess();

    [LibraryImport("kernel32.dll")]
    private static partial int SetProcessWorkingSetSize(nint process, nint least, nint most);
}
