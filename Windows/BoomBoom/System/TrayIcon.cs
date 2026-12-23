using System.Runtime.InteropServices;

namespace BoomBoom;

internal enum TrayChoice { None, Open, PlayOrPause, Next, Quit }

/// <summary>
/// The icon in the notification area by the clock. It is known by the window and a number, not by a GUID: Windows ties a GUID
/// to one path of the exe and would refuse the icon to a copy in another folder.
/// </summary>
internal sealed unsafe partial class TrayIcon : IDisposable
{
    /// <summary>The message in which Windows tells what was done to the icon.</summary>
    public const uint Message = 0x8000 + 0x2B0;

    /// <summary>Explorer started (again), and has forgotten every icon.</summary>
    public static readonly uint TaskbarMade = TaskbarButtons.RegisterWindowMessage("TaskbarCreated");

    private const uint Add = 0, Modify = 1, Delete = 2, SetVersion = 4;
    private const uint HasMessage = 1, HasIcon = 2, HasTip = 4, HasNote = 0x10, ShowTip = 0x80;
    private const int Clicked = 0x0400, ChosenByKey = 0x0401, NoteClicked = 0x0405, MenuAsked = 0x007B;

    [StructLayout(LayoutKind.Sequential)]
    private struct Data
    {
        public int Size;
        public nint Window;
        public uint Id;
        public uint Has;
        public uint Message;
        public nint Icon;
        public fixed char Tip[128];
        public uint State, StateMask;
        public fixed char Note[256];
        public uint Version;
        public fixed char NoteTitle[64];
        public uint NoteKind;
        public Guid Guid;
        public nint NoteIcon;
    }

    private readonly nint window;
    private readonly nint icon;

    public TrayIcon(nint window)
    {
        this.window = window;
        const int SmallIcon = 49, FromFile = 0x10, KindIcon = 1;
        var side = GetSystemMetricsForDpi(SmallIcon, GetDpiForSystem());
        icon = LoadImage(0, Path.Combine(AppContext.BaseDirectory, "Assets", "BoomBoom.ico"), KindIcon, side, side, FromFile);
        Show();
    }

    /// <summary>False when Windows has no place for it (no Explorer): then a closed window could not be opened from it.</summary>
    public bool IsShown { get; private set; }

    public void Show()
    {
        var data = Empty(HasMessage | HasIcon | HasTip | ShowTip);
        data.Message = Message;
        data.Icon = icon;
        "BoomBoom".CopyTo(new Span<char>(data.Tip, 127));
        // Adding fails when Explorer was only slow to answer the first time: then the icon is there already.
        IsShown = Notify(Add, ref data) || Notify(Modify, ref data);
        data.Version = 4;
        if (IsShown) Notify(SetVersion, ref data);
    }

    /// <summary>A short note beside the clock.</summary>
    public void Say(string title, string text)
    {
        var data = Empty(HasNote);
        title.CopyTo(new Span<char>(data.NoteTitle, 63));
        text.CopyTo(new Span<char>(data.Note, 255));
        Notify(Modify, ref data);
    }

    /// <summary>What the listener wants, from the two values of <see cref="Message"/>. Waits while its menu is open.</summary>
    public TrayChoice Choice(nuint wide, nint about, Transport transport) => (int)(about & 0xFFFF) switch
    {
        Clicked or ChosenByKey or NoteClicked => TrayChoice.Open,
        MenuAsked => Ask((short)(wide & 0xFFFF), (short)((wide >> 16) & 0xFFFF), transport),
        _ => TrayChoice.None,
    };

    public void Dispose()
    {
        if (!IsShown) return;
        IsShown = false;
        var data = Empty(0);
        Notify(Delete, ref data);
        DestroyIcon(icon);
    }

    private TrayChoice Ask(int x, int y, Transport transport)
    {
        const uint Greyed = 1, Line = 0x800;
        const uint AnswersChoice = 0x100, RightButton = 2, BottomUp = 0x20;
        var menu = CreatePopupMenu();
        if (menu == 0) return TrayChoice.None;
        try
        {
            AppendMenu(menu, 0, (nuint)TrayChoice.Open, "Open BoomBoom");
            SetMenuDefaultItem(menu, (uint)TrayChoice.Open, 0);
            AppendMenu(menu, transport.HasSong ? 0 : Greyed, (nuint)TrayChoice.PlayOrPause, transport.IsPlaying ? "Pause" : "Play");
            AppendMenu(menu, transport.HasNext ? 0 : Greyed, (nuint)TrayChoice.Next, "Next");
            AppendMenu(menu, Line, 0, null);
            AppendMenu(menu, 0, (nuint)TrayChoice.Quit, "Quit BoomBoom");
            // Without the first the menu stays open when the listener clicks elsewhere, without the second it closes at once
            // the next time: Windows' own advice for menus of such icons.
            SetForegroundWindow(window);
            var choice = TrackPopupMenuEx(menu, AnswersChoice | RightButton | BottomUp, x, y, window, 0);
            PostMessage(window, 0, 0, 0);
            return (TrayChoice)choice;
        }
        finally
        {
            DestroyMenu(menu);
        }
    }

    private Data Empty(uint has) => new() { Size = sizeof(Data), Window = window, Id = 1, Has = has };

    private static bool Notify(uint what, ref Data data)
    {
        fixed (Data* pointer = &data) return ShellNotifyIcon(what, pointer) != 0;
    }

    [LibraryImport("shell32.dll", EntryPoint = "Shell_NotifyIconW")]
    private static partial int ShellNotifyIcon(uint what, Data* data);

    [LibraryImport("user32.dll", EntryPoint = "LoadImageW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial nint LoadImage(nint module, string name, uint kind, int width, int height, uint how);

    [LibraryImport("user32.dll")]
    private static partial int DestroyIcon(nint icon);

    [LibraryImport("user32.dll")]
    private static partial int GetSystemMetricsForDpi(int what, uint dpi);

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForSystem();

    [LibraryImport("user32.dll")]
    private static partial nint CreatePopupMenu();

    [LibraryImport("user32.dll", EntryPoint = "AppendMenuW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int AppendMenu(nint menu, uint how, nuint id, string? text);

    [LibraryImport("user32.dll")]
    private static partial int SetMenuDefaultItem(nint menu, uint id, uint byPlace);

    [LibraryImport("user32.dll")]
    private static partial int TrackPopupMenuEx(nint menu, uint how, int x, int y, nint window, nint area);

    [LibraryImport("user32.dll")]
    private static partial int DestroyMenu(nint menu);

    [LibraryImport("user32.dll")]
    private static partial int SetForegroundWindow(nint window);

    [LibraryImport("user32.dll", EntryPoint = "PostMessageW")]
    private static partial int PostMessage(nint window, uint message, nuint wide, nint about);
}
