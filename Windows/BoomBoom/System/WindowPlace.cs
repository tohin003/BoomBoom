using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using BoomBoom.Logic;

namespace BoomBoom;

/// <summary>The window's size and place, kept from one start to the next. Which place that is on today's screens is worked out
/// by <see cref="WindowPlacement"/>.</summary>
internal sealed unsafe partial class WindowPlace(nint window, IKeyValueStore storage)
{
    private const string Key = "window.place";
    private const int Maximised = 3, Minimised = 2;
    private const uint GoesBackToMaximised = 2;
    private const uint KeepOrder = 0x0004, NoActivate = 0x0010;

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect
    {
        public int Left, Top, Right, Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Placement
    {
        public int Size;
        public uint Flags;
        public int Show;
        public int MinimisedX, MinimisedY, MaximisedX, MaximisedY;
        public Rect Normal;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MonitorInfo
    {
        public int Size;
        public Rect Whole;
        public Rect Work;
        public uint Flags;
    }

    /// <summary>False when the screen it stood on was taken away.</summary>
    public bool IsOnAScreen => MonitorFromWindow(window, 0) != 0;

    public void Save()
    {
        var placement = new Placement { Size = sizeof(Placement) };
        if (!GetWindowPlacement(window, ref placement) || Info(MonitorFromWindow(window, 2)) is not { } monitor) return;
        var normal = placement.Normal;
        // This one answer of Windows is counted from the corner of the part of the screen that the taskbar leaves free.
        var (right, down) = (monitor.Work.Left - monitor.Whole.Left, monitor.Work.Top - monitor.Whole.Top);
        var isMaximised = placement.Show == Maximised || (placement.Show == Minimised && (placement.Flags & GoesBackToMaximised) != 0);
        storage.Set(Key, new WindowPlacement(normal.Left + right, normal.Top + down, normal.Right - normal.Left,
            normal.Bottom - normal.Top, GetDpiForWindow(window) / 96.0, isMaximised).ToText());
    }

    /// <summary>Maximising shows the window at once, so this comes when it is ready to be seen. Nothing kept: it stays as it is.</summary>
    public void Restore()
    {
        if (WindowPlacement.FromText(storage.GetString(Key))?.On(Screens()) is not { } place) return;
        // Twice: a window that arrives on a screen of another scale is given another size there.
        for (var i = 0; i < 2; i++) SetWindowPos(window, 0, place.Left, place.Top, place.Width, place.Height, KeepOrder | NoActivate);
        if (place.IsMaximised) ShowWindow(window, Maximised);
    }

    private static List<ScreenArea> Screens()
    {
        var found = new List<(bool IsMain, ScreenArea Area)>();
        var list = GCHandle.Alloc(found);
        try
        {
            EnumDisplayMonitors(0, null, &Found, GCHandle.ToIntPtr(list));
        }
        finally
        {
            list.Free();
        }
        return [.. found.OrderByDescending(screen => screen.IsMain).Select(screen => screen.Area)];
    }

    [UnmanagedCallersOnly(CallConvs = [typeof(CallConvStdcall)])]
    private static int Found(nint monitor, nint surface, Rect* bounds, nint list)
    {
        if (Info(monitor) is { } info && GetDpiForMonitor(monitor, 0, out var dpi, out _) == 0)
        {
            ((List<(bool, ScreenArea)>)GCHandle.FromIntPtr(list).Target!).Add(((info.Flags & 1) != 0, new ScreenArea(
                info.Work.Left, info.Work.Top, info.Work.Right - info.Work.Left, info.Work.Bottom - info.Work.Top, dpi / 96.0)));
        }
        return 1;
    }

    private static MonitorInfo? Info(nint monitor)
    {
        var info = new MonitorInfo { Size = sizeof(MonitorInfo) };
        return GetMonitorInfo(monitor, ref info) ? info : null;
    }

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool GetWindowPlacement(nint window, ref Placement placement);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool SetWindowPos(nint window, nint after, int x, int y, int width, int height, uint how);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool ShowWindow(nint window, int how);

    [LibraryImport("user32.dll")]
    private static partial uint GetDpiForWindow(nint window);

    [LibraryImport("user32.dll")]
    private static partial nint MonitorFromWindow(nint window, uint otherwise);

    [LibraryImport("user32.dll", EntryPoint = "GetMonitorInfoW")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool GetMonitorInfo(nint monitor, ref MonitorInfo info);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool EnumDisplayMonitors(nint surface, Rect* part,
        delegate* unmanaged[Stdcall]<nint, nint, Rect*, nint, int> found, nint data);

    [LibraryImport("shcore.dll")]
    private static partial int GetDpiForMonitor(nint monitor, int kind, out uint x, out uint y);
}
