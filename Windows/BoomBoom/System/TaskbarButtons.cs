using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace BoomBoom;

/// <summary>What the buttons outside the window need to know of the player.</summary>
internal readonly record struct Transport(bool HasSong, bool IsPlaying, bool HasNext);

/// <summary>
/// Previous, play or pause, and next under the window's picture in the taskbar. Windows takes them only after it made the
/// taskbar's button (<see cref="ButtonMade"/>), and makes a new one each time the window was hidden or Explorer started again.
/// </summary>
internal sealed unsafe partial class TaskbarButtons : IDisposable
{
    public const int Previous = 0xB01, PlayOrPause = 0xB02, Next = 0xB03;

    /// <summary>In the upper half of a WM_COMMAND's first value when one of the buttons was pressed.</summary>
    public const int Pressed = 0x1800;

    public static readonly uint ButtonMade = RegisterWindowMessage("TaskbarButtonCreated");

    private const int Count = 3;
    private const uint HasIcon = 2, HasTip = 4, HasFlags = 8, Disabled = 1;
    // The places of the functions in ITaskbarList3, which goes on from ITaskbarList2, ITaskbarList and IUnknown.
    private const int Release = 2, HrInit = 3, AddButtons = 15, UpdateButtons = 16;

    [StructLayout(LayoutKind.Sequential)]
    private struct Button
    {
        public uint Mask;
        public int Id;
        public int Bitmap;
        public nint Icon;
        public fixed char Tip[260];
        public uint Flags;
    }

    private readonly nint window;
    private nint taskbar;
    private nint[] icons = [];
    private bool areAdded;
    private Transport transport;

    public TaskbarButtons(nint window)
    {
        this.window = window;
        var (kind, face) = (new Guid("56FDF344-FD6D-11D0-958A-006097C9A090"), new Guid("EA1AFB91-9E28-4B86-90E9-9E9F8A5EEFAF"));
        Marshal.ThrowExceptionForHR(CoCreateInstance(in kind, 0, 1, in face, out taskbar));
        Marshal.ThrowExceptionForHR(((delegate* unmanaged[Stdcall]<nint, int>)Function(HrInit))(taskbar));
        icons = MakeIcons();
        // For a window whose button was there before this object.
        Add();
    }

    public void Add()
    {
        areAdded = false;
        areAdded = Send(AddButtons);
    }

    public void Show(Transport now)
    {
        transport = now;
        if (areAdded) Send(UpdateButtons);
    }

    /// <summary>Windows was changed between light and dark, or the window came to a screen of another scale.</summary>
    public void Redraw()
    {
        var old = icons;
        icons = MakeIcons();
        if (areAdded) Send(UpdateButtons);
        foreach (var icon in old) DestroyIcon(icon);
    }

    public void Dispose()
    {
        if (taskbar == 0) return;
        ((delegate* unmanaged[Stdcall]<nint, uint>)Function(Release))(taskbar);
        taskbar = 0;
        areAdded = false;
        foreach (var icon in icons) DestroyIcon(icon);
        icons = [];
    }

    private nint Function(int place) => (*(nint**)taskbar)[place];

    private bool Send(int function)
    {
        if (taskbar == 0) return false;
        var buttons = stackalloc Button[Count];
        buttons[0] = Make(Previous, ButtonShape.Previous, "Previous", transport.HasSong);
        buttons[1] = transport.IsPlaying
            ? Make(PlayOrPause, ButtonShape.Pause, "Pause", true)
            : Make(PlayOrPause, ButtonShape.Play, "Play", transport.HasSong);
        buttons[2] = Make(Next, ButtonShape.Next, "Next", transport.HasNext);
        return ((delegate* unmanaged[Stdcall]<nint, nint, uint, Button*, int>)Function(function))(taskbar, window, Count, buttons) >= 0;
    }

    private Button Make(int id, ButtonShape shape, string tip, bool isEnabled)
    {
        var button = new Button
        {
            Mask = HasIcon | HasTip | HasFlags,
            Id = id,
            Icon = icons[(int)shape],
            Flags = isEnabled ? 0 : Disabled,
        };
        tip.CopyTo(new Span<char>(button.Tip, 259));
        return button;
    }

    private nint[] MakeIcons()
    {
        const int SmallIcon = 49;
        var side = Math.Clamp(GetSystemMetricsForDpi(SmallIcon, GetDpiForWindow(window)), 16, 64);
        // The taskbar follows this one, not the theme for apps.
        var isLight = Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
            "SystemUsesLightTheme", 0) is 1;
        return [.. Enum.GetValues<ButtonShape>().Select(shape =>
        {
            var icon = ButtonPicture.Icon(shape, side, isLight ? (byte)0 : (byte)255);
            return CreateIconFromResourceEx(icon, icon.Length, 1, 0x00030000, side, side, 0);
        })];
    }

    [LibraryImport("ole32.dll")]
    private static partial int CoCreateInstance(in Guid kind, nint outer, uint where, in Guid face, out nint made);

    [LibraryImport("user32.dll", EntryPoint = "RegisterWindowMessageW", StringMarshalling = StringMarshalling.Utf16)]
    internal static partial uint RegisterWindowMessage(string name);

    [LibraryImport("user32.dll")]
    private static partial nint CreateIconFromResourceEx(byte[] icon, int size, int isIcon, uint version, int width, int height, uint how);

    [LibraryImport("user32.dll")]
    private static partial int DestroyIcon(nint icon);

    [LibraryImport("user32.dll")]
    private static partial int GetSystemMetricsForDpi(int what, uint dpi);

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(nint window);
}
